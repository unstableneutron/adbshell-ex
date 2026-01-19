defmodule AdbShellEx.ADB.Protocol do
  @moduledoc "ADB protocol constants and utilities"

  import Bitwise

  # Version
  @version 0x01000000
  @max_adb_data 1024 * 1024
  @max_push_data 2048

  # Commands as uint32 little-endian
  @cmd_cnxn 0x4E584E43
  @cmd_auth 0x48545541
  @cmd_open 0x4E45504F
  @cmd_okay 0x59414B4F
  @cmd_wrte 0x45545257
  @cmd_clse 0x45534C43
  @cmd_sync 0x434E5953

  # Auth types
  @auth_token 1
  @auth_signature 2
  @auth_rsapublickey 3

  # Public accessors
  def version, do: @version
  def max_adb_data, do: @max_adb_data
  def max_push_data, do: @max_push_data

  def cmd_cnxn, do: @cmd_cnxn
  def cmd_auth, do: @cmd_auth
  def cmd_open, do: @cmd_open
  def cmd_okay, do: @cmd_okay
  def cmd_wrte, do: @cmd_wrte
  def cmd_clse, do: @cmd_clse
  def cmd_sync, do: @cmd_sync

  def auth_token, do: @auth_token
  def auth_signature, do: @auth_signature
  def auth_rsapublickey, do: @auth_rsapublickey

  @doc "Convert 4-char string to cmd uint32"
  @spec cmd_to_int(<<_::32>>) :: non_neg_integer()
  def cmd_to_int(<<a, b, c, d>>) do
    a ||| (b <<< 8) ||| (c <<< 16) ||| (d <<< 24)
  end

  @doc "Convert cmd uint32 to 4-char string"
  @spec int_to_cmd(non_neg_integer()) :: <<_::32>>
  def int_to_cmd(int) do
    <<int::little-32>>
  end
end
