defmodule SrrAvr.MixProject do
  use Mix.Project

  def project do
    [
      app: :srr_avr,
      version: "0.1.0",
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      deps: []
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end
end
