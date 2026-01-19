defmodule AdbShellEx.ADB.USB.Discovery do
  @moduledoc """
  USB device discovery for ADB.

  Finds Android devices by matching:
  - CLASS: 0xFF (vendor-specific)
  - SUBCLASS: 0x42
  - PROTOCOL: 0x01

  ## USB Library

  This module uses the `usb` package (https://hex.pm/packages/usb) when available.
  If not available, functions return `{:error, :usb_not_available}`.

  Add to your dependencies:

      {:usb, "~> 0.2", optional: true}
  """

  import Bitwise

  @adb_class 0xFF
  @adb_subclass 0x42
  @adb_protocol 0x01

  @type device :: term()
  @type device_info :: %{
          serial: String.t() | nil,
          manufacturer: String.t() | nil,
          product: String.t() | nil,
          vendor_id: non_neg_integer(),
          product_id: non_neg_integer()
        }

  @doc """
  List all connected ADB-capable devices.

  Returns a list of `{device, device_info}` tuples for all USB devices
  that have an ADB interface (class=0xFF, subclass=0x42, protocol=0x01).
  """
  @spec list_devices() :: [{device(), device_info()}]
  def list_devices do
    if usb_available?() do
      do_list_devices()
    else
      []
    end
  end

  @doc """
  Find a specific device by serial number.

  If `serial` is nil, returns the first available ADB device.
  """
  @spec find_device(String.t() | nil) :: {:ok, device()} | {:error, term()}
  def find_device(serial \\ nil) do
    if usb_available?() do
      do_find_device(serial)
    else
      {:error, :usb_not_available}
    end
  end

  @doc """
  Check if a USB interface matches ADB protocol.

  ADB interfaces are vendor-specific (class 0xFF) with subclass 0x42 and protocol 0x01.
  """
  @spec adb_interface?(interface :: map()) :: boolean()
  def adb_interface?(%{class: class, subclass: subclass, protocol: protocol}) do
    class == @adb_class and subclass == @adb_subclass and protocol == @adb_protocol
  end

  def adb_interface?(_), do: false

  @doc "Returns the ADB class identifier (0xFF)"
  @spec adb_class() :: 0xFF
  def adb_class, do: @adb_class

  @doc "Returns the ADB subclass identifier (0x42)"
  @spec adb_subclass() :: 0x42
  def adb_subclass, do: @adb_subclass

  @doc "Returns the ADB protocol identifier (0x01)"
  @spec adb_protocol() :: 0x01
  def adb_protocol, do: @adb_protocol

  @doc "Check if USB library is available"
  @spec usb_available?() :: boolean()
  def usb_available? do
    Code.ensure_loaded?(:usb)
  end

  # Private implementation

  defp do_list_devices do
    case :usb.get_device_list() do
      {:ok, devices} ->
        devices
        |> Enum.filter(&has_adb_interface?/1)
        |> Enum.map(fn device ->
          {device, extract_device_info(device)}
        end)

      {:error, _} ->
        []
    end
  end

  defp do_find_device(nil) do
    case list_devices() do
      [{device, _info} | _] -> {:ok, device}
      [] -> {:error, :no_device_found}
    end
  end

  defp do_find_device(serial) do
    case Enum.find(list_devices(), fn {_device, info} -> info.serial == serial end) do
      {device, _info} -> {:ok, device}
      nil -> {:error, {:device_not_found, serial}}
    end
  end

  defp has_adb_interface?(device) do
    case :usb.get_device_descriptor(device) do
      {:ok, descriptor} ->
        num_configs = Map.get(descriptor, :bNumConfigurations, 0)

        Enum.any?(0..(num_configs - 1), fn config_idx ->
          case :usb.get_config_descriptor(device, config_idx) do
            {:ok, config} ->
              interfaces = Map.get(config, :interfaces, [])

              Enum.any?(interfaces, fn alt_settings ->
                Enum.any?(alt_settings, fn iface ->
                  adb_interface?(%{
                    class: Map.get(iface, :bInterfaceClass, 0),
                    subclass: Map.get(iface, :bInterfaceSubClass, 0),
                    protocol: Map.get(iface, :bInterfaceProtocol, 0)
                  })
                end)
              end)

            {:error, _} ->
              false
          end
        end)

      {:error, _} ->
        false
    end
  end

  defp extract_device_info(device) do
    case :usb.get_device_descriptor(device) do
      {:ok, descriptor} ->
        handle_result =
          case :usb.open_device(device) do
            {:ok, handle} -> {:ok, handle}
            {:error, _} -> :no_handle
          end

        info = %{
          serial: get_string_descriptor(handle_result, Map.get(descriptor, :iSerialNumber)),
          manufacturer: get_string_descriptor(handle_result, Map.get(descriptor, :iManufacturer)),
          product: get_string_descriptor(handle_result, Map.get(descriptor, :iProduct)),
          vendor_id: Map.get(descriptor, :idVendor, 0),
          product_id: Map.get(descriptor, :idProduct, 0)
        }

        case handle_result do
          {:ok, handle} -> :usb.close_device(handle)
          :no_handle -> :ok
        end

        info

      {:error, _} ->
        %{
          serial: nil,
          manufacturer: nil,
          product: nil,
          vendor_id: 0,
          product_id: 0
        }
    end
  end

  defp get_string_descriptor(_handle_result, nil), do: nil
  defp get_string_descriptor(_handle_result, 0), do: nil
  defp get_string_descriptor(:no_handle, _index), do: nil

  defp get_string_descriptor({:ok, handle}, index) when is_integer(index) do
    case :usb.read_control(handle, 0x80, 0x06, 0x0300 ||| index, 0, 255, 1000) do
      {:ok, <<_len, 0x03, rest::binary>>} ->
        :unicode.characters_to_binary(rest, {:utf16, :little})

      {:error, _} ->
        nil
    end
  end
end
