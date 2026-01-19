defmodule AdbShellEx.ConnectionError do
  @moduledoc """
  Raised when a connection to the device fails.
  """
  defexception [:message, :reason]

  @impl true
  def exception(opts) do
    reason = Keyword.get(opts, :reason, :unknown)
    message = Keyword.get(opts, :message, "Connection failed: #{inspect(reason)}")
    %__MODULE__{message: message, reason: reason}
  end
end

defmodule AdbShellEx.AuthError do
  @moduledoc """
  Raised when authentication with the device fails.
  """
  defexception [:message, :reason]

  @impl true
  def exception(opts) do
    reason = Keyword.get(opts, :reason, :unknown)
    message = Keyword.get(opts, :message, "Authentication failed: #{inspect(reason)}")
    %__MODULE__{message: message, reason: reason}
  end
end

defmodule AdbShellEx.TimeoutError do
  @moduledoc """
  Raised when an operation times out.
  """
  defexception [:message, :operation, :timeout_ms]

  @impl true
  def exception(opts) do
    operation = Keyword.get(opts, :operation, :unknown)
    timeout_ms = Keyword.get(opts, :timeout_ms)
    message = Keyword.get(opts, :message, "Operation #{operation} timed out after #{timeout_ms}ms")
    %__MODULE__{message: message, operation: operation, timeout_ms: timeout_ms}
  end
end

defmodule AdbShellEx.ProtocolError do
  @moduledoc """
  Raised when an ADB protocol error occurs.
  """
  defexception [:message, :reason, :data]

  @impl true
  def exception(opts) do
    reason = Keyword.get(opts, :reason, :unknown)
    data = Keyword.get(opts, :data)
    message = Keyword.get(opts, :message, "Protocol error: #{inspect(reason)}")
    %__MODULE__{message: message, reason: reason, data: data}
  end
end
