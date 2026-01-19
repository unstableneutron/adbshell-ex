defmodule AdbShellEx.ADB.Protocol.PacketTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Protocol
  alias AdbShellEx.ADB.Protocol.Packet

  describe "checksum/1" do
    test "calculates sum of bytes" do
      assert Packet.checksum(<<>>) == 0
      assert Packet.checksum(<<1, 2, 3>>) == 6
      assert Packet.checksum(<<255, 255>>) == 510
    end

    test "masks to 32 bits" do
      large_data = :binary.copy(<<255>>, 0x1000000)
      result = Packet.checksum(large_data)
      assert result <= 0xFFFFFFFF
    end
  end

  describe "encode/1 and decode/1 round-trip" do
    test "round-trip with empty data" do
      packet = %Packet{cmd: Protocol.cmd_cnxn(), arg0: 1, arg1: 2, data: <<>>}
      encoded = IO.iodata_to_binary(Packet.encode(packet))

      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == packet.cmd
      assert decoded.arg0 == packet.arg0
      assert decoded.arg1 == packet.arg1
      assert decoded.data == packet.data
    end

    test "round-trip with data payload" do
      data = "host::features=cmd,shell_v2"

      packet = %Packet{
        cmd: Protocol.cmd_cnxn(),
        arg0: Protocol.version(),
        arg1: Protocol.max_adb_data(),
        data: data
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))

      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == packet.cmd
      assert decoded.arg0 == packet.arg0
      assert decoded.arg1 == packet.arg1
      assert decoded.data == data
    end

    test "round-trip preserves remaining buffer" do
      packet = %Packet{cmd: Protocol.cmd_okay(), arg0: 1, arg1: 2, data: <<>>}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      buffer = encoded <> "extra_data"

      assert {:ok, _decoded, rest} = Packet.decode(buffer)
      assert rest == "extra_data"
    end
  end

  describe "decode/1 partial packet handling" do
    test "returns :more when header incomplete" do
      partial = <<1, 2, 3>>
      assert {:more, needed} = Packet.decode(partial)
      assert needed == Packet.header_size() - 3
    end

    test "returns :more when data incomplete" do
      cmd = Protocol.cmd_wrte()
      magic = Bitwise.bxor(cmd, 0xFFFFFFFF)
      data_len = 100
      data_crc = 0

      header =
        <<cmd::little-32, 1::little-32, 2::little-32, data_len::little-32, data_crc::little-32,
          magic::little-32>>

      partial_data = :binary.copy(<<0>>, 50)
      buffer = header <> partial_data

      assert {:more, needed} = Packet.decode(buffer)
      assert needed == 50
    end

    test "returns :more for empty buffer" do
      assert {:more, 24} = Packet.decode(<<>>)
    end
  end

  describe "decode/1 error handling" do
    test "returns error on invalid magic" do
      cmd = Protocol.cmd_cnxn()
      bad_magic = 0x12345678

      header =
        <<cmd::little-32, 0::little-32, 0::little-32, 0::little-32, 0::little-32,
          bad_magic::little-32>>

      assert {:error, :invalid_magic} = Packet.decode(header)
    end

    test "returns error on checksum mismatch" do
      cmd = Protocol.cmd_wrte()
      magic = Bitwise.bxor(cmd, 0xFFFFFFFF)
      data = "hello"
      wrong_crc = 0xDEADBEEF

      header =
        <<cmd::little-32, 1::little-32, 2::little-32, byte_size(data)::little-32,
          wrong_crc::little-32, magic::little-32>>

      assert {:error, :checksum_mismatch} = Packet.decode(header <> data)
    end
  end

  describe "various command types" do
    test "CNXN packet" do
      packet = %Packet{
        cmd: Protocol.cmd_cnxn(),
        arg0: Protocol.version(),
        arg1: Protocol.max_adb_data(),
        data: "host::"
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_cnxn()
    end

    test "AUTH packet" do
      packet = %Packet{
        cmd: Protocol.cmd_auth(),
        arg0: Protocol.auth_token(),
        arg1: 0,
        data: :crypto.strong_rand_bytes(20)
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_auth()
    end

    test "OPEN packet" do
      packet = %Packet{
        cmd: Protocol.cmd_open(),
        arg0: 1,
        arg1: 0,
        data: "shell:ls\0"
      }

      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_open()
    end

    test "OKAY packet" do
      packet = %Packet{cmd: Protocol.cmd_okay(), arg0: 1, arg1: 2, data: <<>>}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_okay()
    end

    test "WRTE packet" do
      packet = %Packet{cmd: Protocol.cmd_wrte(), arg0: 1, arg1: 2, data: "output data"}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_wrte()
    end

    test "CLSE packet" do
      packet = %Packet{cmd: Protocol.cmd_clse(), arg0: 1, arg1: 2, data: <<>>}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_clse()
    end

    test "SYNC packet" do
      packet = %Packet{cmd: Protocol.cmd_sync(), arg0: 0, arg1: 0, data: <<>>}
      encoded = IO.iodata_to_binary(Packet.encode(packet))
      assert {:ok, decoded, <<>>} = Packet.decode(encoded)
      assert decoded.cmd == Protocol.cmd_sync()
    end
  end

  describe "header_size/0" do
    test "returns 24 bytes" do
      assert Packet.header_size() == 24
    end
  end
end
