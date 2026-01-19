defmodule AdbShellEx.Integration.ScreenshotTest do
  @moduledoc """
  Integration tests for screenshot capture.
  
  Run with:
    ADB_HOST=localhost mix test test/integration/screenshot_test.exs --include integration
  
  Screenshots are saved to: /tmp/adbshell_screenshots/
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  @host System.get_env("ADB_HOST", "localhost")
  @port String.to_integer(System.get_env("ADB_PORT", "5555"))
  
  # Save screenshots to /tmp/adbshell_screenshots
  @screenshot_dir "/tmp/adbshell_screenshots"

  setup_all do
    IO.puts("\n📸 Screenshot Tests - Connecting to #{@host}:#{@port}...")
    
    # Create screenshot directory
    File.mkdir_p!(@screenshot_dir)
    IO.puts("   Screenshots will be saved to: #{@screenshot_dir}")
    
    case AdbShellEx.connect(host: @host, port: @port, timeout: 10_000) do
      {:ok, conn} ->
        on_exit(fn -> AdbShellEx.disconnect(conn) end)
        {:ok, conn: conn, screenshot_dir: @screenshot_dir}
      {:error, reason} ->
        IO.puts("❌ Connection failed: #{inspect(reason)}")
        :skip
    end
  end

  describe "screencap" do
    test "capture screenshot to device and pull", %{conn: conn, screenshot_dir: dir} do
      remote_path = "/data/local/tmp/test_screenshot.png"
      timestamp = DateTime.utc_now() |> DateTime.to_iso8601(:basic) |> String.replace(~r/[:\.]/, "-")
      local_path = Path.join(dir, "screenshot_pull_#{timestamp}.png")
      
      # Capture screenshot on device
      {:ok, _output} = AdbShellEx.shell(conn, "screencap -p #{remote_path}")
      IO.puts("  📸 Screenshot captured to #{remote_path}")
      
      # Verify file exists
      {:ok, stat} = AdbShellEx.stat(conn, remote_path)
      assert stat.size > 0, "Screenshot file should not be empty"
      IO.puts("  📊 Screenshot size: #{stat.size} bytes")
      
      # Pull to local
      :ok = AdbShellEx.pull(conn, remote_path, local_path)
      assert File.exists?(local_path)
      
      # Verify PNG header
      {:ok, <<header::binary-size(8), _rest::binary>>} = File.read(local_path)
      png_signature = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>>
      assert header == png_signature, "File should be valid PNG"
      
      IO.puts("  ✅ Screenshot saved to: #{local_path}")
      IO.puts("     Open with: open #{local_path}")
      
      # Cleanup remote only
      AdbShellEx.shell(conn, "rm #{remote_path}")
    end

    test "capture screenshot via exec (binary output)", %{conn: conn, screenshot_dir: dir} do
      timestamp = DateTime.utc_now() |> DateTime.to_iso8601(:basic) |> String.replace(~r/[:\.]/, "-")
      local_path = Path.join(dir, "screenshot_exec_#{timestamp}.png")
      
      # Use exec for direct binary output
      {:ok, png_data} = AdbShellEx.exec(conn, "screencap -p", timeout: 10_000)
      
      assert byte_size(png_data) > 1000, "Screenshot should have significant data"
      
      # Verify PNG header
      <<header::binary-size(8), _rest::binary>> = png_data
      png_signature = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>>
      assert header == png_signature, "Output should be valid PNG"
      
      # Save to file
      File.write!(local_path, png_data)
      
      IO.puts("  📸 Direct screenshot: #{byte_size(png_data)} bytes")
      IO.puts("  ✅ Screenshot saved to: #{local_path}")
      IO.puts("     Open with: open #{local_path}")
    end
  end

  describe "screen info" do
    test "get display size", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "wm size")
      assert String.contains?(output, "Physical size:")
      
      # Parse dimensions
      case Regex.run(~r/Physical size: (\d+)x(\d+)/, output) do
        [_, width, height] ->
          IO.puts("  📱 Display size: #{width}x#{height}")
        _ ->
          IO.puts("  📱 Display info: #{String.trim(output)}")
      end
    end

    test "get display density", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "wm density")
      assert String.contains?(output, "density")
      IO.puts("  📱 #{String.trim(output)}")
    end
  end
end
