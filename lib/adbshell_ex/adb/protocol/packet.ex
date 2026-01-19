defmodule AdbShellEx.ADB.Protocol.Packet do
  @moduledoc "ADB packet encoding and decoding"

  import Bitwise

  @header_size 24

  defstruct [:cmd, :arg0, :arg1, data: <<>>]

  @type t :: %__MODULE__{
          cmd: non_neg_integer(),
          arg0: non_neg_integer(),
          arg1: non_neg_integer(),
          data: binary()
        }

  @doc "Encode packet to binary (header + data)"
  @spec encode(t()) :: iodata()
  def encode(%__MODULE__{cmd: cmd, arg0: arg0, arg1: arg1, data: data}) do
    data_len = byte_size(data)
    data_crc = checksum(data)
    magic = bxor(cmd, 0xFFFFFFFF)

    [
      <<cmd::little-32, arg0::little-32, arg1::little-32, data_len::little-32, data_crc::little-32,
        magic::little-32>>,
      data
    ]
  end

  @doc "Decode packet from binary buffer"
  @spec decode(binary()) :: {:ok, t(), binary()} | {:more, non_neg_integer()} | {:error, term()}
  def decode(buffer) when byte_size(buffer) < @header_size do
    {:more, @header_size - byte_size(buffer)}
  end

  def decode(
        <<cmd::little-32, arg0::little-32, arg1::little-32, data_len::little-32,
          data_crc::little-32, magic::little-32, rest::binary>>
      ) do
    expected_magic = bxor(cmd, 0xFFFFFFFF)

    cond do
      magic != expected_magic ->
        {:error, :invalid_magic}

      byte_size(rest) < data_len ->
        {:more, data_len - byte_size(rest)}

      true ->
        <<data::binary-size(data_len), remaining::binary>> = rest
        actual_crc = checksum(data)

        if actual_crc != data_crc do
          {:error, :checksum_mismatch}
        else
          packet = %__MODULE__{cmd: cmd, arg0: arg0, arg1: arg1, data: data}
          {:ok, packet, remaining}
        end
    end
  end

  @doc "Calculate ADB checksum (sum of bytes & 0xFFFFFFFF)"
  @spec checksum(binary()) :: non_neg_integer()
  def checksum(data) do
    data
    |> :binary.bin_to_list()
    |> Enum.sum()
    |> band(0xFFFFFFFF)
  end

  def header_size, do: @header_size
end
