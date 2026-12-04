defmodule SrrAvr do
  @moduledoc """
  Elixir / BEAM host controller for AVR Arduino running the SRR Tiny I/O server.
  """

  alias SrrAvr.Client

  @doc """
  Resolves the transport from `SRR_SERIAL` (e.g. `/dev/ttyACM0`) and `SRR_BAUD`
  (default `115200`), falling back to the local C simulator `build/avr_sim`.
  """
  def default_transport do
    case System.get_env("SRR_SERIAL") do
      nil ->
        {:sim, Path.expand("../../../build/avr_sim", __DIR__)}

      "" ->
        {:sim, Path.expand("../../../build/avr_sim", __DIR__)}

      device ->
        baud =
          case Integer.parse(System.get_env("SRR_BAUD", "115200")) do
            {n, _} -> n
            :error -> 115_200
          end

        {:serial, device, baud}
    end
  end

  @doc "Resolves wire profile from `SRR_PROFILE` (`compact` | `full`, default `full`)."
  def default_profile do
    case System.get_env("SRR_PROFILE") do
      "compact" -> :compact
      _ -> :full
    end
  end

  @doc """
  Starts the supervised AVR Client + Web UI (used by `make web` / `make web-serial`).
  """
  def start_web(opts \\ []) do
    SrrAvr.Supervisor.start_link(opts)
  end

  @doc """
  Starts the supervised AVR Client + Web UI and blocks forever (for `mix run`).
  """
  def run_web(opts \\ []) do
    {:ok, _sup} = start_web(opts)
    Process.sleep(:infinity)
  end

  @doc """
  Interactive conference demo helper: blinks pin 13, reads ADC0, and sweeps PWM on pin 9.
  """
  def demo(opts \\ []) do
    {:ok, avr} = Client.start_link(opts)
    {:ok, "PONG"} = Client.ping(avr)
    :ok = Client.pin_mode(avr, 13, :output)
    :ok = Client.gpio_write(avr, 13, 1)
    {:ok, 1} = Client.gpio_read(avr, 13)
    :ok = Client.gpio_pulse(avr, 13, 0)
    {:ok, adc0} = Client.adc_read(avr, 0)
    :ok = Client.pwm_write(avr, 9, 128)
    Client.stop(avr)
    {:ok, %{pong: "PONG", adc0: adc0}}
  end
end
