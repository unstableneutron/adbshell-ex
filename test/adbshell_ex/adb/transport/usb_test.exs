defmodule AdbShellEx.ADB.Transport.USBTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Transport.USB
  alias AdbShellEx.ADB.USB.Discovery

  describe "USB transport struct" do
    test "has expected fields" do
      transport = %USB{}
      assert Map.has_key?(transport, :device)
      assert Map.has_key?(transport, :handle)
      assert Map.has_key?(transport, :interface)
      assert Map.has_key?(transport, :ep_in)
      assert Map.has_key?(transport, :ep_out)
    end
  end

  describe "connect/1" do
    test "returns error when USB library is not available or no device found" do
      result = USB.connect([])
      assert {:error, reason} = result
      assert reason in [:usb_not_available, :no_device_found]
    end

    test "accepts serial option" do
      result = USB.connect(serial: "ABCD1234")
      assert {:error, reason} = result
      assert reason in [:usb_not_available, {:device_not_found, "ABCD1234"}]
    end

    test "accepts timeout option" do
      result = USB.connect(timeout: 10_000)
      assert {:error, reason} = result
      assert reason in [:usb_not_available, :no_device_found]
    end
  end

  describe "close/1" do
    @tag :usb
    test "returns :ok for valid struct" do
      transport = %USB{
        device: nil,
        handle: nil,
        interface: 0,
        ep_in: 0x81,
        ep_out: 0x02
      }

      assert :ok = USB.close(transport)
    end
  end

  describe "send/2" do
    @tag :usb
    test "converts iodata to binary" do
      transport = %USB{
        device: nil,
        handle: nil,
        interface: 0,
        ep_in: 0x81,
        ep_out: 0x02
      }

      result = USB.send(transport, ["hello", " ", "world"])
      assert {:error, {:bulk_write_failed, _}} = result
    end
  end

  describe "recv/3" do
    @tag :usb
    test "handles infinity timeout" do
      transport = %USB{
        device: nil,
        handle: nil,
        interface: 0,
        ep_in: 0x81,
        ep_out: 0x02
      }

      result = USB.recv(transport, 1024, :infinity)
      assert {:error, {:bulk_read_failed, _}} = result
    end

    @tag :usb
    test "handles integer timeout" do
      transport = %USB{
        device: nil,
        handle: nil,
        interface: 0,
        ep_in: 0x81,
        ep_out: 0x02
      }

      result = USB.recv(transport, 1024, 5000)
      assert {:error, {:bulk_read_failed, _}} = result
    end
  end
end

defmodule AdbShellEx.ADB.USB.DiscoveryTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.USB.Discovery

  describe "adb_interface?/1" do
    test "returns true for valid ADB interface" do
      interface = %{class: 0xFF, subclass: 0x42, protocol: 0x01}
      assert Discovery.adb_interface?(interface)
    end

    test "returns false for wrong class" do
      interface = %{class: 0x00, subclass: 0x42, protocol: 0x01}
      refute Discovery.adb_interface?(interface)
    end

    test "returns false for wrong subclass" do
      interface = %{class: 0xFF, subclass: 0x00, protocol: 0x01}
      refute Discovery.adb_interface?(interface)
    end

    test "returns false for wrong protocol" do
      interface = %{class: 0xFF, subclass: 0x42, protocol: 0x00}
      refute Discovery.adb_interface?(interface)
    end

    test "returns false for non-map input" do
      refute Discovery.adb_interface?(nil)
      refute Discovery.adb_interface?("invalid")
      refute Discovery.adb_interface?([])
    end

    test "returns false for map with missing keys" do
      refute Discovery.adb_interface?(%{class: 0xFF})
      refute Discovery.adb_interface?(%{class: 0xFF, subclass: 0x42})
    end
  end

  describe "adb constants" do
    test "adb_class returns 0xFF" do
      assert Discovery.adb_class() == 0xFF
    end

    test "adb_subclass returns 0x42" do
      assert Discovery.adb_subclass() == 0x42
    end

    test "adb_protocol returns 0x01" do
      assert Discovery.adb_protocol() == 0x01
    end
  end

  describe "usb_available?/0" do
    test "returns boolean" do
      result = Discovery.usb_available?()
      assert is_boolean(result)
    end
  end

  describe "list_devices/0" do
    test "returns list (empty or with devices)" do
      result = Discovery.list_devices()
      assert is_list(result)
    end
  end

  describe "find_device/1" do
    test "returns error or ok depending on device availability" do
      result = Discovery.find_device()

      case result do
        {:ok, _device} -> assert true
        {:error, :usb_not_available} -> assert true
        {:error, :no_device_found} -> assert true
      end
    end

    test "returns error for non-existent serial" do
      result = Discovery.find_device("NONEXISTENT_SERIAL_12345")

      case result do
        {:error, :usb_not_available} -> assert true
        {:error, {:device_not_found, "NONEXISTENT_SERIAL_12345"}} -> assert true
      end
    end
  end
end
