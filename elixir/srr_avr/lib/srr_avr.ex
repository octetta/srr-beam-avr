defmodule SrrAvr do
  @moduledoc """
  Elixir / BEAM host controller for AVR Arduino running the SRR Tiny I/O server.
  """

  alias SrrAvr.Client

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
