# AdbShellEx

Elixir client library for Android Debug Bridge (ADB) protocol.

## Installation

Add to your `mix.exs`:

```elixir
def deps do
  [{:adbshell_ex, "~> 0.1.0"}]
end
```

## Usage

### TCP Connection

```elixir
# Connect to device over TCP (e.g., via adb tcpip 5555)
{:ok, conn} = AdbShellEx.connect("192.168.1.100", 5555)

# Execute shell commands
{:ok, output} = AdbShellEx.shell(conn, "ls -la /sdcard")
IO.puts(output)

# Push/pull files
:ok = AdbShellEx.push(conn, "local_file.txt", "/sdcard/remote.txt")
:ok = AdbShellEx.pull(conn, "/sdcard/remote.txt", "downloaded.txt")

# Disconnect
AdbShellEx.disconnect(conn)
```

### USB Connection

```elixir
# Connect via USB (requires circuits_usb)
{:ok, conn} = AdbShellEx.connect(transport: :usb)

# Or specify device serial
{:ok, conn} = AdbShellEx.connect(transport: :usb, serial: "XXXXXXXX")
```

### Authentication

For devices requiring RSA authentication:

```elixir
{:ok, conn} = AdbShellEx.connect(
  "192.168.1.100",
  5555,
  auth_keys: ["~/.android/adbkey"]
)
```

## Features

- [x] TCP transport
- [x] USB transport (requires circuits_usb)
- [x] RSA authentication
- [x] Shell command execution
- [x] File push/pull (FileSync protocol)
- [x] Directory listing
- [x] Device reboot

## Protocol

Implements ADB protocol version 0x01000000 with:
- 24-byte message headers (cmd, arg0, arg1, data_len, crc, magic)
- CNXN/AUTH handshake
- OPEN/OKAY/WRTE/CLSE stream management
- FileSync (STAT/LIST/SEND/RECV/DATA/DONE) for file operations
