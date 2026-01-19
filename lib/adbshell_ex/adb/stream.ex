defmodule AdbShellEx.ADB.Stream do
  @moduledoc """
  GenServer managing a single ADB stream.

  Handles bidirectional data flow for services like shell, exec, sync.
  """
  use GenServer
  require Logger

  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet
  alias AdbShellEx.ADB.Connection

  defstruct [
    :conn,
    :local_id,
    :remote_id,
    status: :pending,
    buffer: <<>>,
    waiters: []
  ]

  @type t :: %__MODULE__{}
  @type stream_ref :: pid()

  # Client API

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc "Open a stream for a service (e.g., 'shell:ls')"
  @spec open(pid(), String.t(), timeout()) :: {:ok, stream_ref()} | {:error, term()}
  def open(conn, service, timeout \\ 10_000) do
    # Start stream with pending status and no remote_id
    prev_flag = Process.flag(:trap_exit, true)

    start_result = start_link(conn: conn, service: service, timeout: timeout)

    Process.flag(:trap_exit, prev_flag)

    case start_result do
      {:ok, pid} ->
        # Wait for stream to become ready (receives OKAY) or fail
        case wait_ready(pid, timeout) do
          :ok -> {:ok, pid}
          {:error, _} = error ->
            GenServer.stop(pid, :normal)
            error
        end

      {:error, reason} ->
        receive do
          {:EXIT, _pid, ^reason} -> :ok
        after
          0 -> :ok
        end

        {:error, reason}
    end
  end

  @doc "Wait for stream to become ready"
  @spec wait_ready(stream_ref(), timeout()) :: :ok | {:error, term()}
  def wait_ready(stream, timeout) do
    GenServer.call(stream, :wait_ready, timeout)
  end

  @doc "Write data to the stream"
  @spec write(stream_ref(), iodata(), timeout()) :: :ok | {:error, term()}
  def write(stream, data, timeout \\ 5_000) do
    GenServer.call(stream, {:write, data}, timeout)
  end

  @doc "Read available data from the stream buffer"
  @spec read(stream_ref(), timeout()) :: {:ok, binary()} | {:error, term()}
  def read(stream, timeout \\ 5_000) do
    GenServer.call(stream, :read, timeout)
  end

  @doc "Read all data until stream closes"
  @spec read_until_close(stream_ref(), timeout()) :: {:ok, binary()} | {:error, term()}
  def read_until_close(stream, timeout \\ 30_000) do
    GenServer.call(stream, :read_until_close, timeout)
  end

  @doc "Close the stream"
  @spec close(stream_ref()) :: :ok
  def close(stream) do
    GenServer.stop(stream, :normal)
  end

  @doc "Get stream status"
  @spec status(stream_ref()) :: :pending | :ready | :closed
  def status(stream) do
    GenServer.call(stream, :status)
  end

  # Server Callbacks

  @impl true
  def init(opts) do
    conn = Keyword.fetch!(opts, :conn)

    case Keyword.fetch(opts, :service) do
      {:ok, service} ->
        # New flow: service-based initialization
        timeout = Keyword.get(opts, :timeout, 10_000)
        init_with_service(conn, service, timeout)

      :error ->
        # Legacy flow: direct local_id/remote_id initialization (for tests)
        init_with_ids(conn, opts)
    end
  end

  defp init_with_service(conn, service, timeout) do
    # Request a local_id from the connection and register before sending OPEN
    case Connection.open_stream(conn, service, timeout) do
      {:ok, %{local_id: local_id}} ->
        state = %__MODULE__{
          conn: conn,
          local_id: local_id,
          remote_id: nil,
          status: :pending
        }

        {:ok, state}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  defp init_with_ids(conn, opts) do
    local_id = Keyword.fetch!(opts, :local_id)
    remote_id = Keyword.fetch!(opts, :remote_id)

    state = %__MODULE__{
      conn: conn,
      local_id: local_id,
      remote_id: remote_id,
      status: :ready
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:write, _data}, _from, %{status: :closed} = state) do
    {:reply, {:error, :closed}, state}
  end

  def handle_call({:write, data}, _from, state) do
    packet = %Packet{
      cmd: Protocol.cmd_wrte(),
      arg0: state.local_id,
      arg1: state.remote_id,
      data: IO.iodata_to_binary(data)
    }

    result = Connection.send_packet(state.conn, packet)
    {:reply, result, state}
  end

  def handle_call(:read, from, state) do
    if byte_size(state.buffer) > 0 do
      {:reply, {:ok, state.buffer}, %{state | buffer: <<>>}}
    else
      case state.status do
        :closed -> {:reply, {:ok, <<>>}, state}
        _ -> {:noreply, %{state | waiters: [from | state.waiters]}}
      end
    end
  end

  def handle_call(:read_until_close, from, state) do
    case state.status do
      :closed ->
        {:reply, {:ok, state.buffer}, %{state | buffer: <<>>}}

      _ ->
        {:noreply, %{state | waiters: [{:until_close, from} | state.waiters]}}
    end
  end

  def handle_call(:status, _from, state) do
    {:reply, state.status, state}
  end

  def handle_call(:wait_ready, from, state) do
    case state.status do
      :ready -> {:reply, :ok, state}
      :closed -> {:reply, {:error, :closed}, state}
      :pending -> {:noreply, %{state | waiters: [{:wait_ready, from} | state.waiters]}}
    end
  end

  @impl true
  def handle_info({:adb_packet, packet}, state) do
    handle_packet(packet, state)
  end

  def handle_info({:connection_closed, reason}, state) do
    # Notify all waiters that connection closed
    for waiter <- state.waiters do
      case waiter do
        {:until_close, from} -> GenServer.reply(from, {:error, {:connection_closed, reason}})
        {:wait_ready, from} -> GenServer.reply(from, {:error, {:connection_closed, reason}})
        from -> GenServer.reply(from, {:error, {:connection_closed, reason}})
      end
    end

    {:noreply, %{state | status: :closed, waiters: []}}
  end

  @impl true
  def terminate(_reason, state) do
    # Send CLSE if we're still connected
    if state.status == :ready and state.remote_id do
      packet = %Packet{
        cmd: Protocol.cmd_clse(),
        arg0: state.local_id,
        arg1: state.remote_id,
        data: <<>>
      }

      Connection.send_packet(state.conn, packet)
    end

    Connection.unregister_stream(state.conn, state.local_id)
    :ok
  end

  # Private helpers

  defp handle_packet(%Packet{cmd: cmd} = packet, state) do
    cond do
      cmd == Protocol.cmd_wrte() ->
        handle_write(packet, state)

      cmd == Protocol.cmd_okay() ->
        # Stream is now ready, set remote_id and notify wait_ready waiters
        remote_id = packet.arg0
        {ready_waiters, other_waiters} =
          Enum.split_with(state.waiters, fn
            {:wait_ready, _} -> true
            _ -> false
          end)

        for {:wait_ready, from} <- ready_waiters do
          GenServer.reply(from, :ok)
        end

        {:noreply, %{state | status: :ready, remote_id: remote_id, waiters: other_waiters}}

      cmd == Protocol.cmd_clse() ->
        handle_close(state)

      true ->
        Logger.warning("Stream received unexpected packet: #{inspect(packet)}")
        {:noreply, state}
    end
  end

  defp handle_write(%Packet{data: data}, state) do
    # Send OKAY acknowledgment
    ack = %Packet{
      cmd: Protocol.cmd_okay(),
      arg0: state.local_id,
      arg1: state.remote_id,
      data: <<>>
    }

    Connection.send_packet(state.conn, ack)

    # Append to buffer
    new_buffer = state.buffer <> data

    # Notify waiters (simple read waiters only, not until_close)
    {simple_waiters, until_close_waiters} =
      Enum.split_with(state.waiters, fn
        {:until_close, _} -> false
        _ -> true
      end)

    for waiter <- simple_waiters do
      GenServer.reply(waiter, {:ok, new_buffer})
    end

    new_state = %{
      state
      | buffer: if(simple_waiters != [], do: <<>>, else: new_buffer),
        waiters: until_close_waiters
    }

    {:noreply, new_state}
  end

  defp handle_close(state) do
    # Echo CLSE
    if state.remote_id do
      packet = %Packet{
        cmd: Protocol.cmd_clse(),
        arg0: state.local_id,
        arg1: state.remote_id,
        data: <<>>
      }

      Connection.send_packet(state.conn, packet)
    end

    # Notify all waiters
    for waiter <- state.waiters do
      case waiter do
        {:until_close, from} -> GenServer.reply(from, {:ok, state.buffer})
        {:wait_ready, from} -> GenServer.reply(from, {:error, :closed})
        from -> GenServer.reply(from, {:ok, state.buffer})
      end
    end

    {:noreply, %{state | status: :closed, waiters: []}}
  end
end
