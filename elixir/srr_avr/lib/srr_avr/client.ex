defmodule SrrAvr.Client do
  @moduledoc """
  AVR Arduino I/O client built on top of `SRR.Client` and `SRR.Wire` (`srr_wire`).

  Exposes typed helpers for the AVR `io_service` (`ping`, `pin_mode`,
  `gpio_write`, `gpio_pulse`, `gpio_read`, `adc_read`, `pwm_write`) and host
  simulator (`sim_stats`, `sim_pins`, `sim_adc_set`), while recording `last_wire/1`
  TX/RX metadata for the `SrrAvr.Web` live wire inspector.
  """

  use GenServer
  import Bitwise
  alias SRR.Wire

  @service_io 1
  @op_ping 0x01
  @op_pin_mode 0x02
  @op_gpio_write 0x03
  @op_gpio_read 0x04
  @op_adc_read 0x05
  @op_pwm_write 0x06

  @service_sim 2
  @sim_op_stats 0x01
  @sim_op_pins 0x02
  @sim_op_adc_set 0x03

  @default_timeout 2_000

  defstruct [
    :srr,
    profile: :full,
    session_id: 1,
    next_tid: 1,
    last_tx: nil,
    last_rx: nil
  ]

  # ---------------------------------------------------------------------------
  # Public API
  # ---------------------------------------------------------------------------

  def start_link(opts \\ []) do
    {gen_opts, init_opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  def stop(server), do: GenServer.stop(server)

  @spec info(GenServer.server()) :: map()
  def info(server), do: GenServer.call(server, :info)

  @spec last_wire(GenServer.server()) :: map()
  def last_wire(server), do: GenServer.call(server, :last_wire)

  @spec set_profile(GenServer.server(), :full | :compact) :: :ok
  def set_profile(server, profile) when profile in [:full, :compact] do
    GenServer.call(server, {:set_profile, profile})
  end

  @spec ping(GenServer.server(), timeout()) :: {:ok, binary()} | {:error, term()}
  def ping(server, timeout \\ @default_timeout) do
    request(server, @service_io, @op_ping, <<>>, timeout)
  end

  @spec pin_mode(
          GenServer.server(),
          non_neg_integer(),
          :input | :output | :input_pullup,
          timeout()
        ) ::
          :ok | {:error, term()}
  def pin_mode(server, pin, mode, timeout \\ @default_timeout) do
    mode_byte =
      case mode do
        :input -> 0
        :output -> 1
        :input_pullup -> 2
      end

    case request(server, @service_io, @op_pin_mode, <<pin::8, mode_byte::8>>, timeout) do
      {:ok, <<^pin::8, ^mode_byte::8>>} -> :ok
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  @spec gpio_write(GenServer.server(), non_neg_integer(), 0 | 1 | boolean(), timeout()) ::
          :ok | {:error, term()}
  def gpio_write(server, pin, val, timeout \\ @default_timeout) do
    v = normalize_bit(val)

    case request(server, @service_io, @op_gpio_write, <<pin::8, v::8>>, timeout) do
      {:ok, <<^pin::8, ^v::8>>} -> :ok
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  @doc "Fire-and-forget SRR_WIRE_PULSE to set a GPIO pin with no reply frame."
  @spec gpio_pulse(GenServer.server(), non_neg_integer(), 0 | 1 | boolean()) :: :ok
  def gpio_pulse(server, pin, val) do
    v = normalize_bit(val)
    GenServer.cast(server, {:pulse, @service_io, @op_gpio_write, <<pin::8, v::8>>})
  end

  @spec gpio_read(GenServer.server(), non_neg_integer(), timeout()) ::
          {:ok, 0 | 1} | {:error, term()}
  def gpio_read(server, pin, timeout \\ @default_timeout) do
    case request(server, @service_io, @op_gpio_read, <<pin::8>>, timeout) do
      {:ok, <<^pin::8, v::8>>} -> {:ok, v}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  @spec adc_read(GenServer.server(), non_neg_integer(), timeout()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def adc_read(server, channel, timeout \\ @default_timeout) do
    case request(server, @service_io, @op_adc_read, <<channel::8>>, timeout) do
      {:ok, <<^channel::8, raw::16-little>>} -> {:ok, raw}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  @spec pwm_write(GenServer.server(), non_neg_integer(), non_neg_integer(), timeout()) ::
          :ok | {:error, term()}
  def pwm_write(server, pin, duty, timeout \\ @default_timeout) when duty in 0..255 do
    case request(server, @service_io, @op_pwm_write, <<pin::8, duty::8>>, timeout) do
      {:ok, <<^pin::8, ^duty::8>>} -> :ok
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      err -> err
    end
  end

  @spec request(GenServer.server(), non_neg_integer(), non_neg_integer(), binary(), timeout()) ::
          {:ok, binary()} | {:error, term()}
  def request(server, service_id, op_id, payload \\ <<>>, timeout \\ @default_timeout) do
    GenServer.call(server, {:request, service_id, op_id, payload, timeout}, timeout + 500)
  end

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

  # ---------------------------------------------------------------------------
  # GenServer Callbacks
  # ---------------------------------------------------------------------------

  @impl true
  def init(opts) do
    transport =
      Keyword.get(opts, :transport, {:sim, Path.expand("../../../build/avr_sim", __DIR__)})

    profile = Keyword.get(opts, :profile, :full)
    session_id = Keyword.get(opts, :session_id, 1)
    notify = Keyword.get(opts, :notify)

    case SRR.Client.start_link(
           transport: transport,
           profile: profile,
           session_id: session_id,
           notify: notify,
           dtr_wait: true
         ) do
      {:ok, srr} ->
        {:ok, %__MODULE__{srr: srr, profile: profile, session_id: session_id}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:info, _from, state) do
    info = SRR.Client.info(state.srr)
    {:reply, %{info | pid: inspect(self())}, state}
  end

  def handle_call(:last_wire, _from, state) do
    {:reply, %{tx: state.last_tx, rx: state.last_rx}, state}
  end

  def handle_call({:set_profile, profile}, _from, state) do
    :ok = SRR.Client.set_profile(state.srr, profile)
    {:reply, :ok, %{state | profile: profile}}
  end

  @impl true
  def handle_call({:request, service_id, op_id, payload, timeout}, _from, state) do
    tid = state.next_tid
    tx_tid = if(state.profile == :compact, do: tid &&& 0xFF, else: tid)

    tx_frame =
      Wire.encode_frame(:request, service_id, op_id, tid, payload,
        profile: state.profile,
        session_id: state.session_id
      )

    tx_meta = wire_meta(state.profile, :request, service_id, op_id, tx_tid, payload, tx_frame)

    case SRR.Client.request(state.srr, service_id, op_id, payload, timeout) do
      {:ok, reply_payload} ->
        rx_frame =
          Wire.encode_frame(:reply, service_id, op_id, tid, reply_payload,
            profile: state.profile,
            session_id: state.session_id
          )

        rx_meta =
          wire_meta(state.profile, :reply, service_id, op_id, tx_tid, reply_payload, rx_frame)

        {:reply, {:ok, reply_payload},
         %{state | next_tid: tid + 1, last_tx: tx_meta, last_rx: rx_meta}}

      {:error, {:remote_error, flags}} ->
        rx_frame =
          Wire.encode_frame(:error, service_id, op_id, tid, <<>>,
            profile: state.profile,
            flags: flags,
            session_id: state.session_id
          )

        rx_meta =
          wire_meta(state.profile, :error, service_id, op_id, tx_tid, <<flags::8>>, rx_frame)

        {:reply, {:error, {:avr_error, flags}},
         %{state | next_tid: tid + 1, last_tx: tx_meta, last_rx: rx_meta}}

      {:error, _reason} = err ->
        {:reply, err, %{state | next_tid: tid + 1, last_tx: tx_meta, last_rx: nil}}
    end
  end

  @impl true
  def handle_cast({:pulse, service_id, op_id, payload}, state) do
    :ok = SRR.Client.pulse(state.srr, service_id, op_id, payload)

    tx_frame =
      Wire.encode_frame(:pulse, service_id, op_id, 0, payload,
        profile: state.profile,
        session_id: state.session_id
      )

    tx_meta = wire_meta(state.profile, :pulse, service_id, op_id, 0, payload, tx_frame)
    {:noreply, %{state | last_tx: tx_meta, last_rx: nil}}
  end

  @impl true
  def terminate(_reason, %{srr: srr}) when is_pid(srr) do
    if Process.alive?(srr), do: SRR.Client.stop(srr)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp wire_meta(profile, type, svc, op, tid, payload, frame) do
    meta = %{
      profile: profile,
      type: type,
      svc: svc,
      op: op,
      tid: tid,
      payload_hex: Base.encode16(payload, case: :lower),
      bytes: byte_size(frame)
    }

    if type in [:request, :pulse] do
      Map.put(meta, :wire_hex, Base.encode16(frame, case: :lower))
    else
      meta
    end
  end

  defp normalize_bit(true), do: 1
  defp normalize_bit(false), do: 0
  defp normalize_bit(0), do: 0
  defp normalize_bit(n) when is_integer(n), do: 1
end
