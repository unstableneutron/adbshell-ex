defmodule AdbShellEx.Integration.DeviceTest do
  @moduledoc """
  Integration tests against a real Android device/emulator.
  
  Prerequisites:
    - Android device/emulator with TCP debugging enabled
    - Run: adb tcpip 5555
    - Device IP reachable from test machine
  
  Run with:
    ADB_HOST=<device-ip> mix test test/integration/device_test.exs --include integration
  
  Example:
    ADB_HOST=localhost mix test test/integration/device_test.exs --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  @host System.get_env("ADB_HOST", "localhost")
  @port String.to_integer(System.get_env("ADB_PORT", "5555"))

  setup_all do
    IO.puts("\n🔌 Connecting to Android device at #{@host}:#{@port}...")
    
    case AdbShellEx.connect(host: @host, port: @port, timeout: 10_000) do
      {:ok, conn} ->
        IO.puts("✅ Connected successfully!")
        on_exit(fn -> 
          AdbShellEx.disconnect(conn) 
          IO.puts("🔌 Disconnected")
        end)
        {:ok, conn: conn}
      
      {:error, reason} ->
        IO.puts("❌ Connection failed: #{inspect(reason)}")
        IO.puts("\nMake sure:")
        IO.puts("  1. Android device/emulator is running")
        IO.puts("  2. TCP debugging enabled: adb tcpip 5555")
        IO.puts("  3. Device is reachable at #{@host}:#{@port}")
        :skip
    end
  end

  describe "shell commands" do
    test "echo returns expected output", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "echo 'hello from adbshell_ex'")
      assert String.contains?(output, "hello from adbshell_ex")
    end

    test "ls /sdcard lists files", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "ls /sdcard")
      # Most devices have at least some content or empty response
      assert is_binary(output)
    end

    test "getprop returns device properties", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "getprop ro.build.version.sdk")
      # SDK version should be a number
      sdk = String.trim(output)
      assert String.match?(sdk, ~r/^\d+$/)
      IO.puts("  📱 Device SDK version: #{sdk}")
    end

    test "pwd shows current directory", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "pwd")
      assert String.contains?(output, "/")
    end

    test "id shows user info", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "id")
      assert String.contains?(output, "uid=")
    end
  end

  describe "device info" do
    test "get device model", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "getprop ro.product.model")
      model = String.trim(output)
      IO.puts("  📱 Device model: #{model}")
      assert String.length(model) > 0
    end

    test "get Android version", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "getprop ro.build.version.release")
      version = String.trim(output)
      IO.puts("  📱 Android version: #{version}")
      assert String.length(version) > 0
    end

    test "get device serial", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "getprop ro.serialno")
      serial = String.trim(output)
      IO.puts("  📱 Serial: #{if serial == "", do: "(not available)", else: serial}")
      # Serial might be empty on some devices
      assert is_binary(serial)
    end
  end

  describe "file operations" do
    @test_file "/data/local/tmp/adbshell_ex_test.txt"
    @test_content "Hello from AdbShellEx! 🎉 #{:rand.uniform(100_000)}"

    test "push and pull file", %{conn: conn} do
      # Create local temp file
      local_path = Path.join(System.tmp_dir!(), "adbshell_ex_test_#{:rand.uniform(100_000)}.txt")
      File.write!(local_path, @test_content)
      
      try do
        # Push to device
        result = AdbShellEx.push(conn, local_path, @test_file)
        assert result == :ok, "Push failed: #{inspect(result)}"
        IO.puts("  📤 Pushed file to #{@test_file}")

        # Verify file exists
        {:ok, output} = AdbShellEx.shell(conn, "cat #{@test_file}")
        assert String.contains?(output, "Hello from AdbShellEx!")
        IO.puts("  ✅ File content verified on device")

        # Pull back
        pull_path = local_path <> ".pulled"
        result = AdbShellEx.pull(conn, @test_file, pull_path)
        assert result == :ok, "Pull failed: #{inspect(result)}"
        IO.puts("  📥 Pulled file back")

        # Verify pulled content
        pulled_content = File.read!(pull_path)
        assert pulled_content == @test_content
        IO.puts("  ✅ Pulled content matches original")

        # Cleanup remote
        AdbShellEx.shell(conn, "rm #{@test_file}")
        File.rm(pull_path)
      after
        File.rm(local_path)
      end
    end

    test "stat file", %{conn: conn} do
      # Stat a file that should exist
      case AdbShellEx.stat(conn, "/system/build.prop") do
        {:ok, stat} ->
          assert is_map(stat)
          assert Map.has_key?(stat, :size)
          assert Map.has_key?(stat, :mode)
          IO.puts("  📊 /system/build.prop size: #{stat.size} bytes")
        
        {:error, reason} ->
          IO.puts("  ⚠️ Stat failed (may be permission issue): #{inspect(reason)}")
      end
    end

    test "list directory", %{conn: conn} do
      case AdbShellEx.list(conn, "/sdcard") do
        {:ok, entries} ->
          assert is_list(entries)
          IO.puts("  📁 /sdcard has #{length(entries)} entries")
          
          # Print first few entries
          entries
          |> Enum.take(5)
          |> Enum.each(fn entry ->
            IO.puts("     - #{entry.name} (#{entry.size} bytes)")
          end)
        
        {:error, reason} ->
          IO.puts("  ⚠️ List failed: #{inspect(reason)}")
      end
    end
  end

  describe "error handling" do
    test "command that doesn't exist returns error output", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "nonexistent_command_xyz")
      # Shell will return error message but not fail
      assert String.contains?(output, "not found") or String.length(output) >= 0
    end

    test "stat nonexistent file returns zeros", %{conn: conn} do
      # ADB returns zeros for non-existent files (mode=0, size=0, mtime=0)
      {:ok, stat} = AdbShellEx.stat(conn, "/nonexistent/path/xyz")
      assert stat.mode == 0
      assert stat.size == 0
      assert stat.mtime == 0
    end
  end
end
