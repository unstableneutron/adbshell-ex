defmodule AdbShellEx.ADB.Transport.USB do
  @moduledoc """
  USB transport for ADB connections.

  Uses bulk transfers over USB to communicate with Android devices.
  Requires the `usb` package (https://hex.pm/packages/usb).

  ## Usage

      {:ok, transport} = USB.connect(serial: "XXXXXXXX")
      :ok = USB.send(transport, data)
      {:ok, response} = USB.recv(transport, bytes, timeout)
      :ok = USB.close(transport)

  ## Requirements

  Add to your dependencies:

      {:usb, "~> 0.2", optional: true}
  """
  @behaviour AdbShellEx.ADB.Transport

  import Bitwise

  alias AdbShellEx.ADB.USB.Discovery

  defstruct [:device, :handle, :interface, :ep_in, :ep_out]

  @type t :: %__MODULE__{
          device: term(),
          handle: term(),
          interface: non_neg_integer(),
          ep_in: non_neg_integer(),
          ep_out: non_neg_integer()
        }

  @default_timeout 5000

  @impl true
  @spec connect(keyword()) :: {:ok, t()} | {:error, term()}
  def connect(opts) do
    serial = Keyword.get(opts, :serial)
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    with {:ok, _} <- check_usb_available(),
         {:ok, device} <- Discovery.find_device(serial),
         {:ok, handle, interface, ep_in, ep_out} <- claim_interface(device, timeout) do
      state = %__MODULE__{
        device: device,
        handle: handle,
        interface: interface,
        ep_in: ep_in,
        ep_out: ep_out
      }

      {:ok, state}
    end
  end

  @impl true
  @spec close(t()) :: :ok
  def close(%__MODULE__{handle: handle, interface: interface}) do
    release_interface(handle, interface)
    close_handle(handle)
    :ok
  end

  @impl true
  @spec send(t(), iodata()) :: :ok | {:error, term()}
  def send(%__MODULE__{handle: handle, ep_out: ep_out}, data) do
    binary = IO.iodata_to_binary(data)
    bulk_write(handle, ep_out, binary, @default_timeout)
  end

  @impl true
  @spec recv(t(), non_neg_integer(), timeout()) :: {:ok, binary()} | {:error, term()}
  def recv(%__MODULE__{handle: handle, ep_in: ep_in}, bytes, timeout) do
    actual_timeout =
      case timeout do
        :infinity -> 0
        ms when is_integer(ms) -> ms
      end

    bulk_read(handle, ep_in, bytes, actual_timeout)
  end

  # Private implementation

  defp check_usb_available do
    if Discovery.usb_available?() do
      {:ok, :available}
    else
      {:error, :usb_not_available}
    end
  end

  defp claim_interface(device, _timeout) do
    with {:ok, handle} <- open_device(device),
         {:ok, interface, ep_in, ep_out} <- find_adb_interface(device),
         :ok <- detach_kernel_driver(handle, interface),
         :ok <- do_claim_interface(handle, interface) do
      {:ok, handle, interface, ep_in, ep_out}
    else
      {:error, reason} = error ->
        if is_reference(error) do
          close_handle(error)
        end

        {:error, reason}
    end
  end

  defp open_device(device) do
    case :usb.open_device(device) do
      {:ok, handle} -> {:ok, handle}
      {:error, reason} -> {:error, {:usb_open_failed, reason}}
    end
  end

  defp find_adb_interface(device) do
    case :usb.get_device_descriptor(device) do
      {:ok, descriptor} ->
        num_configs = Map.get(descriptor, :bNumConfigurations, 0)
        find_adb_in_configs(device, 0, num_configs)

      {:error, reason} ->
        {:error, {:get_descriptor_failed, reason}}
    end
  end

  defp find_adb_in_configs(_device, idx, num_configs) when idx >= num_configs do
    {:error, :no_adb_interface}
  end

  defp find_adb_in_configs(device, idx, num_configs) do
    case :usb.get_config_descriptor(device, idx) do
      {:ok, config} ->
        interfaces = Map.get(config, :interfaces, [])

        case find_adb_in_interfaces(interfaces) do
          {:ok, _, _, _} = result -> result
          :not_found -> find_adb_in_configs(device, idx + 1, num_configs)
        end

      {:error, _} ->
        find_adb_in_configs(device, idx + 1, num_configs)
    end
  end

  defp find_adb_in_interfaces([]), do: :not_found

  defp find_adb_in_interfaces([alt_settings | rest]) do
    case find_adb_in_alt_settings(alt_settings) do
      {:ok, _, _, _} = result -> result
      :not_found -> find_adb_in_interfaces(rest)
    end
  end

  defp find_adb_in_alt_settings([]), do: :not_found

  defp find_adb_in_alt_settings([iface | rest]) do
    class = Map.get(iface, :bInterfaceClass, 0)
    subclass = Map.get(iface, :bInterfaceSubClass, 0)
    protocol = Map.get(iface, :bInterfaceProtocol, 0)

    if Discovery.adb_interface?(%{class: class, subclass: subclass, protocol: protocol}) do
      interface_num = Map.get(iface, :bInterfaceNumber, 0)
      endpoints = Map.get(iface, :endpoints, [])

      case find_bulk_endpoints(endpoints) do
        {:ok, ep_in, ep_out} -> {:ok, interface_num, ep_in, ep_out}
        :not_found -> find_adb_in_alt_settings(rest)
      end
    else
      find_adb_in_alt_settings(rest)
    end
  end

  defp find_bulk_endpoints(endpoints) do
    ep_in = Enum.find(endpoints, &bulk_in_endpoint?/1)
    ep_out = Enum.find(endpoints, &bulk_out_endpoint?/1)

    case {ep_in, ep_out} do
      {%{bEndpointAddress: in_addr}, %{bEndpointAddress: out_addr}} ->
        {:ok, in_addr, out_addr}

      _ ->
        :not_found
    end
  end

  defp bulk_in_endpoint?(%{bmAttributes: attrs, bEndpointAddress: addr}) do
    # Bulk transfer type (0x02) and IN direction (bit 7 set)
    (attrs &&& 0x03) == 0x02 and (addr &&& 0x80) == 0x80
  end

  defp bulk_in_endpoint?(_), do: false

  defp bulk_out_endpoint?(%{bmAttributes: attrs, bEndpointAddress: addr}) do
    # Bulk transfer type (0x02) and OUT direction (bit 7 clear)
    (attrs &&& 0x03) == 0x02 and (addr &&& 0x80) == 0x00
  end

  defp bulk_out_endpoint?(_), do: false

  defp detach_kernel_driver(handle, interface) do
    case :usb.detach_kernel_driver(handle, interface) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, :not_supported} -> :ok
      {:error, reason} -> {:error, {:detach_driver_failed, reason}}
    end
  end

  defp do_claim_interface(handle, interface) do
    case :usb.claim_interface(handle, interface) do
      :ok -> :ok
      {:error, reason} -> {:error, {:claim_interface_failed, reason}}
    end
  end

  defp release_interface(handle, interface) do
    :usb.release_interface(handle, interface)
    :ok
  end

  defp close_handle(handle) do
    :usb.close_device(handle)
    :ok
  end

  defp bulk_write(handle, endpoint, data, timeout) do
    case :usb.write_bulk(handle, endpoint, data, timeout) do
      {:ok, _bytes_written} -> :ok
      {:error, reason} -> {:error, {:bulk_write_failed, reason}}
    end
  end

  defp bulk_read(handle, endpoint, bytes, timeout) do
    case :usb.read_bulk(handle, endpoint, bytes, timeout) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, {:bulk_read_failed, reason}}
    end
  end
end
