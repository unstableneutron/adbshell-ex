defmodule AdbShellEx.Integration.FileTransferTest do
  @moduledoc """
  Comprehensive file transfer integration tests.
  
  Run with:
    ADB_HOST=localhost mix test test/integration/file_transfer_test.exs --include integration
  """
  use ExUnit.Case, async: false

  @moduletag :integration

  @host System.get_env("ADB_HOST", "localhost")
  @port String.to_integer(System.get_env("ADB_PORT", "5555"))

  @test_dir "/data/local/tmp/adbshell_test"

  setup_all do
    IO.puts("\n📁 File Transfer Tests - Connecting to #{@host}:#{@port}...")
    
    case AdbShellEx.connect(host: @host, port: @port, timeout: 10_000) do
      {:ok, conn} ->
        # Create test directory
        AdbShellEx.shell(conn, "mkdir -p #{@test_dir}")
        
        on_exit(fn -> 
          # Cleanup test directory
          AdbShellEx.shell(conn, "rm -rf #{@test_dir}")
          AdbShellEx.disconnect(conn) 
        end)
        {:ok, conn: conn}
      {:error, reason} ->
        IO.puts("❌ Connection failed: #{inspect(reason)}")
        :skip
    end
  end

  describe "push operations" do
    test "push small text file", %{conn: conn} do
      content = "Hello from Elixir!\nTimestamp: #{DateTime.utc_now()}"
      local_path = Path.join(System.tmp_dir!(), "small_test.txt")
      remote_path = "#{@test_dir}/small_test.txt"
      
      File.write!(local_path, content)
      
      try do
        :ok = AdbShellEx.push(conn, local_path, remote_path)
        
        # Verify content
        {:ok, cat_output} = AdbShellEx.shell(conn, "cat #{remote_path}")
        assert String.contains?(cat_output, "Hello from Elixir!")
        IO.puts("  ✅ Small file push verified")
      after
        File.rm(local_path)
      end
    end

    test "push binary file", %{conn: conn} do
      # Create a binary file with random data
      binary_data = :crypto.strong_rand_bytes(4096)
      local_path = Path.join(System.tmp_dir!(), "binary_test.bin")
      remote_path = "#{@test_dir}/binary_test.bin"
      
      File.write!(local_path, binary_data)
      
      try do
        :ok = AdbShellEx.push(conn, local_path, remote_path)
        
        # Verify size
        {:ok, stat} = AdbShellEx.stat(conn, remote_path)
        assert stat.size == 4096
        IO.puts("  ✅ Binary file (4KB) push verified")
      after
        File.rm(local_path)
      end
    end

    test "push larger file (100KB)", %{conn: conn} do
      # Create 100KB file
      data = :crypto.strong_rand_bytes(100 * 1024)
      local_path = Path.join(System.tmp_dir!(), "large_test.bin")
      remote_path = "#{@test_dir}/large_test.bin"
      
      File.write!(local_path, data)
      
      try do
        start_time = System.monotonic_time(:millisecond)
        :ok = AdbShellEx.push(conn, local_path, remote_path)
        elapsed = System.monotonic_time(:millisecond) - start_time
        
        {:ok, stat} = AdbShellEx.stat(conn, remote_path)
        assert stat.size == 100 * 1024
        
        speed_kbps = (100 * 1024 / 1024) / (elapsed / 1000)
        IO.puts("  ✅ Large file (100KB) pushed in #{elapsed}ms (~#{Float.round(speed_kbps, 1)} KB/s)")
      after
        File.rm(local_path)
      end
    end

    test "push with specific permissions", %{conn: conn} do
      content = "#!/bin/sh\necho 'test script'"
      local_path = Path.join(System.tmp_dir!(), "script.sh")
      remote_path = "#{@test_dir}/script.sh"
      
      File.write!(local_path, content)
      
      try do
        :ok = AdbShellEx.push(conn, local_path, remote_path, mode: 0o755)
        
        # Verify permissions
        {:ok, ls_output} = AdbShellEx.shell(conn, "ls -la #{remote_path}")
        assert String.contains?(ls_output, "rwx")
        IO.puts("  ✅ Executable permissions verified: #{String.trim(ls_output)}")
      after
        File.rm(local_path)
      end
    end
  end

  describe "pull operations" do
    test "pull text file", %{conn: conn} do
      content = "Remote content created at #{DateTime.utc_now()}"
      remote_path = "#{@test_dir}/remote_text.txt"
      local_path = Path.join(System.tmp_dir!(), "pulled_text.txt")
      
      # Create file on device
      AdbShellEx.shell(conn, "echo '#{content}' > #{remote_path}")
      
      try do
        :ok = AdbShellEx.pull(conn, remote_path, local_path)
        
        pulled_content = File.read!(local_path)
        assert String.contains?(pulled_content, "Remote content")
        IO.puts("  ✅ Text file pull verified")
      after
        File.rm(local_path)
      end
    end

    test "pull binary file with verification", %{conn: conn} do
      # Create known binary on device using dd
      remote_path = "#{@test_dir}/random.bin"
      local_path = Path.join(System.tmp_dir!(), "pulled_random.bin")
      
      AdbShellEx.shell(conn, "dd if=/dev/urandom of=#{remote_path} bs=1024 count=10 2>/dev/null")
      
      try do
        # Get expected size
        {:ok, stat} = AdbShellEx.stat(conn, remote_path)
        expected_size = stat.size
        
        :ok = AdbShellEx.pull(conn, remote_path, local_path)
        
        actual_size = File.stat!(local_path).size
        assert actual_size == expected_size
        IO.puts("  ✅ Binary file pull verified (#{actual_size} bytes)")
      after
        File.rm(local_path)
      end
    end

    test "pull to memory", %{conn: conn} do
      content = "In-memory content test"
      remote_path = "#{@test_dir}/memory_test.txt"
      
      AdbShellEx.shell(conn, "echo '#{content}' > #{remote_path}")
      
      {:ok, data} = AdbShellEx.ADB.FileSync.Pull.pull_data(conn, remote_path)
      assert String.contains?(data, "In-memory")
      IO.puts("  ✅ Pull to memory verified (#{byte_size(data)} bytes)")
    end
  end

  describe "directory operations" do
    test "list directory contents", %{conn: conn} do
      # Create some files
      AdbShellEx.shell(conn, "touch #{@test_dir}/file1.txt #{@test_dir}/file2.txt")
      AdbShellEx.shell(conn, "mkdir -p #{@test_dir}/subdir")
      
      {:ok, entries} = AdbShellEx.list(conn, @test_dir)
      
      names = Enum.map(entries, & &1.name)
      assert "file1.txt" in names
      assert "file2.txt" in names
      assert "subdir" in names
      
      IO.puts("  📂 Listed #{length(entries)} entries")
      for entry <- entries do
        type = if Bitwise.band(entry.mode, 0o40000) != 0, do: "📁", else: "📄"
        IO.puts("     #{type} #{entry.name} (#{entry.size} bytes)")
      end
    end

    test "stat various file types", %{conn: conn} do
      # Regular file
      AdbShellEx.shell(conn, "echo 'test' > #{@test_dir}/regular.txt")
      {:ok, stat} = AdbShellEx.stat(conn, "#{@test_dir}/regular.txt")
      assert stat.size > 0
      IO.puts("  📄 Regular file: mode=#{Integer.to_string(stat.mode, 8)}")
      
      # Directory
      {:ok, dir_stat} = AdbShellEx.stat(conn, @test_dir)
      is_dir = Bitwise.band(dir_stat.mode, 0o40000) != 0
      assert is_dir
      IO.puts("  📁 Directory: mode=#{Integer.to_string(dir_stat.mode, 8)}")
    end
  end

  describe "round-trip verification" do
    test "push then pull with checksum", %{conn: conn} do
      # Generate random data
      original_data = :crypto.strong_rand_bytes(8192)
      original_hash = :crypto.hash(:sha256, original_data) |> Base.encode16()
      
      local_push = Path.join(System.tmp_dir!(), "push_verify.bin")
      local_pull = Path.join(System.tmp_dir!(), "pull_verify.bin")
      remote_path = "#{@test_dir}/verify.bin"
      
      File.write!(local_push, original_data)
      
      try do
        # Push
        :ok = AdbShellEx.push(conn, local_push, remote_path)
        
        # Pull
        :ok = AdbShellEx.pull(conn, remote_path, local_pull)
        
        # Verify
        pulled_data = File.read!(local_pull)
        pulled_hash = :crypto.hash(:sha256, pulled_data) |> Base.encode16()
        
        assert original_hash == pulled_hash, "Data corruption detected!"
        IO.puts("  ✅ Round-trip verified (SHA256: #{String.slice(original_hash, 0, 16)}...)")
      after
        File.rm(local_push)
        File.rm(local_pull)
      end
    end
  end
end
