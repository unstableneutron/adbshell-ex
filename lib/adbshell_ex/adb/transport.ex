defmodule AdbShellEx.ADB.Transport do
  @moduledoc "Transport behaviour for ADB connections"

  @type t :: term()
  @type error :: {:error, term()}

  @callback connect(opts :: keyword()) :: {:ok, t()} | error()
  @callback close(t()) :: :ok
  @callback send(t(), iodata()) :: :ok | error()
  @callback recv(t(), bytes :: non_neg_integer(), timeout()) :: {:ok, binary()} | error()
end
