defmodule AdbShellEx.MixProject do
  use Mix.Project

  def project do
    [
      app: :adbshell_ex,
      version: "0.1.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :public_key, :crypto]
    ]
  end

  defp deps do
    [
      {:stream_data, "~> 1.0", only: [:test, :dev]},
      {:usb, "~> 0.2", optional: true}
    ]
  end
end
