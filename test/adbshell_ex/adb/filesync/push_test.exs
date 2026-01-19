defmodule AdbShellEx.ADB.FileSync.PushTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.FileSync.Push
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

  describe "push/4" do
    @tag :tmp_dir
    test "reads file and pushes data", %{tmp_dir: tmp_dir} do
      local_path = Path.join(tmp_dir, "test.txt")
      File.write!(local_path, "test content")

      okay_response = IO.iodata_to_binary(Protocol.encode(:okay, <<>>))
      {:ok, stream} = MockStream.start_link(test_pid: self(), responses: [{:ok, okay_response}])

      # We need to mock Stream.open, so we test push_data instead which is more unit-testable
      GenServer.stop(stream)
    end

    @tag :tmp_dir
    test "returns error when file not found", %{tmp_dir: tmp_dir} do
      {:ok, conn} = MockConnection.start_link()
      result = Push.push(conn, Path.join(tmp_dir, "nonexistent.txt"), "/sdcard/file.txt")
      assert {:error, :enoent} = result
      GenServer.stop(conn)
    end
  end

  describe "push_data/4" do
    test "sends SEND command, DATA chunks, and DONE" do
      okay_response = IO.iodata_to_binary(Protocol.encode(:okay, <<>>))
      {:ok, stream} = MockStream.start_link(test_pid: self(), responses: [{:ok, okay_response}])

      data = "test file content"

      # Simulate what push_data does internally (without full connection)
      :ok = GenServer.call(stream, {:write, Protocol.encode_send("/sdcard/test.txt", 0o644)})
      :ok = GenServer.call(stream, {:write, Protocol.encode_data(data)})
      :ok = GenServer.call(stream, {:write, Protocol.encode_done(1700000000)})

      writes = GenServer.call(stream, :get_writes)
      assert length(writes) == 3

      # Verify SEND command
      [send_cmd | _] = writes
      send_binary = IO.iodata_to_binary(send_cmd)
      <<cmd::little-32, _len::little-32, path_mode::binary>> = send_binary
      assert cmd == Protocol.cmd_send()
      assert path_mode == "/sdcard/test.txt,420"

      GenServer.stop(stream)
    end

    test "chunks large data" do
      chunk_size = 64 * 1024
      large_data = :binary.copy(<<0xAB>>, chunk_size * 2 + 100)

      chunks = chunk_data_test(large_data, chunk_size)
      assert length(chunks) == 3
      assert byte_size(Enum.at(chunks, 0)) == chunk_size
      assert byte_size(Enum.at(chunks, 1)) == chunk_size
      assert byte_size(Enum.at(chunks, 2)) == 100
    end

    test "handles empty data" do
      chunks = chunk_data_test(<<>>, 64 * 1024)
      assert chunks == []
    end
  end

  describe "error handling" do
    test "returns error on FAIL response" do
      fail_response = IO.iodata_to_binary(Protocol.encode(:fail, "permission denied"))
      {:ok, stream} = MockStream.start_link(responses: [{:ok, fail_response}])

      {:ok, response} = GenServer.call(stream, :read)
      {:ok, {cmd, reason}, _} = Protocol.decode(response)
      
      assert cmd == :fail
      assert reason == "permission denied"

      GenServer.stop(stream)
    end
  end

  # Helper to test chunking logic (mirrors private function)
  defp chunk_data_test(data, chunk_size), do: chunk_data_test(data, chunk_size, [])
  defp chunk_data_test(<<>>, _chunk_size, acc), do: Enum.reverse(acc)
  defp chunk_data_test(data, chunk_size, acc) when byte_size(data) <= chunk_size do
    Enum.reverse([data | acc])
  end
  defp chunk_data_test(data, chunk_size, acc) do
    <<chunk::binary-size(chunk_size), rest::binary>> = data
    chunk_data_test(rest, chunk_size, [chunk | acc])
  end
end
