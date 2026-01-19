defmodule AdbShellEx.ADB.FileSync.Push do
  @moduledoc "Push files to Android device"

  alias AdbShellEx.ADB.Connection
  alias AdbShellEx.ADB.Stream
  alias AdbShellEx.ADB.FileSync.Protocol

  @max_chunk_size 64 * 1024  # 64KB chunks

  @doc """
  Push a local file to the device.
  
  ## Options
  
  - `:mode` - File mode (default: 0o644)
  - `:mtime` - Modification time (default: current time)
  - `:timeout` - Timeout in ms (default: 60_000)
  """
  @spec push(pid(), Path.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def push(conn, local_path, remote_path, opts \\ []) do
    mode = Keyword.get(opts, :mode, 0o644)
    mtime = Keyword.get(opts, :mtime, System.system_time(:second))
    timeout = Keyword.get(opts, :timeout, 60_000)

    with {:ok, data} <- File.read(local_path),
         {:ok, stream} <- Stream.open(conn, "sync:", timeout) do
      result = do_push(stream, remote_path, data, mode, mtime, timeout, chunk_size(conn))
      send_quit(stream)
      Stream.close(stream)
      result
    end
  end

  @doc "Push binary data directly"
  @spec push_data(pid(), binary(), String.t(), keyword()) :: :ok | {:error, term()}
  def push_data(conn, data, remote_path, opts \\ []) do
    mode = Keyword.get(opts, :mode, 0o644)
    mtime = Keyword.get(opts, :mtime, System.system_time(:second))
    timeout = Keyword.get(opts, :timeout, 60_000)

    with {:ok, stream} <- Stream.open(conn, "sync:", timeout) do
      result = do_push(stream, remote_path, data, mode, mtime, timeout, chunk_size(conn))
      send_quit(stream)
      Stream.close(stream)
      result
    end
  end

  # Private

  defp do_push(stream, remote_path, data, mode, mtime, timeout, chunk_size) do
    # Send SEND command
    :ok = Stream.write(stream, Protocol.encode_send(remote_path, mode), timeout)

    # Send DATA chunks
    chunks = chunk_data(data, chunk_size)
    Enum.each(chunks, fn chunk ->
      Stream.write(stream, Protocol.encode_data(chunk), timeout)
    end)

    # Send DONE
    :ok = Stream.write(stream, Protocol.encode_done(mtime), timeout)

    # Wait for OKAY or FAIL
    case read_response(stream, timeout) do
      {:ok, :okay, _} -> :ok
      {:ok, :fail, reason} -> {:error, {:push_failed, reason}}
      {:error, _} = error -> error
    end
  end

  defp chunk_data(data, chunk_size) do
    chunk_data(data, chunk_size, [])
  end

  defp chunk_data(<<>>, _chunk_size, acc), do: Enum.reverse(acc)
  defp chunk_data(data, chunk_size, acc) when byte_size(data) <= chunk_size do
    Enum.reverse([data | acc])
  end
  defp chunk_data(data, chunk_size, acc) do
    <<chunk::binary-size(chunk_size), rest::binary>> = data
    chunk_data(rest, chunk_size, [chunk | acc])
  end

  defp read_response(stream, timeout) do
    read_message(stream, timeout, <<>>)
  end

  defp read_message(stream, timeout, buffer) do
    case Protocol.decode(buffer) do
      {:ok, {cmd, data}, _rest} ->
        {:ok, cmd, data}
      {:more, _} ->
        case Stream.read(stream, timeout) do
          {:ok, new_data} ->
            read_message(stream, timeout, buffer <> new_data)
          error -> error
        end
    end
  end

  defp send_quit(stream) do
    Stream.write(stream, Protocol.encode_quit(), 1000)
  end

  defp chunk_size(conn) do
    max_payload = Connection.max_payload(conn)

    payload_limit =
      case max_payload do
        payload when is_integer(payload) and payload > 0 -> max(div(payload, 2), 1)
        _ -> @max_chunk_size
      end

    min(@max_chunk_size, payload_limit)
  end
end
