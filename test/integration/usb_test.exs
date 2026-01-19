defmodule AdbShellEx.Integration.USBTest do
  @moduledoc """
  Integration tests for USB transport.
  
  Prerequisites:
    - Physical Android device connected via USB
    - USB debugging enabled on device
    - Proper udev rules (Linux) or permissions (macOS)
  
  Run with:
    mix test test/integration/usb_test.exs --include usb
  
  To run with specific device serial:
    ADB_SERIAL=XXXXXXXX mix test test/integration/usb_test.exs --include usb
  """
  use ExUnit.Case, async: false

  @moduletag :usb

  @serial System.get_env("ADB_SERIAL")

  setup_all do
    IO.puts("\n🔌 USB Transport Tests")
    IO.puts("   Serial: #{@serial || "(auto-detect)"}")
    
    # Check if USB module is available
    unless Code.ensure_loaded?(AdbShellEx.ADB.Transport.USB) do
      IO.puts("❌ USB transport module not available")
      :skip
    end

    # Try to connect via USB
    opts = [transport: :usb, timeout: 10_000]
    opts = if @serial, do: Keyword.put(opts, :serial, @serial), else: opts
    
    case AdbShellEx.connect(opts) do
      {:ok, conn} ->
        IO.puts("✅ Connected via USB!")
        on_exit(fn -> AdbShellEx.disconnect(conn) end)
        {:ok, conn: conn}
      
      {:error, :not_implemented} ->
        IO.puts("⚠️ USB transport not fully implemented yet")
        IO.puts("   Run with TCP: ADB_HOST=<ip> mix test --include integration")
        :skip
      
      {:error, reason} ->
        IO.puts("❌ USB connection failed: #{inspect(reason)}")
        IO.puts("")
        IO.puts("Troubleshooting:")
        IO.puts("  1. Check device is connected: adb devices")
        IO.puts("  2. Verify USB debugging is enabled")
        IO.puts("  3. Accept USB debugging prompt on device")
        :skip
    end
  end

  describe "USB device discovery" do
    @tag :discovery
    test "list available USB devices" do
      alias AdbShellEx.ADB.USB.Discovery
      
      devices = Discovery.list_devices()
      
      IO.puts("  📱 Found #{length(devices)} USB device(s)")
      for {_device, info} <- devices do
        IO.puts("     - #{info[:serial] || "unknown"}: #{info[:product] || "Android device"}")
      end
    end
  end

  describe "basic operations over USB" do
    test "shell command", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "echo 'Hello via USB'")
      assert String.contains?(output, "Hello via USB")
      IO.puts("  ✅ Shell command works over USB")
    end

    test "get device info", %{conn: conn} do
      {:ok, model} = AdbShellEx.shell(conn, "getprop ro.product.model")
      {:ok, android_version} = AdbShellEx.shell(conn, "getprop ro.build.version.release")
      {:ok, serial} = AdbShellEx.shell(conn, "getprop ro.serialno")
      
      IO.puts("  📱 Device: #{String.trim(model)}")
      IO.puts("  📱 Android: #{String.trim(android_version)}")
      IO.puts("  📱 Serial: #{String.trim(serial)}")
    end

    test "file push and pull", %{conn: conn} do
      content = "USB transfer test - #{DateTime.utc_now()}"
      local_push = Path.join(System.tmp_dir!(), "usb_test.txt")
      local_pull = Path.join(System.tmp_dir!(), "usb_pulled.txt")
      remote_path = "/data/local/tmp/usb_test.txt"
      
      File.write!(local_push, content)
      
      try do
        :ok = AdbShellEx.push(conn, local_push, remote_path)
        IO.puts("  📤 Push via USB successful")
        
        :ok = AdbShellEx.pull(conn, remote_path, local_pull)
        IO.puts("  📥 Pull via USB successful")
        
        assert File.read!(local_pull) == content
        IO.puts("  ✅ Content verified")
        
        AdbShellEx.shell(conn, "rm #{remote_path}")
      after
        File.rm(local_push)
        File.rm(local_pull)
      end
    end
  end

  describe "USB-specific features" do
    test "check USB connection mode", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "getprop sys.usb.config")
      IO.puts("  🔌 USB config: #{String.trim(output)}")
    end

    test "get battery status", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "dumpsys battery | grep level")
      
      case Regex.run(~r/level: (\d+)/, output) do
        [_, level] ->
          IO.puts("  🔋 Battery level: #{level}%")
        _ ->
          IO.puts("  🔋 Battery info: #{String.trim(output)}")
      end
    end
  end

  describe "USB vs TCP comparison" do
    @tag :benchmark
    test "transfer speed comparison", %{conn: conn} do
      # Create 1MB test file
      data = :crypto.strong_rand_bytes(1024 * 1024)
      local_path = Path.join(System.tmp_dir!(), "speed_test.bin")
      remote_path = "/data/local/tmp/speed_test.bin"
      
      File.write!(local_path, data)
      
      try do
        # Push timing
        start = System.monotonic_time(:millisecond)
        :ok = AdbShellEx.push(conn, local_path, remote_path)
        push_time = System.monotonic_time(:millisecond) - start
        push_speed = 1024 / (push_time / 1000)  # KB/s
        
        # Pull timing
        local_pull = Path.join(System.tmp_dir!(), "speed_pulled.bin")
        start = System.monotonic_time(:millisecond)
        :ok = AdbShellEx.pull(conn, remote_path, local_pull)
        pull_time = System.monotonic_time(:millisecond) - start
        pull_speed = 1024 / (pull_time / 1000)  # KB/s
        
        IO.puts("  📊 USB Transfer Speeds (1MB file):")
        IO.puts("     Push: #{push_time}ms (~#{Float.round(push_speed, 1)} KB/s)")
        IO.puts("     Pull: #{pull_time}ms (~#{Float.round(pull_speed, 1)} KB/s)")
        
        AdbShellEx.shell(conn, "rm #{remote_path}")
        File.rm(local_pull)
      after
        File.rm(local_path)
      end
    end
  end
end
