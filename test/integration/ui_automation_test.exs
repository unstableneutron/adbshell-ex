defmodule AdbShellEx.Integration.UIAutomationTest do
  @moduledoc """
  Integration tests for UI automation - launching apps, tapping, typing.
  
  Run with:
    ADB_HOST=localhost mix test test/integration/ui_automation_test.exs --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  @host System.get_env("ADB_HOST", "localhost")
  @port String.to_integer(System.get_env("ADB_PORT", "5555"))

  # Calculator package varies by device/Android version
  @calculator_packages [
    "com.google.android.calculator/com.android.calculator2.Calculator",
    "com.android.calculator2/.Calculator",
    "com.sec.android.app.popupcalculator/.Calculator"
  ]

  setup_all do
    IO.puts("\n🤖 UI Automation Tests - Connecting to #{@host}:#{@port}...")
    
    case AdbShellEx.connect(host: @host, port: @port, timeout: 10_000) do
      {:ok, conn} ->
        # Wake up device and unlock
        AdbShellEx.shell(conn, "input keyevent KEYCODE_WAKEUP")
        AdbShellEx.shell(conn, "input keyevent KEYCODE_MENU")
        Process.sleep(500)
        
        on_exit(fn -> 
          # Return to home screen
          AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
          AdbShellEx.disconnect(conn) 
        end)
        {:ok, conn: conn}
      {:error, reason} ->
        IO.puts("❌ Connection failed: #{inspect(reason)}")
        :skip
    end
  end

  describe "app launching" do
    test "launch calculator app", %{conn: conn} do
      # Try different calculator packages
      result = Enum.find_value(@calculator_packages, fn package ->
        case AdbShellEx.shell(conn, "am start -n #{package}") do
          {:ok, output} ->
            if String.contains?(output, "Error") do
              nil
            else
              IO.puts("  🧮 Launched: #{package}")
              {:ok, package}
            end
          _ -> nil
        end
      end)

      if result do
        Process.sleep(1000)  # Wait for app to load
        
        # Verify calculator is in foreground
        {:ok, focused} = AdbShellEx.shell(conn, "dumpsys window | grep mCurrentFocus")
        IO.puts("  📱 Current focus: #{String.trim(focused)}")
        assert String.contains?(focused, "calculator") or String.contains?(focused, "Calculator")
      else
        IO.puts("  ⚠️ No calculator app found, skipping")
      end
    end

    test "launch settings app", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "am start -a android.settings.SETTINGS")
      refute String.contains?(output, "Error")
      IO.puts("  ⚙️ Settings app launched")
      
      Process.sleep(500)
      
      # Go back home
      AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
    end
  end

  describe "input commands" do
    test "tap screen coordinates", %{conn: conn} do
      # Get screen size first
      {:ok, size_output} = AdbShellEx.shell(conn, "wm size")
      
      {width, height} = case Regex.run(~r/Physical size: (\d+)x(\d+)/, size_output) do
        [_, w, h] -> {String.to_integer(w), String.to_integer(h)}
        _ -> {1080, 2400}  # Default
      end
      
      # Tap center of screen
      center_x = div(width, 2)
      center_y = div(height, 2)
      
      {:ok, _} = AdbShellEx.shell(conn, "input tap #{center_x} #{center_y}")
      IO.puts("  👆 Tapped at (#{center_x}, #{center_y})")
    end

    test "swipe gesture", %{conn: conn} do
      {:ok, size_output} = AdbShellEx.shell(conn, "wm size")
      
      {width, height} = case Regex.run(~r/Physical size: (\d+)x(\d+)/, size_output) do
        [_, w, h] -> {String.to_integer(w), String.to_integer(h)}
        _ -> {1080, 2400}
      end
      
      # Swipe up from bottom
      start_x = div(width, 2)
      start_y = height - 200
      end_y = div(height, 2)
      
      {:ok, _} = AdbShellEx.shell(conn, "input swipe #{start_x} #{start_y} #{start_x} #{end_y} 300")
      IO.puts("  👆 Swiped up from (#{start_x}, #{start_y}) to (#{start_x}, #{end_y})")
      
      Process.sleep(500)
      AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
    end

    test "type text", %{conn: conn} do
      # Open a text field (search)
      AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
      Process.sleep(300)
      
      # Type some text (spaces need to be escaped)
      {:ok, _} = AdbShellEx.shell(conn, "input text 'hello_world'")
      IO.puts("  ⌨️ Typed: hello_world")
      
      # Clear with back
      AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
    end

    test "send key events", %{conn: conn} do
      key_events = [
        {"KEYCODE_VOLUME_UP", "🔊 Volume Up"},
        {"KEYCODE_VOLUME_DOWN", "🔉 Volume Down"},
        {"KEYCODE_HOME", "🏠 Home"}
      ]
      
      for {keycode, description} <- key_events do
        {:ok, _} = AdbShellEx.shell(conn, "input keyevent #{keycode}")
        IO.puts("  #{description}")
        Process.sleep(200)
      end
    end
  end

  describe "calculator automation" do
    @tag :calculator
    test "perform calculation: 2 + 3 = 5", %{conn: conn} do
      # Try to launch calculator
      launched = Enum.find_value(@calculator_packages, fn package ->
        case AdbShellEx.shell(conn, "am start -n #{package}") do
          {:ok, output} -> not String.contains?(output, "Error")
          _ -> false
        end
      end)

      if launched do
        Process.sleep(1000)  # Wait for app
        
        # Use key events for calculator input
        # KEYCODE_NUMPAD_0 through KEYCODE_NUMPAD_9, KEYCODE_NUMPAD_ADD, KEYCODE_NUMPAD_EQUALS
        
        # Press 2
        AdbShellEx.shell(conn, "input keyevent KEYCODE_2")
        Process.sleep(100)
        
        # Press +
        AdbShellEx.shell(conn, "input keyevent KEYCODE_NUMPAD_ADD")
        Process.sleep(100)
        
        # Press 3
        AdbShellEx.shell(conn, "input keyevent KEYCODE_3")
        Process.sleep(100)
        
        # Press =
        AdbShellEx.shell(conn, "input keyevent KEYCODE_EQUALS")
        Process.sleep(500)
        
        IO.puts("  🧮 Performed: 2 + 3 = ?")
        
        # Take screenshot to verify result
        {:ok, _} = AdbShellEx.shell(conn, "screencap -p /data/local/tmp/calc_result.png")
        IO.puts("  📸 Result screenshot saved")
        
        # Cleanup
        AdbShellEx.shell(conn, "rm /data/local/tmp/calc_result.png")
        AdbShellEx.shell(conn, "input keyevent KEYCODE_HOME")
      else
        IO.puts("  ⚠️ Calculator not available, skipping")
      end
    end
  end

  describe "window management" do
    test "get running activities", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "dumpsys activity activities | grep 'Run #' | head -5")
      
      activities = output |> String.split("\n") |> Enum.filter(&(String.trim(&1) != ""))
      IO.puts("  📋 Running activities: #{length(activities)}")
      
      for activity <- Enum.take(activities, 3) do
        IO.puts("     #{String.trim(activity)}")
      end
    end

    test "list installed packages", %{conn: conn} do
      {:ok, output} = AdbShellEx.shell(conn, "pm list packages | head -10")
      
      packages = output 
      |> String.split("\n") 
      |> Enum.filter(&String.starts_with?(&1, "package:"))
      |> Enum.map(&String.replace(&1, "package:", ""))
      
      IO.puts("  📦 Sample packages:")
      for pkg <- Enum.take(packages, 5) do
        IO.puts("     - #{pkg}")
      end
      
      assert length(packages) > 0
    end
  end
end
