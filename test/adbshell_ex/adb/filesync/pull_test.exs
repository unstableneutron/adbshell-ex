defmodule AdbShellEx.ADB.FileSync.PullTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.FileSync.Protocol

  defmodule MockStream do
    use GenServer

    def start_link(opts \\ []) do
      GenServer.start_link(__MODULE__, opts)
    end

    def init(opts) do
      {:ok, %{
        test_pid: Keyword.get(opts, :test_pid),
        writes: [],
        responses: Keyword.get(opts, :responses, []),
        response_index: 0
      }}
    end

    def handle_call({:write, data}, _from, state) do
      if state.test_pid, do: send(state.test_pid, {:stream_write, IO.iodata_to_binary(data)})
      {:reply, :ok, %{state | writes: [data | state.writes]}}
    end

    def handle_call(:read, _from, state) do
      {response, new_index} =
        case Enum.at(state.responses, state.response_index) do
          nil -> {{:ok, <<>>}, state.response_index}
          resp -> {resp, state.response_index + 1}
        end
      {:reply, response, %{state | response_index: new_index}}
    end

    def handle_call(:status, _from, state) do
      {:reply, :ready, state}
    end

    def handle_call(:get_writes, _from, state) do
      {:reply, Enum.reverse(state.writes), state}
    end
  end

  defmodule MockConnection do
    use GenServer

    def start_link(opts \\ []) do
      GenServer.start_link(__MODULE__, opts)
    end

    def init(opts) do
      {:ok, %{
        stream_pid: Keyword.get(opts, :stream_pid),
        test_pid: Keyword.get(opts, :test_pid)
      }}
    end

    def handle_call({:open_stream, _service, _timeout}, _from, state) do
      {:reply, {:ok, %{local_id: 1, remote_id: 2}}, state}
    end

    def handle_call({:send_packet, _packet}, _from, state) do
      {:reply, :ok, state}
    end

    def handle_cast({:register_stream, _local_id, _pid}, state) do
      {:noreply, state}
    end

    def handle_cast({:unregister_stream, _local_id}, state) do
      {:noreply, state}
    end
  end

  describe "pull response handling" do
    test "collects DATA chunks until DONE" do
      chunk1 = IO.iodata_to_binary(Protocol.encode(:data, "hello "))
      chunk2 = IO.iodata_to_binary(Protocol.encode(:data, "world"))
      done = IO.iodata_to_binary(Protocol.encode(:done, <<>>))

      {:ok, stream} = MockStream.start_link(
        test_pid: self(),
        responses: [{:ok, chunk1}, {:ok, chunk2}, {:ok, done}]
      )

      # Simulate collecting data
      acc = collect_data_test(stream, <<>>)
      assert acc == "hello world"

      GenServer.stop(stream)
    end

    test "handles FAIL response" do
      fail = IO.iodata_to_binary(Protocol.encode(:fail, "No such file"))
      {:ok, stream} = MockStream.start_link(responses: [{:ok, fail}])

      {:ok, response} = GenServer.call(stream, :read)
      {:ok, {cmd, reason}, _} = Protocol.decode(response)

      assert cmd == :fail
      assert reason == "No such file"

      GenServer.stop(stream)
    end
  end

  describe "stat/3" do
    test "sends STAT request and parses response" do
      # STAT response is fixed 16 bytes: cmd(4) + mode(4) + size(4) + mtime(4)
      stat_response = <<Protocol.cmd_stat()::little-32, 0o100644::little-32, 1024::little-32, 1700000000::little-32>>

      {:ok, stream} = MockStream.start_link(test_pid: self(), responses: [{:ok, stat_response}])

      # Send STAT request
      :ok = GenServer.call(stream, {:write, Protocol.encode_stat("/sdcard/test.txt")})

      # Read and parse response
      {:ok, response} = GenServer.call(stream, :read)
      {:ok, {:stat, data}, _} = Protocol.decode(response)
      {:ok, stat} = Protocol.parse_stat(data)

      assert stat.mode == 0o100644
      assert stat.size == 1024
      assert stat.mtime == 1700000000

      writes = GenServer.call(stream, :get_writes)
      assert length(writes) == 1

      GenServer.stop(stream)
    end
  end

  describe "list/3" do
    test "collects DENT entries until DONE" do
      # DENT response: cmd(4) + mode(4) + size(4) + mtime(4) + namelen(4) + name
      name1 = "file1.txt"
      dent1 = <<Protocol.cmd_dent()::little-32, 0o100644::little-32, 100::little-32, 
                1700000000::little-32, byte_size(name1)::little-32, name1::binary>>
      
      name2 = "subdir"
      dent2 = <<Protocol.cmd_dent()::little-32, 0o40755::little-32, 4096::little-32,
                1700000001::little-32, byte_size(name2)::little-32, name2::binary>>
      
      # DONE response: cmd(4) + arg(4)
      done = <<Protocol.cmd_done()::little-32, 0::little-32>>

      {:ok, stream} = MockStream.start_link(
        test_pid: self(),
        responses: [{:ok, dent1}, {:ok, dent2}, {:ok, done}]
      )

      entries = collect_list_test(stream, [])
      assert length(entries) == 2

      [entry1, entry2] = entries
      assert entry1.name == "file1.txt"
      assert entry1.mode == 0o100644

      assert entry2.name == "subdir"
      assert entry2.mode == 0o40755

      GenServer.stop(stream)
    end
  end

  describe "recv_request encoding" do
    test "encodes RECV with correct path" do
      iodata = Protocol.encode_recv("/data/local/tmp/file.txt")
      binary = IO.iodata_to_binary(iodata)

      <<cmd::little-32, len::little-32, path::binary>> = binary
      assert cmd == Protocol.cmd_recv()
      assert path == "/data/local/tmp/file.txt"
      assert len == byte_size(path)
    end
  end

  # Helper to simulate data collection
  defp collect_data_test(stream, acc) do
    {:ok, response} = GenServer.call(stream, :read)
    case Protocol.decode(response) do
      {:ok, {:data, chunk}, _} ->
        collect_data_test(stream, acc <> chunk)
      {:ok, {:done, _}, _} ->
        acc
      {:ok, {:fail, reason}, _} ->
        {:error, reason}
    end
  end

  # Helper to simulate list collection
  defp collect_list_test(stream, acc) do
    {:ok, response} = GenServer.call(stream, :read)
    case Protocol.decode(response) do
      {:ok, {:dent, data}, _} ->
        {:ok, entry} = Protocol.parse_dent(data)
        collect_list_test(stream, [entry | acc])
      {:ok, {:done, _}, _} ->
        Enum.reverse(acc)
      {:ok, {:fail, reason}, _} ->
        {:error, reason}
    end
  end
end
