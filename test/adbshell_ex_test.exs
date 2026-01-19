defmodule AdbShellExTest do
  use ExUnit.Case, async: true
  doctest AdbShellEx

  describe "connect/1" do
    test "returns error for unreachable host" do
      assert {:error, _} = AdbShellEx.connect(host: "127.0.0.1", port: 59999, timeout: 100)
    end

    test "accepts transport option :tcp" do
      assert {:error, _} = AdbShellEx.connect(transport: :tcp, host: "127.0.0.1", port: 59999, timeout: 100)
    end

    test "accepts transport option :usb" do
      result = AdbShellEx.connect(transport: :usb, timeout: 100)
      assert {:error, reason} = result
      assert reason in [:usb_not_available, :no_device_found]
    end
  end
end
