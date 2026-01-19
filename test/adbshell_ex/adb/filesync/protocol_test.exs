defmodule AdbShellEx.ADB.FileSync.ProtocolTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.FileSync.Protocol

  describe "cmd accessors" do
    test "returns correct command integers" do
      assert Protocol.cmd_stat() == 0x54415453
      assert Protocol.cmd_list() == 0x5453494C
      assert Protocol.cmd_send() == 0x444E4553
      assert Protocol.cmd_recv() == 0x56434552
      assert Protocol.cmd_data() == 0x41544144
      assert Protocol.cmd_done() == 0x454E4F44
      assert Protocol.cmd_okay() == 0x59414B4F
      assert Protocol.cmd_fail() == 0x4C494146
      assert Protocol.cmd_quit() == 0x54495551
      assert Protocol.cmd_dent() == 0x544E4544
    end
  end

  describe "encode/2" do
    test "encodes command with empty data" do
      iodata = Protocol.encode(:stat, <<>>)
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32>> = binary
      assert cmd == Protocol.cmd_stat()
      assert len == 0
    end

    test "encodes command with data" do
      iodata = Protocol.encode(:data, "hello")
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, data::binary>> = binary
      assert cmd == Protocol.cmd_data()
      assert len == 5
      assert data == "hello"
    end

    test "encodes all command types" do
      for cmd <- [:stat, :list, :send, :recv, :data, :done, :okay, :fail, :quit, :dent] do
        iodata = Protocol.encode(cmd, "test")
        binary = IO.iodata_to_binary(iodata)
        assert byte_size(binary) == 8 + 4
      end
    end
  end

  describe "decode/1" do
    test "decodes complete message" do
      encoded = IO.iodata_to_binary(Protocol.encode(:data, "test"))
      assert {:ok, {:data, "test"}, <<>>} = Protocol.decode(encoded)
    end

    test "decodes message with remaining data" do
      encoded = IO.iodata_to_binary(Protocol.encode(:data, "test"))
      buffer = encoded <> "extra"
      assert {:ok, {:data, "test"}, "extra"} = Protocol.decode(buffer)
    end

    test "returns :more when data incomplete" do
      encoded = IO.iodata_to_binary(Protocol.encode(:data, "hello world"))
      partial = binary_part(encoded, 0, 10)
      assert {:more, needed} = Protocol.decode(partial)
      assert needed > 0
    end

    test "returns :more when header incomplete" do
      assert {:more, needed} = Protocol.decode(<<1, 2, 3>>)
      assert needed == 5
    end

    test "handles unknown commands" do
      buffer = <<0x12345678::little-32, 0::little-32>>
      assert {:ok, {{:unknown, 0x12345678}, <<>>}, <<>>} = Protocol.decode(buffer)
    end
  end

  describe "encode_stat/1" do
    test "encodes STAT request" do
      iodata = Protocol.encode_stat("/sdcard/test.txt")
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, path::binary>> = binary
      assert cmd == Protocol.cmd_stat()
      assert len == 16
      assert path == "/sdcard/test.txt"
    end
  end

  describe "encode_list/1" do
    test "encodes LIST request" do
      iodata = Protocol.encode_list("/sdcard")
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, path::binary>> = binary
      assert cmd == Protocol.cmd_list()
      assert len == 7
      assert path == "/sdcard"
    end
  end

  describe "encode_recv/1" do
    test "encodes RECV request" do
      iodata = Protocol.encode_recv("/data/local/tmp/file")
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, path::binary>> = binary
      assert cmd == Protocol.cmd_recv()
      assert len == 20
      assert path == "/data/local/tmp/file"
    end
  end

  describe "encode_send/2" do
    test "encodes SEND request with path and mode" do
      iodata = Protocol.encode_send("/sdcard/file.txt", 0o644)
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, data::binary>> = binary
      assert cmd == Protocol.cmd_send()
      assert data == "/sdcard/file.txt,420"
      assert len == byte_size(data)
    end
  end

  describe "encode_data/1" do
    test "encodes DATA chunk" do
      chunk = :binary.copy(<<0xFF>>, 100)
      iodata = Protocol.encode_data(chunk)
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32, data::binary>> = binary
      assert cmd == Protocol.cmd_data()
      assert len == 100
      assert data == chunk
    end
  end

  describe "encode_done/1" do
    test "encodes DONE with mtime" do
      mtime = 1700000000
      iodata = Protocol.encode_done(mtime)
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, timestamp::little-32>> = binary
      assert cmd == Protocol.cmd_done()
      assert timestamp == mtime
    end
  end

  describe "encode_quit/0" do
    test "encodes QUIT message" do
      iodata = Protocol.encode_quit()
      binary = IO.iodata_to_binary(iodata)
      <<cmd::little-32, len::little-32>> = binary
      assert cmd == Protocol.cmd_quit()
      assert len == 0
    end
  end

  describe "parse_stat/1" do
    test "parses valid stat response" do
      data = <<0o100644::little-32, 1024::little-32, 1700000000::little-32>>
      assert {:ok, stat} = Protocol.parse_stat(data)
      assert stat.mode == 0o100644
      assert stat.size == 1024
      assert stat.mtime == 1700000000
    end

    test "returns error for invalid data" do
      assert {:error, :invalid_stat} = Protocol.parse_stat(<<1, 2, 3>>)
      assert {:error, :invalid_stat} = Protocol.parse_stat(<<>>)
    end
  end

  describe "parse_dent/1" do
    test "parses valid directory entry" do
      name = "testfile.txt"
      data = <<0o100644::little-32, 512::little-32, 1700000000::little-32, name::binary>>
      assert {:ok, entry} = Protocol.parse_dent(data)
      assert entry.mode == 0o100644
      assert entry.size == 512
      assert entry.mtime == 1700000000
      assert entry.name == "testfile.txt"
    end

    test "trims null bytes from name" do
      name = "file.txt" <> <<0, 0, 0>>
      data = <<0o100644::little-32, 100::little-32, 1700000000::little-32, name::binary>>
      assert {:ok, entry} = Protocol.parse_dent(data)
      assert entry.name == "file.txt"
    end

    test "returns error for invalid data" do
      assert {:error, :invalid_dent} = Protocol.parse_dent(<<1, 2>>)
      assert {:error, :invalid_dent} = Protocol.parse_dent(<<>>)
    end
  end

  describe "roundtrip encoding/decoding" do
    test "encode then decode returns original" do
      for {cmd, data} <- [
        {:stat, "/path"},
        {:list, "/dir"},
        {:data, "content"},
        {:okay, ""},
        {:fail, "error message"}
      ] do
        encoded = IO.iodata_to_binary(Protocol.encode(cmd, data))
        assert {:ok, {^cmd, ^data}, <<>>} = Protocol.decode(encoded)
      end
    end
  end
end
