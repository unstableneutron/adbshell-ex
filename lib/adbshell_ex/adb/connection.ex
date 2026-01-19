defmodule AdbShellEx.ADB.Connection do
  @moduledoc """
  GenServer managing ADB connection state.
  
  Handles:
  - Transport connection (TCP/USB)
  - CNXN handshake with version negotiation
  - AUTH flow (TOKEN -> SIGNATURE -> RSAPUBLICKEY)
  - Packet routing to stream processes
  - Transport read loop
  """
  use GenServer
  require Logger

  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.{Packet, Auth}

  defstruct [
    :transport_mod,
    :transport,
    :private_key,
    :max_payload,
    :device_banner,
    :host,
    :port,
    :timeout,
    next_local_id: 1,
    streams: %{},
    stream_monitors: %{},
    buffer: <<>>,
    status: :disconnected,
    receiver_pid: nil
  ]

  @type t :: %__MODULE__{}
  @type stream_info :: %{local_id: non_neg_integer(), remote_id: non_neg_integer()}
  @type opts :: [
          transport: module(),
          host: String.t(),
          port: non_neg_integer(),
          private_key: Path.t() | binary() | nil,
          timeout: timeout()
        ]

  # Client API

  @spec start_link(opts()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @spec connect(pid(), timeout()) :: :ok | {:error, term()}
  def connect(conn, timeout \\ 10_000), do: GenServer.call(conn, :connect, timeout)

  @spec open_stream(pid(), String.t(), timeout()) :: {:ok, stream_info()} | {:error, term()}
  def open_stream(conn, service, timeout \\ 10_000) do
    GenServer.call(conn, {:open_stream, service}, timeout)
  end

  @spec send_packet(pid(), Packet.t()) :: :ok | {:error, term()}
  def send_packet(conn, packet), do: GenServer.call(conn, {:send_packet, packet})

  @spec route_packet(pid(), Packet.t()) :: :ok
  def route_packet(conn, packet), do: GenServer.cast(conn, {:route_packet, packet})

  @spec register_stream(pid(), non_neg_integer(), pid()) :: :ok
  def register_stream(conn, local_id, stream_pid) do
    GenServer.cast(conn, {:register_stream, local_id, stream_pid})
  end

  @spec max_payload(pid()) :: non_neg_integer() | nil
  def max_payload(conn), do: GenServer.call(conn, :max_payload)

  @spec unregister_stream(pid(), non_neg_integer()) :: :ok
  def unregister_stream(conn, local_id) do
    GenServer.cast(conn, {:unregister_stream, local_id})
  end

  @spec close(pid()) :: :ok
  def close(conn), do: GenServer.stop(conn, :normal)

  # Server Callbacks

  @impl true
  def init(opts) do
    transport_mod = Keyword.get(opts, :transport, AdbShellEx.ADB.Transport.TCP)

    case load_private_key(Keyword.get(opts, :private_key)) do
      {:ok, private_key} ->
        state = %__MODULE__{
          transport_mod: transport_mod,
          private_key: private_key,
          host: Keyword.get(opts, :host, "localhost"),
          port: Keyword.get(opts, :port, 5555),
          timeout: Keyword.get(opts, :timeout, 5000)
        }

        {:ok, Map.put(state, :transport_opts, opts)}

      {:error, reason} ->
        {:stop, {:private_key_error, reason}}
    end
  end

  @impl true
  def handle_call(:connect, _from, state) do
    case do_connect(state) do
      {:ok, new_state} -> {:reply, :ok, new_state}
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:open_stream, service}, from, state) do
    local_id = state.next_local_id

    packet = %Packet{
      cmd: Protocol.cmd_open(),
      arg0: local_id,
      arg1: 0,
      data: service <> <<0>>
    }

    stream_pid = elem(from, 0)
    state = register_stream_in_state(state, local_id, stream_pid)

    case send_raw(state, Packet.encode(packet)) do
      :ok ->
        new_state = %{state | next_local_id: local_id + 1}
        {:reply, {:ok, %{local_id: local_id}}, new_state}

      {:error, _} = error ->
        {:reply, error, unregister_stream_in_state(state, local_id)}
    end
  end

  def handle_call({:send_packet, packet}, _from, state) do
    result = send_raw(state, Packet.encode(packet))
    {:reply, result, state}
  end

  def handle_call(:max_payload, _from, state) do
    {:reply, state.max_payload, state}
  end

  @impl true
  def handle_cast({:route_packet, packet}, state) do
    case Map.get(state.streams, packet.arg1) do
      {stream_pid, _remote_id} ->
        send(stream_pid, {:adb_packet, packet})

      nil ->
        Logger.warning("Received packet for unknown stream: #{packet.arg1}")
    end

    {:noreply, state}
  end

  def handle_cast({:register_stream, local_id, stream_pid}, state) do
    {:noreply, register_stream_in_state(state, local_id, stream_pid)}
  end

  def handle_cast({:unregister_stream, local_id}, state) do
    {:noreply, unregister_stream_in_state(state, local_id)}
  end

  defp register_stream_in_state(state, local_id, stream_pid) do
    ref = Process.monitor(stream_pid)
    streams = Map.put(state.streams, local_id, {stream_pid, nil})
    stream_monitors = Map.put(state.stream_monitors, ref, local_id)
    %{state | streams: streams, stream_monitors: stream_monitors}
  end

  defp unregister_stream_in_state(state, local_id) do
    streams = Map.delete(state.streams, local_id)

    {ref_to_remove, stream_monitors} =
      Enum.reduce(state.stream_monitors, {nil, state.stream_monitors}, fn {ref, id}, {found, acc} ->
        if id == local_id do
          {ref, Map.delete(acc, ref)}
        else
          {found, acc}
        end
      end)

    if ref_to_remove, do: Process.demonitor(ref_to_remove, [:flush])

    %{state | streams: streams, stream_monitors: stream_monitors}
  end

  @impl true
  def handle_info({:transport_data, data}, state) do
    buffer = state.buffer <> data
    {packets, remaining} = parse_packets(buffer, [])

    for packet <- packets do
      route_packet(self(), packet)
    end

    {:noreply, %{state | buffer: remaining}}
  end

  def handle_info({:receiver_down, reason}, state) do
    Logger.error("Transport receiver died: #{inspect(reason)}")
    {:stop, {:receiver_down, reason}, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.get(state.stream_monitors, ref) do
      nil ->
        {:noreply, state}

      local_id ->
        streams = Map.delete(state.streams, local_id)
        stream_monitors = Map.delete(state.stream_monitors, ref)
        {:noreply, %{state | streams: streams, stream_monitors: stream_monitors}}
    end
  end

  @impl true
  def terminate(reason, state) do
    # Notify all streams that connection is terminating
    for {_local_id, {stream_pid, _remote_id}} <- state.streams do
      send(stream_pid, {:connection_closed, reason})
    end

    if state.transport do
      state.transport_mod.close(state.transport)
    end

    :ok
  end

  # Private helpers

  defp do_connect(state) do
    extra_opts = Map.get(state, :transport_opts, [])

    transport_opts =
      Keyword.merge(extra_opts,
        host: state.host,
        port: state.port,
        timeout: state.timeout
      )

    with {:ok, transport} <- state.transport_mod.connect(transport_opts),
         state = %{state | transport: transport, status: :connected},
         {:ok, state} <- do_handshake(state) do
      receiver = spawn_receiver(self(), state.transport_mod, transport)
      {:ok, %{state | receiver_pid: receiver, status: :ready}}
    end
  end

  defp do_handshake(state) do
    banner = "host::adbshell_ex\0"

    cnxn = %Packet{
      cmd: Protocol.cmd_cnxn(),
      arg0: Protocol.version(),
      arg1: Protocol.max_adb_data(),
      data: banner
    }

    with :ok <- send_raw(state, Packet.encode(cnxn)),
         {:ok, response} <- recv_packet(state, 10_000) do
      handle_handshake_response(state, response)
    end
  end

  defp handle_handshake_response(state, %Packet{cmd: cmd} = packet) do
    cond do
      cmd == Protocol.cmd_cnxn() ->
        {:ok,
         %{
           state
           | max_payload: packet.arg1,
             device_banner: packet.data,
             status: :authenticated
         }}

      cmd == Protocol.cmd_auth() ->
        do_auth(state, packet)

      true ->
        {:error, {:unexpected_response, packet}}
    end
  end

  defp do_auth(state, %Packet{arg0: auth_type, data: token}) when auth_type == 1 do
    case state.private_key do
      nil ->
        {:error, :no_private_key}

      key ->
        signature = Auth.sign_token(key, token)

        auth_packet = %Packet{
          cmd: Protocol.cmd_auth(),
          arg0: 2,
          arg1: 0,
          data: signature
        }

        with :ok <- send_raw(state, Packet.encode(auth_packet)),
             {:ok, response} <- recv_packet(state, 10_000) do
          cmd_cnxn = Protocol.cmd_cnxn()
          cmd_auth = Protocol.cmd_auth()

          case response.cmd do
            ^cmd_cnxn ->
              {:ok,
               %{
                 state
                 | max_payload: response.arg1,
                   device_banner: response.data,
                   status: :authenticated
               }}

            ^cmd_auth ->
              do_send_pubkey(state)

            _ ->
              {:error, {:auth_failed, response}}
          end
        end
    end
  end

  defp do_send_pubkey(state) do
    case Auth.encode_pubkey_message(state.private_key) do
      {:ok, pubkey_data} ->
        auth_packet = %Packet{
          cmd: Protocol.cmd_auth(),
          arg0: 3,
          arg1: 0,
          data: pubkey_data
        }

        with :ok <- send_raw(state, Packet.encode(auth_packet)),
             {:ok, response} <- recv_packet(state, 30_000) do
          if response.cmd == Protocol.cmd_cnxn() do
            {:ok,
             %{
               state
               | max_payload: response.arg1,
                 device_banner: response.data,
                 status: :authenticated
             }}
          else
            {:error, {:auth_rejected, response}}
          end
        end

      {:error, _} = error ->
        error
    end
  end

  defp send_raw(state, data) do
    state.transport_mod.send(state.transport, data)
  end

  defp recv_packet(state, timeout) do
    case recv_raw(state, Packet.header_size(), timeout) do
      {:ok, header} ->
        case Packet.decode(header) do
          {:more, needed} ->
            case recv_raw(state, needed, timeout) do
              {:ok, data} ->
                case Packet.decode(header <> data) do
                  {:ok, packet, _rest} -> {:ok, packet}
                  other -> other
                end

              error ->
                error
            end

          {:ok, packet, _rest} ->
            {:ok, packet}

          {:error, _} = error ->
            error
        end

      error ->
        error
    end
  end

  defp recv_raw(state, bytes, timeout) do
    state.transport_mod.recv(state.transport, bytes, timeout)
  end

  defp parse_packets(buffer, acc) do
    case Packet.decode(buffer) do
      {:ok, packet, rest} ->
        parse_packets(rest, [packet | acc])

      {:more, _} ->
        {Enum.reverse(acc), buffer}

      {:error, _} ->
        # Drop 1 byte on parse error and try again
        case buffer do
          <<_::binary-size(1), rest::binary>> -> parse_packets(rest, acc)
          _ -> {Enum.reverse(acc), <<>>}
        end
    end
  end

  defp spawn_receiver(conn, transport_mod, transport) do
    spawn_link(fn -> receiver_loop(conn, transport_mod, transport) end)
  end

  defp receiver_loop(conn, transport_mod, transport) do
    case transport_mod.recv(transport, 0, :infinity) do
      {:ok, data} when byte_size(data) > 0 ->
        send(conn, {:transport_data, data})
        receiver_loop(conn, transport_mod, transport)

      {:ok, <<>>} ->
        receiver_loop(conn, transport_mod, transport)

      {:error, reason} ->
        send(conn, {:receiver_down, reason})
    end
  end

  defp load_private_key(nil), do: {:ok, nil}

  defp load_private_key(key_path_or_pem) do
    case Auth.load_private_key(key_path_or_pem) do
      {:ok, key} -> {:ok, key}
      {:error, _reason} = error -> error
    end
  end
end
