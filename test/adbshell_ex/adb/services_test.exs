defmodule AdbShellEx.ADB.ServicesTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Services
  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet

  defmodule MockConnection do
    use GenServer

    def start_link(opts \\ []) do
      GenServer.start_link(__MODULE__, opts)
    end

    def init(opts) do
      {:ok, %{
        test_pid: Keyword.get(opts, :test_pid),
        responses: Keyword.get(opts, :responses, []),
        sent_packets: []
      }}
    end

    def handle_call({:open_stream, service}, from, state) do
      if state.test_pid, do: send(state.test_pid, {:open_stream, service})
      if state.test_pid, do: send(state.test_pid, {:stream_registered, elem(from, 0)})
      {:reply, {:ok, %{local_id: 1, remote_id: 2}}, state}
    end

    def handle_call({:send_packet, packet}, _from, state) do
      if state.test_pid, do: send(state.test_pid, {:packet_sent, packet})
      {:reply, :ok, %{state | sent_packets: [packet | state.sent_packets]}}
    end

    def handle_cast({:register_stream, _local_id, stream_pid}, state) do
      if state.test_pid, do: send(state.test_pid, {:stream_registered, stream_pid})
      {:noreply, Map.put(state, :stream_pid, stream_pid)}
    end

    def handle_cast({:unregister_stream, _local_id}, state) do
      {:noreply, state}
    end

    def get_stream_pid(conn) do
      GenServer.call(conn, :get_stream_pid)
    end

    def handle_call(:get_stream_pid, _from, state) do
      {:reply, Map.get(state, :stream_pid), state}
    end
  end

  defp start_mock_conn(opts \\ []) do
    {:ok, conn} = MockConnection.start_link([test_pid: self()] ++ opts)
    conn
  end

  defp send_okay_to_stream(stream_pid, remote_id \\ 2) do
    # Small delay to ensure wait_ready is called before we send OKAY
    Process.sleep(10)
    okay_packet = %Packet{
      cmd: Protocol.cmd_okay(),
      arg0: remote_id,
      arg1: 1,
      data: <<>>
    }
    send(stream_pid, {:adb_packet, okay_packet})
  end

  defp send_data_to_stream(stream_pid, data) do
    wrte_packet = %Packet{
      cmd: Protocol.cmd_wrte(),
      arg0: 2,
      arg1: 1,
      data: data
    }
    send(stream_pid, {:adb_packet, wrte_packet})
  end

  defp close_stream(stream_pid) do
    clse_packet = %Packet{
      cmd: Protocol.cmd_clse(),
      arg0: 2,
      arg1: 1,
      data: <<>>
    }
    send(stream_pid, {:adb_packet, clse_packet})
  end

  describe "shell/3" do
    test "opens shell service with command" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.shell(conn, "ls -la")
      end)

      assert_receive {:open_stream, "shell:ls -la"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "file1.txt\nfile2.txt\n")
      close_stream(stream_pid)

      assert {:ok, "file1.txt\nfile2.txt\n"} = Task.await(task)
      GenServer.stop(conn)
    end

    test "returns decoded output" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.shell(conn, "echo hello")
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)
      send_data_to_stream(stream_pid, "hello\n")
      close_stream(stream_pid)

      assert {:ok, "hello\n"} = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "exec/3" do
    test "opens exec service with command" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.exec(conn, "cat /data/file")
      end)

      assert_receive {:open_stream, "exec:cat /data/file"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, <<0x00, 0x01, 0x02>>)
      close_stream(stream_pid)

      assert {:ok, <<0x00, 0x01, 0x02>>} = Task.await(task)
      GenServer.stop(conn)
    end

    test "returns raw binary without decoding" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.exec(conn, "binary_command")
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)
      binary_data = <<0xFF, 0xFE, 0x00, 0x01>>
      send_data_to_stream(stream_pid, binary_data)
      close_stream(stream_pid)

      assert {:ok, ^binary_data} = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "shell_streaming/4" do
    test "calls callback for each chunk" do
      conn = start_mock_conn()
      test_pid = self()
      chunks = []
      
      task = Task.async(fn ->
        Services.shell_streaming(conn, "logcat", fn chunk ->
          send(test_pid, {:chunk, chunk})
        end)
      end)

      assert_receive {:open_stream, "shell:logcat"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "line1\n")
      assert_receive {:chunk, "line1\n"}, 500

      send_data_to_stream(stream_pid, "line2\n")
      assert_receive {:chunk, "line2\n"}, 500

      close_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "reboot/2" do
    test "opens reboot service with nil target" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.reboot(conn, nil)
      end)

      assert_receive {:open_stream, "reboot:"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end

    test "opens reboot service with empty target" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.reboot(conn, "")
      end)

      assert_receive {:open_stream, "reboot:"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end

    test "opens reboot service with specific target" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.reboot(conn, "bootloader")
      end)

      assert_receive {:open_stream, "reboot:bootloader"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "root/1" do
    test "opens root service and reads response" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.root(conn)
      end)

      assert_receive {:open_stream, "root:"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "restarting adbd as root\n")
      close_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "unroot/1" do
    test "opens unroot service and reads response" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.unroot(conn)
      end)

      assert_receive {:open_stream, "unroot:"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "restarting adbd as non root\n")
      close_stream(stream_pid)

      assert :ok = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "getprop/2 (all properties)" do
    test "parses property output into map" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.getprop(conn)
      end)

      assert_receive {:open_stream, "shell:getprop"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      output = """
      [ro.build.version.sdk]: [33]
      [ro.product.model]: [Pixel 6]
      [ro.product.brand]: [google]
      """
      send_data_to_stream(stream_pid, output)
      close_stream(stream_pid)

      assert {:ok, props} = Task.await(task)
      assert props["ro.build.version.sdk"] == "33"
      assert props["ro.product.model"] == "Pixel 6"
      assert props["ro.product.brand"] == "google"
      GenServer.stop(conn)
    end

    test "handles empty property values" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.getprop(conn)
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      output = "[ro.empty.prop]: []\n"
      send_data_to_stream(stream_pid, output)
      close_stream(stream_pid)

      assert {:ok, props} = Task.await(task)
      assert props["ro.empty.prop"] == ""
      GenServer.stop(conn)
    end

    test "ignores malformed lines" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.getprop(conn)
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      output = """
      [valid.prop]: [value]
      malformed line
      another bad line: no brackets
      [another.valid]: [test]
      """
      send_data_to_stream(stream_pid, output)
      close_stream(stream_pid)

      assert {:ok, props} = Task.await(task)
      assert map_size(props) == 2
      assert props["valid.prop"] == "value"
      assert props["another.valid"] == "test"
      GenServer.stop(conn)
    end
  end

  describe "getprop/3 (specific property)" do
    test "returns specific property value" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.getprop(conn, "ro.build.version.sdk", [])
      end)

      assert_receive {:open_stream, "shell:getprop ro.build.version.sdk"}, 500
      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "33\n")
      close_stream(stream_pid)

      assert {:ok, "33"} = Task.await(task)
      GenServer.stop(conn)
    end

    test "trims whitespace from result" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.getprop(conn, "ro.product.model", [])
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)

      send_data_to_stream(stream_pid, "  Pixel 6  \n")
      close_stream(stream_pid)

      assert {:ok, "Pixel 6"} = Task.await(task)
      GenServer.stop(conn)
    end
  end

  describe "decode_output/1" do
    test "handles valid UTF-8" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.shell(conn, "echo test")
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)
      send_data_to_stream(stream_pid, "hello world")
      close_stream(stream_pid)

      assert {:ok, "hello world"} = Task.await(task)
      GenServer.stop(conn)
    end

    test "handles UTF-8 with special characters" do
      conn = start_mock_conn()
      
      task = Task.async(fn ->
        Services.shell(conn, "echo test")
      end)

      assert_receive {:stream_registered, stream_pid}, 500
      send_okay_to_stream(stream_pid)
      send_data_to_stream(stream_pid, "日本語テスト")
      close_stream(stream_pid)

      assert {:ok, "日本語テスト"} = Task.await(task)
      GenServer.stop(conn)
    end
  end
end
