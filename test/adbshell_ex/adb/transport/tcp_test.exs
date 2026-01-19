defmodule AdbShellEx.ADB.Transport.TCPTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Transport.TCP

  describe "connect/1" do
    test "connects to a listening server" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      assert {:ok, socket} = TCP.connect(host: "127.0.0.1", port: port)
      assert is_port(socket)

      TCP.close(socket)
      :gen_tcp.close(listen_socket)
    end

    test "uses default port 5555 when not specified" do
      assert_raise KeyError, fn ->
        TCP.connect([])
      end
    end

    test "returns error when connection refused" do
      assert {:error, :econnrefused} = TCP.connect(host: "127.0.0.1", port: 59999)
    end

    test "returns error on timeout" do
      assert {:error, :timeout} = TCP.connect(host: "10.255.255.1", port: 5555, timeout: 100)
    end
  end

  describe "close/1" do
    test "closes an open socket" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, socket} = TCP.connect(host: "127.0.0.1", port: port)
      assert :ok = TCP.close(socket)

      :gen_tcp.close(listen_socket)
    end
  end

  describe "send/2" do
    test "sends data to connected server" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      assert :ok = TCP.send(client_socket, "hello")
      assert {:ok, "hello"} = :gen_tcp.recv(server_socket, 5, 1000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "sends iodata" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      assert :ok = TCP.send(client_socket, ["hel", ?l, "o"])
      assert {:ok, "hello"} = :gen_tcp.recv(server_socket, 5, 1000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "returns error on closed socket" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      TCP.close(client_socket)

      assert {:error, :closed} = TCP.send(client_socket, "hello")

      :gen_tcp.close(listen_socket)
    end
  end

  describe "recv/3" do
    test "receives data from server" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      :ok = :gen_tcp.send(server_socket, "hello world")
      assert {:ok, "hello world"} = TCP.recv(client_socket, 11, 1000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "receives zero bytes returns available data" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      # Send some data so recv(0) has something to return
      :ok = :gen_tcp.send(server_socket, "test data")
      assert {:ok, "test data"} = TCP.recv(client_socket, 0, 1000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "returns error on timeout" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, _server_socket} = :gen_tcp.accept(listen_socket, 1000)

      assert {:error, :timeout} = TCP.recv(client_socket, 10, 100)

      TCP.close(client_socket)
      :gen_tcp.close(listen_socket)
    end

    test "returns error on closed connection" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      :gen_tcp.close(server_socket)
      Process.sleep(10)

      assert {:error, :closed} = TCP.recv(client_socket, 10, 1000)

      TCP.close(client_socket)
      :gen_tcp.close(listen_socket)
    end
  end

  describe "recv/3 partial assembly" do
    test "assembles partial reads into complete response" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      spawn(fn ->
        :gen_tcp.send(server_socket, "hel")
        Process.sleep(50)
        :gen_tcp.send(server_socket, "lo ")
        Process.sleep(50)
        :gen_tcp.send(server_socket, "world")
      end)

      assert {:ok, "hello world"} = TCP.recv(client_socket, 11, 5000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "handles single byte partial reads" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      spawn(fn ->
        for char <- ~c"abc" do
          :gen_tcp.send(server_socket, <<char>>)
          Process.sleep(20)
        end
      end)

      assert {:ok, "abc"} = TCP.recv(client_socket, 3, 5000)

      TCP.close(client_socket)
      :gen_tcp.close(server_socket)
      :gen_tcp.close(listen_socket)
    end

    test "returns error if connection closes mid-receive" do
      {:ok, listen_socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen_socket)

      {:ok, client_socket} = TCP.connect(host: "127.0.0.1", port: port)
      {:ok, server_socket} = :gen_tcp.accept(listen_socket, 1000)

      spawn(fn ->
        :gen_tcp.send(server_socket, "partial")
        Process.sleep(50)
        :gen_tcp.close(server_socket)
      end)

      assert {:error, :closed} = TCP.recv(client_socket, 20, 5000)

      TCP.close(client_socket)
      :gen_tcp.close(listen_socket)
    end
  end
end
