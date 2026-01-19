defmodule AdbShellEx.ADB.ConnectionTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Connection
  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet

  defmodule MockTransport do
    @behaviour AdbShellEx.ADB.Transport

    import Kernel, except: [send: 2]

    @impl true
    def connect(opts) do
      test_pid = Keyword.get(opts, :test_pid)
      responses = Keyword.get(opts, :responses, [])
      {:ok, %{test_pid: test_pid, responses: responses, response_index: 0}}
    end

    @impl true
    def close(_transport), do: :ok

    @impl true
    def send(%{test_pid: pid}, data) when is_pid(pid) do
      Kernel.send(pid, {:transport_send, IO.iodata_to_binary(data)})
      :ok
    end

    def send(_transport, _data), do: :ok

    @impl true
    def recv(%{responses: responses, response_index: idx} = _transport, _bytes, _timeout) do
      if idx < length(responses) do
        response = Enum.at(responses, idx)
        {:ok, response}
      else
        {:error, :timeout}
      end
    end
  end

  defmodule StatefulMockTransport do
    @behaviour AdbShellEx.ADB.Transport

    import Kernel, except: [send: 2]

    @impl true
    def connect(opts) do
      test_pid = Keyword.fetch!(opts, :test_pid)
      {:ok, %{test_pid: test_pid}}
    end

    @impl true
    def close(_transport), do: :ok

    @impl true
    def send(%{test_pid: pid}, data) do
      Kernel.send(pid, {:transport_send, IO.iodata_to_binary(data)})
      :ok
    end

    @impl true
    def recv(%{test_pid: pid}, _bytes, timeout) do
      Kernel.send(pid, {:transport_recv_called, self()})

      receive do
        {:mock_response, data} -> {:ok, data}
        {:mock_error, reason} -> {:error, reason}
      after
        timeout -> {:error, :timeout}
      end
    end
  end

  defmodule FailingTransport do
    @behaviour AdbShellEx.ADB.Transport

    import Kernel, except: [send: 2]

    @impl true
    def connect(_opts), do: {:error, :connection_refused}

    @impl true
    def close(_transport), do: :ok

    @impl true
    def send(_transport, _data), do: {:error, :not_connected}

    @impl true
    def recv(_transport, _bytes, _timeout), do: {:error, :not_connected}
  end

  describe "start_link/1" do
    test "starts the genserver with default options" do
      assert {:ok, pid} = Connection.start_link(transport: MockTransport)
      assert Process.alive?(pid)
      Connection.close(pid)
    end

    test "starts with custom transport module" do
      assert {:ok, pid} =
               Connection.start_link(transport: MockTransport, host: "192.168.1.1", port: 5555)

      assert Process.alive?(pid)
      Connection.close(pid)
    end
  end

  describe "connect/2" do
    test "successful connection without auth" do
      cnxn_response = build_cnxn_response()

      {:ok, pid} =
        Connection.start_link(
          transport: MockTransport,
          host: "localhost",
          port: 5555,
          test_pid: self(),
          responses: [cnxn_response]
        )

      assert :ok = Connection.connect(pid, 1000)
      Connection.close(pid)
    end

    test "connection failure returns error" do
      {:ok, pid} =
        Connection.start_link(
          transport: FailingTransport,
          host: "localhost"
        )

      assert {:error, :connection_refused} = Connection.connect(pid, 1000)
      Connection.close(pid)
    end
  end

  describe "register_stream/3 and unregister_stream/2" do
    test "registers and unregisters stream processes" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)

      Connection.register_stream(pid, 1, self())
      Process.sleep(10)

      Connection.unregister_stream(pid, 1)
      Process.sleep(10)

      Connection.close(pid)
    end
  end

  describe "route_packet/2" do
    test "routes packet to registered stream" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)

      Connection.register_stream(pid, 1, self())
      Process.sleep(10)

      packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 100,
        arg1: 1,
        data: "test data"
      }

      Connection.route_packet(pid, packet)

      assert_receive {:adb_packet, ^packet}, 100

      Connection.close(pid)
    end

    test "logs warning for unknown stream" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)

      packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 100,
        arg1: 999,
        data: "test data"
      }

      Connection.route_packet(pid, packet)
      Process.sleep(10)

      Connection.close(pid)
    end
  end

  describe "send_packet/2" do
    test "encodes and sends packet via transport" do
      test_pid = self()
      cnxn_response = build_cnxn_response()

      {:ok, pid} =
        Connection.start_link(
          transport: MockTransport,
          test_pid: test_pid,
          responses: [cnxn_response]
        )

      :ok = Connection.connect(pid, 1000)

      assert_receive {:transport_send, _cnxn_data}, 100

      packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 1,
        arg1: 2,
        data: "hello"
      }

      assert :ok = Connection.send_packet(pid, packet)
      assert_receive {:transport_send, wrte_data}, 100
      assert is_binary(wrte_data)

      Connection.close(pid)
    end
  end

  describe "open_stream/3" do
    test "registers caller before routing packets" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)

      assert {:ok, %{local_id: local_id}} = Connection.open_stream(pid, "shell:ls", 1000)

      packet = %Packet{
        cmd: Protocol.cmd_okay(),
        arg0: 2,
        arg1: local_id,
        data: <<>>
      }

      Connection.route_packet(pid, packet)

      assert_receive {:adb_packet, ^packet}, 100

      Connection.close(pid)
    end
  end

  describe "handle_info/2" do
    test "handles transport_data and parses packets" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)
      Connection.register_stream(pid, 1, self())
      Process.sleep(10)

      packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 100,
        arg1: 1,
        data: "incoming data"
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))
      send(pid, {:transport_data, encoded})

      assert_receive {:adb_packet, received_packet}, 100
      assert received_packet.cmd == Protocol.cmd_wrte()
      assert received_packet.data == "incoming data"

      Connection.close(pid)
    end

    test "buffers partial packets" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)
      Connection.register_stream(pid, 1, self())
      Process.sleep(10)

      packet = %Packet{
        cmd: Protocol.cmd_wrte(),
        arg0: 100,
        arg1: 1,
        data: "test"
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))
      {first_half, second_half} = String.split_at(encoded, 12)

      send(pid, {:transport_data, first_half})
      Process.sleep(10)
      refute_receive {:adb_packet, _}

      send(pid, {:transport_data, second_half})
      assert_receive {:adb_packet, _}, 100

      Connection.close(pid)
    end
  end

  describe "close/1" do
    test "stops the genserver" do
      {:ok, pid} = Connection.start_link(transport: MockTransport)
      ref = Process.monitor(pid)

      Connection.close(pid)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 100
    end
  end

  defp build_cnxn_response do
    banner = "device::test_device"

    packet = %Packet{
      cmd: Protocol.cmd_cnxn(),
      arg0: Protocol.version(),
      arg1: Protocol.max_adb_data(),
      data: banner
    }

    IO.iodata_to_binary(Packet.encode(packet))
  end
end
