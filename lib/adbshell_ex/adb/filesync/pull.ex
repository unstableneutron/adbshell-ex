defmodule AdbShellEx.ADB.FileSync.Pull do
  @moduledoc "Pull files from Android device"

  alias AdbShellEx.ADB.Stream
  alias AdbShellEx.ADB.FileSync.Protocol

  @doc """
  Pull a file from the device.
  
  ## Options
  
  - `:timeout` - Timeout in ms (default: 60_000)
  """
  @spec pull(pid(), String.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def pull(conn, remote_path, local_path, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 60_000)

    with {:ok, stream} <- Stream.open(conn, "sync:", timeout),
         {:ok, data} <- do_pull(stream, remote_path, timeout) do
      send_quit(stream)
      Stream.close(stream)
      File.write(local_path, data)
    end
  end

  @doc "Pull file data to memory"
  @spec pull_data(pid(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def pull_data(conn, remote_path, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 60_000)

    with {:ok, stream} <- Stream.open(conn, "sync:", timeout),
         {:ok, data} <- do_pull(stream, remote_path, timeout) do
      send_quit(stream)
      Stream.close(stream)
      {:ok, data}
    end
  end

  @doc "Get file stat"
  @spec stat(pid(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def stat(conn, remote_path, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 10_000)

    with {:ok, stream} <- Stream.open(conn, "sync:", timeout) do
      :ok = Stream.write(stream, Protocol.encode_stat(remote_path), timeout)
      
      result = case read_message(stream, timeout, <<>>) do
        {:ok, :stat, data, _rest} -> Protocol.parse_stat(data)
        {:ok, :fail, reason, _rest} -> {:error, {:stat_failed, reason}}
        error -> error
      end
      
      send_quit(stream)
      Stream.close(stream)
      result
    end
  end

  @doc "List directory contents"
  @spec list(pid(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def list(conn, remote_path, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 30_000)

    with {:ok, stream} <- Stream.open(conn, "sync:", timeout) do
      :ok = Stream.write(stream, Protocol.encode_list(remote_path), timeout)
      result = collect_list(stream, timeout, [])
      send_quit(stream)
      Stream.close(stream)
      result
    end
  end

  # Private

  defp do_pull(stream, remote_path, timeout) do
    :ok = Stream.write(stream, Protocol.encode_recv(remote_path), timeout)
    collect_data(stream, timeout, <<>>, <<>>)
  end

  defp collect_data(stream, timeout, acc, buffer) do
    case read_message(stream, timeout, buffer) do
      {:ok, :data, chunk, rest} ->
        collect_data(stream, timeout, <<acc::binary, chunk::binary>>, rest)
      {:ok, :done, _, _rest} ->
        {:ok, acc}
      {:ok, :fail, reason, _rest} ->
        {:error, {:pull_failed, reason}}
      error -> error
    end
  end

  defp collect_list(stream, timeout, acc) do
    collect_list(stream, timeout, acc, <<>>)
  end

  defp collect_list(stream, timeout, acc, buffer) do
    case read_message(stream, timeout, buffer) do
      {:ok, :dent, data, rest} ->
        case Protocol.parse_dent(data) do
          {:ok, entry} -> collect_list(stream, timeout, [entry | acc], rest)
          _ -> collect_list(stream, timeout, acc, rest)
        end
      {:ok, :done, _, _rest} ->
        {:ok, Enum.reverse(acc)}
      {:ok, :fail, reason, _rest} ->
        {:error, {:list_failed, reason}}
      error -> error
    end
  end

  defp read_message(stream, timeout, buffer) do
    case Protocol.decode(buffer) do
      {:ok, {cmd, data}, rest} ->
        {:ok, cmd, data, rest}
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
end
