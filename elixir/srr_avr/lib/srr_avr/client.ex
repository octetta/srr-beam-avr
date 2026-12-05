defmodule SrrAvr.Client do
  @moduledoc """
  Thin functional AVR Arduino I/O & simulator client over `SRR.Client` and `SRR.AVR`.
  """

  alias SRR.{AVR, Client}

  @service_sim 2
  @sim_op_stats 0x01
  @sim_op_pins 0x02
  @sim_op_adc_set 0x03

  @default_timeout 2_000

  def start_link(opts \\ []) do
    defaults = [
      transport: {:sim, Path.expand("../../../build/avr_sim", __DIR__)},
      dtr_wait: true,
      wire_tap: true
    ]

    Client.start_link(Keyword.merge(defaults, opts))
  end

  defdelegate stop(server), to: Client
  defdelegate info(server), to: Client
  defdelegate last_wire(server), to: Client
  defdelegate set_profile(server, profile), to: Client

  def ping(server, timeout \\ @default_timeout), do: map_err(AVR.ping(server, timeout))

  def pin_mode(server, pin, mode, timeout \\ @default_timeout),
    do: map_err(AVR.pin_mode(server, pin, mode, timeout))

  def gpio_write(server, pin, val, timeout \\ @default_timeout),
    do: map_err(AVR.gpio_write(server, pin, val, timeout))

  defdelegate gpio_pulse(server, pin, val), to: AVR

  def gpio_read(server, pin, timeout \\ @default_timeout),
    do: map_err(AVR.gpio_read(server, pin, timeout))

  def adc_read(server, channel, timeout \\ @default_timeout),
    do: map_err(AVR.adc_read(server, channel, timeout))

  def pwm_write(server, pin, duty, timeout \\ @default_timeout),
    do: map_err(AVR.pwm_write(server, pin, duty, timeout))

  def request(server, service_id, op_id, payload \\ <<>>, timeout \\ @default_timeout),
    do: map_err(Client.request(server, service_id, op_id, payload, timeout))

  @doc "Simulator-only: returns internal endpoint memory size, byte/frame counters, and last op/pin."
  @spec sim_stats(GenServer.server(), timeout()) :: {:ok, map()} | {:error, term()}
  def sim_stats(server, timeout \\ @default_timeout) do
    case request(server, @service_sim, @sim_op_stats, <<>>, timeout) do
      {:ok,
       <<ep_bytes::16-little, rx_bytes::32-little, tx_bytes::32-little, rx_frames::16-little,
         tx_frames::16-little, last_op::8, last_pin::8>>} ->
        {:ok,
         %{
           ep_bytes: ep_bytes,
           rx_bytes: rx_bytes,
           tx_bytes: tx_bytes,
           rx_frames: rx_frames,
           tx_frames: tx_frames,
           last_op: last_op,
           last_pin: last_pin
         }}

      {:ok, other} ->
        {:error, {:unexpected_reply, other}}

      err ->
        err
    end
  end

  @doc "Simulator-only: returns pinMode and PWM duty for pins D9..D13."
  @spec sim_pins(GenServer.server(), timeout()) :: {:ok, map()} | {:error, term()}
  def sim_pins(server, timeout \\ @default_timeout) do
    case request(server, @service_sim, @sim_op_pins, <<>>, timeout) do
      {:ok, <<bin::binary-size(10)>>} ->
        pins =
          for {pin, idx} <- Enum.with_index(9..13), into: %{} do
            <<mode::8, pwm::8>> = binary_part(bin, idx * 2, 2)

            mode_label =
              case mode do
                0 -> "INPUT"
                1 -> "OUTPUT"
                2 -> "PULLUP"
                _ -> "UNKNOWN"
              end

            {Integer.to_string(pin), %{mode: mode_label, pwm: pwm}}
          end

        {:ok, pins}

      {:ok, other} ->
        {:error, {:unexpected_reply, other}}

      err ->
        err
    end
  end

  @doc "Simulator-only: injects a 10-bit ADC value (0..1023) into channel `ch`."
  @spec sim_adc_set(GenServer.server(), non_neg_integer(), non_neg_integer(), timeout()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def sim_adc_set(server, ch, raw, timeout \\ @default_timeout) when raw in 0..1023 do
    case request(server, @service_sim, @sim_op_adc_set, <<ch::8, raw::16-little>>, timeout) do
      {:ok, <<^ch::8, val::16-little>>} -> {:ok, val}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  defp map_err({:error, {:remote_error, code}}), do: {:error, {:avr_error, code}}
  defp map_err(other), do: other
end
