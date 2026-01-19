defmodule AdbShellEx.ADB.Transport.TCP do
  @moduledoc "TCP transport using :gen_tcp"
  @behaviour AdbShellEx.ADB.Transport

  @default_port 5555
  @default_timeout 5000

  @impl true
  def connect(opts) do
    host = Keyword.fetch!(opts, :host) |> to_charlist()
    port = Keyword.get(opts, :port, @default_port)
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    tcp_opts = [:binary, active: false, packet: :raw]
    :gen_tcp.connect(host, port, tcp_opts, timeout)
  end

  @impl true
  def close(socket), do: :gen_tcp.close(socket)

  @impl true
  def send(socket, data), do: :gen_tcp.send(socket, data)

  @impl true
  def recv(socket, 0, timeout), do: :gen_tcp.recv(socket, 0, timeout)
  def recv(socket, bytes, timeout) when bytes > 0, do: recv_all(socket, bytes, timeout, <<>>)

  defp recv_all(_socket, 0, _timeout, acc), do: {:ok, acc}
  defp recv_all(socket, remaining, timeout, acc) do
    case :gen_tcp.recv(socket, remaining, timeout) do
      {:ok, data} ->
        received = byte_size(data)
        if received >= remaining do
          {:ok, <<acc::binary, data::binary>>}
        else
          recv_all(socket, remaining - received, timeout, <<acc::binary, data::binary>>)
        end
      {:error, _} = error -> error
    end
  end
end
