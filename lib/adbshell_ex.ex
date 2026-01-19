defmodule AdbShellEx do
  @moduledoc """
  ADB (Android Debug Bridge) client library for Elixir.

  ## Usage

      # TCP connection
      {:ok, conn} = AdbShellEx.connect(host: "192.168.1.100")
      {:ok, output} = AdbShellEx.shell(conn, "ls -la")

      # USB connection (requires usb package)
      {:ok, conn} = AdbShellEx.connect(transport: :usb, serial: "XXXXXXXX")
  """

  alias AdbShellEx.ADB.{Connection, Services}
  alias AdbShellEx.ADB.FileSync.{Push, Pull}

  @type conn :: pid()
  @type transport :: :tcp | :usb

  @doc """
  Connect to an Android device.

  ## Options

  - `:transport` - `:tcp` (default) or `:usb`
  - `:host` - Host for TCP connection (default: "localhost")
  - `:port` - Port for TCP connection (default: 5555)
  - `:serial` - Device serial for USB connection
  - `:private_key` - Path to RSA private key for authentication
  - `:timeout` - Connection timeout in ms (default: 5000)
  """
  @spec connect(keyword()) :: {:ok, conn()} | {:error, term()}
  def connect(opts \\ []) do
    transport =
      case Keyword.get(opts, :transport, :tcp) do
        :tcp -> AdbShellEx.ADB.Transport.TCP
        :usb -> AdbShellEx.ADB.Transport.USB
      end

    conn_opts = Keyword.put(opts, :transport, transport)

    with {:ok, conn} <- Connection.start_link(conn_opts),
         :ok <- Connection.connect(conn, Keyword.get(opts, :timeout, 10_000)) do
      {:ok, conn}
    end
  end

  @doc "Disconnect from device"
  @spec disconnect(conn()) :: :ok
  def disconnect(conn), do: Connection.close(conn)

  @doc "Execute shell command"
  @spec shell(conn(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  defdelegate shell(conn, command, opts \\ []), to: Services

  @doc "Execute command with binary output"
  @spec exec(conn(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  defdelegate exec(conn, command, opts \\ []), to: Services

  @doc "Reboot device"
  @spec reboot(conn(), String.t() | nil) :: :ok | {:error, term()}
  defdelegate reboot(conn, target \\ nil), to: Services

  @doc "Push file to device"
  @spec push(conn(), Path.t(), String.t(), keyword()) :: :ok | {:error, term()}
  defdelegate push(conn, local_path, remote_path, opts \\ []), to: Push

  @doc "Pull file from device"
  @spec pull(conn(), String.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  defdelegate pull(conn, remote_path, local_path, opts \\ []), to: Pull

  @doc "Get file stat"
  @spec stat(conn(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  defdelegate stat(conn, remote_path, opts \\ []), to: Pull

  @doc "List directory"
  @spec list(conn(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  defdelegate list(conn, remote_path, opts \\ []), to: Pull
end
