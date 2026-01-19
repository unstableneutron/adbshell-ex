defmodule AdbShellEx.ADB.FileSync.Protocol do
  @moduledoc """
  FileSync wire protocol for ADB file operations.
  
  Message format: id (4 bytes) + length (4 bytes) + data
  
  Commands:
  - STAT: Get file info
  - LIST: List directory
  - SEND: Push file to device
  - RECV: Pull file from device
  - DATA: File data chunk
  - DONE: Transfer complete
  - OKAY: Success acknowledgment
  - FAIL: Error response
  - QUIT: Exit sync mode
  """

  # Command IDs (4-char strings as integers)
  @stat 0x54415453  # "STAT"
  @list 0x5453494C  # "LIST"
  @send 0x444E4553  # "SEND"
  @recv 0x56434552  # "RECV"
  @data 0x41544144  # "DATA"
  @done 0x454E4F44  # "DONE"
  @okay 0x59414B4F  # "OKAY"
  @fail 0x4C494146  # "FAIL"
  @quit 0x54495551  # "QUIT"
  @dent 0x544E4544  # "DENT"

  @type cmd :: :stat | :list | :send | :recv | :data | :done | :okay | :fail | :quit | :dent
  @type message :: {cmd(), binary()}

  # Public accessors
  def cmd_stat, do: @stat
  def cmd_list, do: @list
  def cmd_send, do: @send
  def cmd_recv, do: @recv
  def cmd_data, do: @data
  def cmd_done, do: @done
  def cmd_okay, do: @okay
  def cmd_fail, do: @fail
  def cmd_quit, do: @quit
  def cmd_dent, do: @dent

  @doc "Encode a filesync message"
  @spec encode(cmd(), binary()) :: iodata()
  def encode(cmd, data \\ <<>>) do
    cmd_int = cmd_to_int(cmd)
    [<<cmd_int::little-32, byte_size(data)::little-32>>, data]
  end

  @doc """
  Decode a filesync message from buffer.
  
  Note: Different commands have different formats:
  - STAT response: Fixed 16 bytes (cmd + mode + size + mtime), NO length prefix
  - DENT response: 20-byte header (cmd + mode + size + mtime + namelen) + filename
  - DATA/FAIL: 8-byte header (cmd + len) + data
  - DONE/OKAY: 8 bytes fixed (cmd + arg)
  """
  @spec decode(binary()) :: {:ok, message(), binary()} | {:more, non_neg_integer()} | {:error, term()}
  
  # STAT response - fixed 16 bytes, no length prefix
  def decode(<<@stat::little-32, mode::little-32, size::little-32, mtime::little-32, rest::binary>>) do
    {:ok, {:stat, <<mode::little-32, size::little-32, mtime::little-32>>}, rest}
  end
  
  # DENT response - 20-byte header + variable filename
  def decode(<<@dent::little-32, mode::little-32, size::little-32, mtime::little-32, namelen::little-32, rest::binary>>)
      when byte_size(rest) >= namelen do
    <<name::binary-size(namelen), remaining::binary>> = rest
    {:ok, {:dent, <<mode::little-32, size::little-32, mtime::little-32, name::binary>>}, remaining}
  end
  def decode(<<@dent::little-32, _mode::little-32, _size::little-32, _mtime::little-32, namelen::little-32, rest::binary>>) do
    {:more, namelen - byte_size(rest)}
  end
  
  # DONE response - fixed 8 bytes
  def decode(<<@done::little-32, _arg::little-32, rest::binary>>) do
    {:ok, {:done, <<>>}, rest}
  end
  
  # OKAY response - fixed 8 bytes  
  def decode(<<@okay::little-32, _arg::little-32, rest::binary>>) do
    {:ok, {:okay, <<>>}, rest}
  end
  
  # FAIL response - 8-byte header + error message
  def decode(<<@fail::little-32, len::little-32, rest::binary>>) when byte_size(rest) >= len do
    <<data::binary-size(len), remaining::binary>> = rest
    {:ok, {:fail, data}, remaining}
  end
  def decode(<<@fail::little-32, len::little-32, rest::binary>>) do
    {:more, len - byte_size(rest)}
  end
  
  # DATA response - 8-byte header + data chunk
  def decode(<<@data::little-32, len::little-32, rest::binary>>) when byte_size(rest) >= len do
    <<data::binary-size(len), remaining::binary>> = rest
    {:ok, {:data, data}, remaining}
  end
  def decode(<<@data::little-32, len::little-32, rest::binary>>) do
    {:more, len - byte_size(rest)}
  end
  
  # Generic length-prefixed decode for other commands
  def decode(<<cmd::little-32, len::little-32, rest::binary>> = _buffer) when byte_size(rest) >= len do
    <<data::binary-size(len), remaining::binary>> = rest
    {:ok, {int_to_cmd(cmd), data}, remaining}
  end
  def decode(<<_cmd::little-32, len::little-32, rest::binary>>) do
    {:more, len - byte_size(rest)}
  end
  
  # Need more data for header
  def decode(buffer) when byte_size(buffer) < 8 do
    {:more, 8 - byte_size(buffer)}
  end

  @doc "Encode STAT request"
  @spec encode_stat(String.t()) :: iodata()
  def encode_stat(path), do: encode(:stat, path)

  @doc "Encode LIST request"
  @spec encode_list(String.t()) :: iodata()
  def encode_list(path), do: encode(:list, path)

  @doc "Encode RECV (pull) request"
  @spec encode_recv(String.t()) :: iodata()
  def encode_recv(path), do: encode(:recv, path)

  @doc "Encode SEND (push) request with path and mode"
  @spec encode_send(String.t(), non_neg_integer()) :: iodata()
  def encode_send(path, mode) do
    encode(:send, "#{path},#{mode}")
  end

  @doc "Encode DATA chunk"
  @spec encode_data(binary()) :: iodata()
  def encode_data(data), do: encode(:data, data)

  @doc "Encode DONE with mtime"
  @spec encode_done(non_neg_integer()) :: iodata()
  def encode_done(mtime) do
    [<<@done::little-32, mtime::little-32>>]
  end

  @doc "Encode QUIT"
  @spec encode_quit() :: iodata()
  def encode_quit, do: encode(:quit, <<>>)

  @doc "Parse STAT response"
  @spec parse_stat(binary()) :: {:ok, map()} | {:error, term()}
  def parse_stat(<<mode::little-32, size::little-32, mtime::little-32>>) do
    {:ok, %{mode: mode, size: size, mtime: mtime}}
  end
  def parse_stat(_), do: {:error, :invalid_stat}

  @doc "Parse DENT (directory entry) response"
  @spec parse_dent(binary()) :: {:ok, map()} | {:error, term()}
  def parse_dent(<<mode::little-32, size::little-32, mtime::little-32, name::binary>>) do
    {:ok, %{mode: mode, size: size, mtime: mtime, name: String.trim_trailing(name, <<0>>)}}
  end
  def parse_dent(_), do: {:error, :invalid_dent}

  # Private helpers

  defp cmd_to_int(:stat), do: @stat
  defp cmd_to_int(:list), do: @list
  defp cmd_to_int(:send), do: @send
  defp cmd_to_int(:recv), do: @recv
  defp cmd_to_int(:data), do: @data
  defp cmd_to_int(:done), do: @done
  defp cmd_to_int(:okay), do: @okay
  defp cmd_to_int(:fail), do: @fail
  defp cmd_to_int(:quit), do: @quit
  defp cmd_to_int(:dent), do: @dent

  defp int_to_cmd(@stat), do: :stat
  defp int_to_cmd(@list), do: :list
  defp int_to_cmd(@send), do: :send
  defp int_to_cmd(@recv), do: :recv
  defp int_to_cmd(@data), do: :data
  defp int_to_cmd(@done), do: :done
  defp int_to_cmd(@okay), do: :okay
  defp int_to_cmd(@fail), do: :fail
  defp int_to_cmd(@quit), do: :quit
  defp int_to_cmd(@dent), do: :dent
  defp int_to_cmd(unknown), do: {:unknown, unknown}
end
