defmodule AdbShellEx.ADB.Protocol.PacketPropTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet

  @commands [:cnxn, :auth, :open, :okay, :wrte, :clse]

  property "encode/decode round-trip preserves packet data" do
    check all cmd <- member_of(@commands),
              arg0 <- integer(0..0xFFFFFFFF),
              arg1 <- integer(0..0xFFFFFFFF),
              data <- binary(min_length: 0, max_length: 1024) do
      cmd_int = case cmd do
        :cnxn -> Protocol.cmd_cnxn()
        :auth -> Protocol.cmd_auth()
        :open -> Protocol.cmd_open()
        :okay -> Protocol.cmd_okay()
        :wrte -> Protocol.cmd_wrte()
        :clse -> Protocol.cmd_clse()
      end

      packet = %Packet{cmd: cmd_int, arg0: arg0, arg1: arg1, data: data}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == packet.cmd
      assert decoded.arg0 == packet.arg0
      assert decoded.arg1 == packet.arg1
      assert decoded.data == packet.data
    end
  end

  property "decode handles partial data correctly" do
    check all cmd <- member_of(@commands),
              arg0 <- integer(0..0xFFFFFFFF),
              arg1 <- integer(0..0xFFFFFFFF),
              data <- binary(min_length: 1, max_length: 1024),
              split_point <- integer(1..(byte_size(data) + 23)) do
      cmd_int = case cmd do
        :cnxn -> Protocol.cmd_cnxn()
        :auth -> Protocol.cmd_auth()
        :open -> Protocol.cmd_open()
        :okay -> Protocol.cmd_okay()
        :wrte -> Protocol.cmd_wrte()
        :clse -> Protocol.cmd_clse()
      end

      packet = %Packet{cmd: cmd_int, arg0: arg0, arg1: arg1, data: data}
      full = IO.iodata_to_binary(Packet.encode(packet))
      
      # Split at random point
      actual_split = min(split_point, byte_size(full) - 1)
      <<partial::binary-size(actual_split), rest::binary>> = full
      
      # Partial should return :more
      case Packet.decode(partial) do
        {:more, needed} ->
          assert needed > 0
          # Full should decode successfully
          assert {:ok, _, <<>>} = Packet.decode(partial <> rest)
        {:ok, _, _} ->
          # Valid if we happened to split at packet boundary
          :ok
      end
    end
  end

  property "checksum is deterministic" do
    check all data <- binary(max_length: 4096) do
      assert Packet.checksum(data) == Packet.checksum(data)
    end
  end

  property "checksum fits in 32 bits" do
    check all data <- binary(max_length: 4096) do
      crc = Packet.checksum(data)
      assert crc >= 0
      assert crc <= 0xFFFFFFFF
    end
  end
end
