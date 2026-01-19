defmodule AdbShellEx.ADB.Services do
  @moduledoc """
  High-level ADB service wrappers.
  
  Provides convenient APIs for common ADB operations:
  - shell: Execute shell commands
  - exec: Execute commands with binary output
  - reboot: Reboot device
  """

  alias AdbShellEx.ADB.Stream

  @type conn :: pid()

  @doc """
  Execute a shell command and return output as string.
  
  ## Examples
  
      {:ok, output} = Services.shell(conn, "ls -la")
      {:ok, output} = Services.shell(conn, "echo hello", timeout: 5_000)
  """
  @spec shell(conn(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def shell(conn, command, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 30_000)
    service = "shell:" <> command
    
    with {:ok, stream} <- Stream.open(conn, service, timeout),
         {:ok, output} <- Stream.read_until_close(stream, timeout) do
      Stream.close(stream)
      {:ok, decode_output(output)}
    end
  end

  @doc """
  Execute a command with binary output (no shell interpretation).
  
  Similar to shell/3 but returns raw binary data without decoding.
  """
  @spec exec(conn(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def exec(conn, command, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 30_000)
    service = "exec:" <> command
    
    with {:ok, stream} <- Stream.open(conn, service, timeout),
         {:ok, output} <- Stream.read_until_close(stream, timeout) do
      Stream.close(stream)
      {:ok, output}
    end
  end

  @doc """
  Execute a shell command in streaming mode with callback.
  
  ## Examples
  
      Services.shell_streaming(conn, "logcat", fn chunk ->
        IO.write(chunk)
      end)
  """
  @spec shell_streaming(conn(), String.t(), (binary() -> any()), keyword()) :: :ok | {:error, term()}
  def shell_streaming(conn, command, callback, opts \\ []) when is_function(callback, 1) do
    timeout = Keyword.get(opts, :timeout, :infinity)
    service = "shell:" <> command
    
    with {:ok, stream} <- Stream.open(conn, service, 10_000) do
      stream_loop(stream, callback, timeout)
    end
  end

  @doc """
  Reboot the device.
  
  ## Targets
  
  - `nil` or `""` - Normal reboot
  - `"bootloader"` - Reboot to bootloader
  - `"recovery"` - Reboot to recovery
  - `"sideload"` - Reboot to sideload mode
  """
  @spec reboot(conn(), String.t() | nil) :: :ok | {:error, term()}
  def reboot(conn, target \\ nil) do
    service = case target do
      nil -> "reboot:"
      "" -> "reboot:"
      target -> "reboot:" <> target
    end
    
    case Stream.open(conn, service, 5_000) do
      {:ok, stream} ->
        Stream.close(stream)
        :ok
      error -> error
    end
  end

  @doc """
  Restart ADB daemon with root privileges.
  """
  @spec root(conn()) :: :ok | {:error, term()}
  def root(conn) do
    case Stream.open(conn, "root:", 5_000) do
      {:ok, stream} ->
        {:ok, _output} = Stream.read_until_close(stream, 5_000)
        Stream.close(stream)
        :ok
      error -> error
    end
  end

  @doc """
  Restart ADB daemon without root privileges.
  """
  @spec unroot(conn()) :: :ok | {:error, term()}
  def unroot(conn) do
    case Stream.open(conn, "unroot:", 5_000) do
      {:ok, stream} ->
        {:ok, _output} = Stream.read_until_close(stream, 5_000)
        Stream.close(stream)
        :ok
      error -> error
    end
  end

  @doc """
  Get device properties.
  
  Returns a map of property_name => value.
  """
  @spec getprop(conn(), keyword()) :: {:ok, %{String.t() => String.t()}} | {:error, term()}
  def getprop(conn, opts \\ []) do
    case shell(conn, "getprop", opts) do
      {:ok, output} ->
        props = output
        |> String.split("\n", trim: true)
        |> Enum.map(&parse_prop_line/1)
        |> Enum.reject(&is_nil/1)
        |> Map.new()
        {:ok, props}
      error -> error
    end
  end

  @doc """
  Get a specific device property.
  """
  @spec getprop(conn(), String.t(), keyword()) :: {:ok, String.t() | nil} | {:error, term()}
  def getprop(conn, name, opts) when is_binary(name) do
    case shell(conn, "getprop " <> name, opts) do
      {:ok, output} -> {:ok, String.trim(output)}
      error -> error
    end
  end

  # Private helpers

  defp decode_output(binary) do
    binary
    |> :unicode.characters_to_binary(:utf8, :utf8)
    |> case do
      {:error, _, _} -> binary
      {:incomplete, decoded, _} -> decoded
      decoded when is_binary(decoded) -> decoded
    end
  end

  defp stream_loop(stream, callback, timeout) do
    case Stream.read(stream, timeout) do
      {:ok, <<>>} ->
        # Stream closed
        Stream.close(stream)
        :ok
      {:ok, data} ->
        callback.(data)
        stream_loop(stream, callback, timeout)
      {:error, :closed} ->
        Stream.close(stream)
        :ok
      {:error, _} = error ->
        Stream.close(stream)
        error
    end
  end

  defp parse_prop_line(line) do
    case Regex.run(~r/^\[(.+)\]: \[(.*)?\]$/, line) do
      [_, key, value] -> {key, value}
      _ -> nil
    end
  end
end
