defmodule AdbShellEx.ADB.StreamTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Stream
  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet

  defmodule MockConnection do
    use GenServer

    def start_link(opts \\ []) do
      GenServer.start_link(__MODULE__, opts)
    end

    def init(opts) do
      {:ok,
       %{
         test_pid: Keyword.get(opts, :test_pid),
         sent_packets: [],
         open_stream_result: Keyword.get(opts, :open_stream_result, {:ok, %{local_id: 1}})
       }}
    end

    def handle_call({:open_stream, _service}, _from, state) do
      {:reply, state.open_stream_result, state}
    end

    def handle_call({:send_packet, packet}, _from, state) do
      if state.test_pid, do: send(state.test_pid, {:packet_sent, packet})
      {:reply, :ok, %{state | sent_packets: [packet | state.sent_packets]}}
    end

    def handle_cast({:register_stream, _local_id, _stream_pid}, state) do
      {:noreply, state}
    end

    def handle_cast({:unregister_stream, _local_id}, state) do
      {:noreply, state}
    end
  end

  defp start_mock_conn(opts \\ []) do
    {:ok, conn} = MockConnection.start_link(opts)
    conn
  end

  describe "open/3" do
    test "returns error when open_stream fails" do
      conn = start_mock_conn(open_stream_result: {:error, :open_failed})

      assert {:error, :open_failed} = Stream.open(conn, "shell:ls", 100)

      GenServer.stop(conn)
    end
  end

  describe "start_link/1 and init/1" do
    test "initializes with required opts" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      assert Process.alive?(pid)
      assert Stream.status(pid) == :ready
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "returns error on missing required opts" do
      conn = start_mock_conn()

      Process.flag(:trap_exit, true)
      result = Stream.start_link(conn: conn)

      got_error =
        case result do
          {:error, _} ->
            true

          {:ok, _pid} ->
            receive do
              {:EXIT, _, _} -> true
            after
              100 -> false
            end
        end

      assert got_error

      GenServer.stop(conn)
    end
  end

  describe "status/1" do
    test "returns :ready for new stream" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      assert Stream.status(pid) == :ready
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "write/3" do
    test "sends WRTE packet to connection" do
      conn = start_mock_conn(test_pid: self())
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      assert :ok = Stream.write(pid, "hello")

      assert_receive {:packet_sent, packet}, 100
      assert packet.cmd == Protocol.cmd_wrte()
      assert packet.arg0 == 1
      assert packet.arg1 == 2
      assert packet.data == "hello"

      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "returns error when stream is closed" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      clse_packet = %Packet{
        cmd: Protocol.cmd_clse(),
        arg0: 2,
        arg1: 1,
        data: <<>>
      }

      send(pid, {:adb_packet, clse_packet})
      Process.sleep(10)

      assert {:error, :closed} = Stream.write(pid, "data")
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "read/2" do
    test "returns buffer contents immediately if data available" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      wrte_packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 2,
        arg1: 1,
        data: "test data"
      }

      send(pid, {:adb_packet, wrte_packet})
      Process.sleep(10)

      assert {:ok, "test data"} = Stream.read(pid)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "returns empty when closed and no data" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      clse_packet = %Packet{
        cmd: Protocol.cmd_clse(),
        arg0: 2,
        arg1: 1,
        data: <<>>
      }

      send(pid, {:adb_packet, clse_packet})
      Process.sleep(10)

      assert {:ok, <<>>} = Stream.read(pid)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "waits for data when buffer is empty" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      test_pid = self()

      reader =
        spawn(fn ->
          result = Stream.read(pid, 1000)
          send(test_pid, {:read_result, result})
        end)

      Process.sleep(50)

      wrte_packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 2,
        arg1: 1,
        data: "delayed data"
      }

      send(pid, {:adb_packet, wrte_packet})

      assert_receive {:read_result, {:ok, "delayed data"}}, 1000
      refute Process.alive?(reader)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "read_until_close/2" do
    test "returns accumulated data when stream closes" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      test_pid = self()

      _reader =
        spawn(fn ->
          result = Stream.read_until_close(pid, 5000)
          send(test_pid, {:read_result, result})
        end)

      Process.sleep(50)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "chunk1"}})
      Process.sleep(10)
      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "chunk2"}})
      Process.sleep(10)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_clse(), arg0: 2, arg1: 1, data: <<>>}})

      assert_receive {:read_result, {:ok, "chunk1chunk2"}}, 1000
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "returns immediately if already closed" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_clse(), arg0: 2, arg1: 1, data: <<>>}})
      Process.sleep(10)

      assert {:ok, <<>>} = Stream.read_until_close(pid)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "includes buffered data on close" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "buffered"}})
      Process.sleep(10)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_clse(), arg0: 2, arg1: 1, data: <<>>}})
      Process.sleep(10)

      assert {:ok, "buffered"} = Stream.read_until_close(pid)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "buffering behavior" do
    test "accumulates multiple WRTE packets" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "a"}})
      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "b"}})
      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "c"}})
      Process.sleep(50)

      assert {:ok, "abc"} = Stream.read(pid)
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "clears buffer after read" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "data"}})
      Process.sleep(10)

      {:ok, "data"} = Stream.read(pid)

      test_pid = self()

      spawn(fn ->
        result = Stream.read(pid, 100)
        send(test_pid, {:read_result, result})
      end)

      Process.sleep(20)
      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "more"}})

      assert_receive {:read_result, {:ok, "more"}}, 500
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "packet handling" do
    test "OKAY packet sets status to ready" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      okay_packet = %Packet{
        cmd: Protocol.cmd_okay(),
        arg0: 2,
        arg1: 1,
        data: <<>>
      }

      send(pid, {:adb_packet, okay_packet})
      Process.sleep(10)

      assert Stream.status(pid) == :ready
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "CLSE packet sets status to closed" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      clse_packet = %Packet{
        cmd: Protocol.cmd_clse(),
        arg0: 2,
        arg1: 1,
        data: <<>>
      }

      send(pid, {:adb_packet, clse_packet})
      Process.sleep(10)

      assert Stream.status(pid) == :closed
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "unexpected packet is logged but doesn't crash" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)

      unexpected_packet = %Packet{
        cmd: Protocol.cmd_open(),
        arg0: 1,
        arg1: 0,
        data: "shell:ls"
      }

      send(pid, {:adb_packet, unexpected_packet})
      Process.sleep(10)

      assert Process.alive?(pid)
      assert Stream.status(pid) == :ready
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end

  describe "close/1" do
    test "stops the stream process" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      ref = Process.monitor(pid)

      Stream.close(pid)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
      GenServer.stop(conn)
    end
  end

  describe "waiter notification" do
    test "notifies simple waiters when data arrives" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      test_pid = self()

      spawn(fn ->
        result = Stream.read(pid, 1000)
        send(test_pid, {:waiter1, result})
      end)

      spawn(fn ->
        result = Stream.read(pid, 1000)
        send(test_pid, {:waiter2, result})
      end)

      Process.sleep(50)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "data"}})

      assert_receive {:waiter1, {:ok, "data"}}, 500
      assert_receive {:waiter2, {:ok, "data"}}, 500
      GenServer.stop(pid)
      GenServer.stop(conn)
    end

    test "notifies until_close waiters on stream close" do
      conn = start_mock_conn()
      {:ok, pid} = Stream.start_link(conn: conn, local_id: 1, remote_id: 2)
      test_pid = self()

      spawn(fn ->
        result = Stream.read_until_close(pid, 5000)
        send(test_pid, {:until_close_waiter, result})
      end)

      Process.sleep(50)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_wrte(), arg0: 2, arg1: 1, data: "final"}})
      Process.sleep(10)

      send(pid, {:adb_packet, %Packet{cmd: Protocol.cmd_clse(), arg0: 2, arg1: 1, data: <<>>}})

      assert_receive {:until_close_waiter, {:ok, "final"}}, 500
      GenServer.stop(pid)
      GenServer.stop(conn)
    end
  end
end
