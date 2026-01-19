defmodule AdbShellEx.ADB.FileSync.ProtocolPropTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AdbShellEx.ADB.FileSync.Protocol

  # Commands that use standard length-prefixed format
  @length_prefixed_commands [:list, :send, :recv, :quit]

  property "encode/decode round-trip preserves message data for length-prefixed commands" do
    check all cmd <- member_of(@length_prefixed_commands),
              data <- binary(min_length: 0, max_length: 1024) do
      encoded = IO.iodata_to_binary(Protocol.encode(cmd, data))
      
      assert {:ok, {decoded_cmd, decoded_data}, <<>>} = Protocol.decode(encoded)
      assert decoded_cmd == cmd
      assert decoded_data == data
    end
  end

  property "DATA encode/decode round-trip" do
    check all data <- binary(min_length: 1, max_length: 1024) do
      encoded = IO.iodata_to_binary(Protocol.encode(:data, data))
      
      assert {:ok, {:data, decoded_data}, <<>>} = Protocol.decode(encoded)
      assert decoded_data == data
    end
  end

  property "FAIL encode/decode round-trip" do
    check all data <- binary(min_length: 1, max_length: 256) do
      encoded = IO.iodata_to_binary(Protocol.encode(:fail, data))
      
      assert {:ok, {:fail, decoded_data}, <<>>} = Protocol.decode(encoded)
      assert decoded_data == data
    end
  end

  property "decode handles chunked data for DATA messages" do
    check all data <- binary(min_length: 1, max_length: 256),
              split_point <- integer(1..8) do
      encoded = IO.iodata_to_binary(Protocol.encode(:data, data))
      actual_split = min(split_point, byte_size(encoded) - 1)
      <<partial::binary-size(actual_split), rest::binary>> = encoded
      
      case Protocol.decode(partial) do
        {:more, needed} ->
          assert needed > 0
          assert {:ok, {:data, _}, <<>>} = Protocol.decode(partial <> rest)
        {:ok, _, _} ->
          :ok  # Valid complete message at split point
      end
    end
  end
end
