defmodule SrrAvr.Client do
  @moduledoc """
  GenServer client for the AVR Arduino SRR Tiny GPIO / ADC / PWM server.

  Speaks SRR Wire v1 (32B header + CRC-16-CCITT + COBS + 0x00) over a BEAM Port,
  talking either to the POSIX simulator (`{:sim, path}`) or a serial device
  (`{:serial, "/dev/ttyACM0", 115_200}` via `socat`).
  """

  use GenServer
  import Bitwise
  require Logger
  alias SrrAvr.Wire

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
    :port,
    :transport,
    :notify,
    profile: :full,
    session_id: 1,
    next_tid: 1,
    rx_buf: <<>>,
    pending: %{},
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

  @spec pin_mode(GenServer.server(), non_neg_integer(), :input | :output | :input_pullup, timeout()) ::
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
            mode_label = case mode do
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
    transport = Keyword.get(opts, :transport, {:sim, Path.expand("../../../build/avr_sim", __DIR__)})
    profile = Keyword.get(opts, :profile, :full)
    session_id = Keyword.get(opts, :session_id, 1)
    notify = Keyword.get(opts, :notify)

    case open_port(transport) do
      {:ok, port} ->
        rx_buf =
          case transport do
            {:serial, _, _} -> wait_for_serial_ready(port, profile, session_id)
            _ -> <<>>
          end

        {:ok,
         %__MODULE__{
           port: port,
           transport: transport,
           profile: profile,
           session_id: session_id,
           notify: notify,
           rx_buf: rx_buf
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:info, _from, state) do
    {:reply,
     %{
       pid: inspect(self()),
       transport: inspect(state.transport),
       profile: state.profile,
       session_id: state.session_id
     }, state}
  end

  def handle_call(:last_wire, _from, state) do
    {:reply, %{tx: state.last_tx, rx: state.last_rx}, state}
  end

  def handle_call({:set_profile, profile}, _from, state) do
    {:reply, :ok, %{state | profile: profile}}
  end

  @impl true
  def handle_call({:request, service_id, op_id, payload, timeout}, from, state) do
    tid = state.next_tid
    key = pending_key(state.profile, tid)

    if state.profile == :compact and (map_size(state.pending) >= 128 or Map.has_key?(state.pending, key)) do
      {:reply, {:error, :window_full}, state}
    else
      frame =
        Wire.encode_frame(:request, service_id, op_id, tid, payload,
          profile: state.profile,
          session_id: state.session_id
        )

      Port.command(state.port, frame)

      tx_meta = %{
        profile: state.profile,
        type: :request,
        svc: service_id,
        op: op_id,
        tid: if(state.profile == :compact, do: key, else: tid),
        payload_hex: Base.encode16(payload, case: :lower),
        bytes: byte_size(frame),
        wire_hex: Base.encode16(frame, case: :lower)
      }

      timer_ref = Process.send_after(self(), {:req_timeout, key}, timeout)
      pending = Map.put(state.pending, key, {from, timer_ref})
      {:noreply, %{state | next_tid: tid + 1, pending: pending, last_tx: tx_meta, last_rx: nil}}
    end
  end

  @impl true
  def handle_cast({:pulse, service_id, op_id, payload}, state) do
    frame =
      Wire.encode_frame(:pulse, service_id, op_id, 0, payload,
        profile: state.profile,
        session_id: state.session_id
      )

    Port.command(state.port, frame)

    tx_meta = %{
      profile: state.profile,
      type: :pulse,
      svc: service_id,
      op: op_id,
      tid: 0,
      payload_hex: Base.encode16(payload, case: :lower),
      bytes: byte_size(frame),
      wire_hex: Base.encode16(frame, case: :lower)
    }

    {:noreply, %{state | last_tx: tx_meta, last_rx: nil}}
  end

  @impl true
  def handle_info({port, {:data, chunk}}, %{port: port} = state) do
    {packets, rest} = split_cobs_packets(state.rx_buf <> chunk)
    new_state = Enum.reduce(packets, %{state | rx_buf: rest}, &dispatch_packet/2)
    {:noreply, new_state}
  end

  def handle_info({:req_timeout, tid}, state) do
    case Map.pop(state.pending, tid) do
      {{from, _timer}, pending} ->
        GenServer.reply(from, {:error, :timeout})
        {:noreply, %{state | pending: pending}}

      {nil, _pending} ->
        {:noreply, state}
    end
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    for {_tid, {from, timer}} <- state.pending do
      Process.cancel_timer(timer)
      GenServer.reply(from, {:error, {:port_exited, status}})
    end

    {:stop, {:port_exited, status}, %{state | pending: %{}}}
  end

  @impl true
  def terminate(_reason, %{port: port}) when is_port(port) do
    if Port.info(port) != nil do
      Port.close(port)
    end

    :ok
  end

  def terminate(_reason, _state), do: :ok

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp open_port({:sim, path}) do
    if File.exists?(path) do
      port = Port.open({:spawn_executable, path}, [:binary, :exit_status, :use_stdio])
      {:ok, port}
    else
      {:error, {:sim_not_found, path}}
    end
  end

  defp open_port({:serial, device, baud}) do
    case System.find_executable("socat") do
      nil ->
        {:error, :socat_not_found}

      socat ->
        args = ["STDIO", "FILE:#{device},b#{baud},raw,echo=0"]
        port = Port.open({:spawn_executable, socat}, [:binary, :exit_status, :use_stdio, args: args])
        {:ok, port}
    end
  end

  # Arduino Uno/Nano resets on DTR when the serial port opens (~1.5-2s bootloader).
  # Retry PING until PONG arrives (up to ~3s) so callers don't hit an initial timeout.
  defp wait_for_serial_ready(port, profile, session_id) do
    do_wait_serial(port, profile, session_id, <<>>, 12)
  end

  defp do_wait_serial(_port, _profile, _session_id, _buf, 0), do: <<>>

  defp do_wait_serial(port, profile, session_id, buf, attempts_left) do
    ping = Wire.encode_frame(:request, @service_io, @op_ping, 0, <<>>, profile: profile, session_id: session_id)
    Port.command(port, ping)

    receive do
      {^port, {:data, chunk}} ->
        {packets, rest} = split_cobs_packets(buf <> chunk)

        pong? =
          Enum.any?(packets, fn pkt ->
            case Wire.decode_frame(pkt) do
              {:ok, %{type: :reply, payload: "PONG"}} -> true
              _ -> false
            end
          end)

        if pong?, do: rest, else: do_wait_serial(port, profile, session_id, rest, attempts_left - 1)
    after
      250 ->
        do_wait_serial(port, profile, session_id, buf, attempts_left - 1)
    end
  end

  defp split_cobs_packets(buf) do
    case :binary.split(buf, <<0>>) do
      [packet, rest] ->
        {more, final_rest} = split_cobs_packets(rest)
        packets = if packet == <<>>, do: more, else: [packet | more]
        {packets, final_rest}

      [incomplete] ->
        {[], incomplete}
    end
  end

  defp pending_key(:compact, tid), do: tid &&& 0xFF
  defp pending_key(:full, tid), do: tid

  defp dispatch_packet(packet, state) do
    case Wire.decode_frame(packet) do
      {:ok, %{type: :reply, trans_id: tid, payload: payload} = frame} ->
        rx_meta = %{
          profile: frame.profile,
          type: :reply,
          svc: frame.service_id,
          op: frame.operation_id,
          tid: tid,
          payload_hex: Base.encode16(payload, case: :lower),
          bytes: byte_size(packet) + 1
        }

        key = pending_key(frame.profile, tid)
        case Map.pop(state.pending, key) do
          {{from, timer}, pending} ->
            Process.cancel_timer(timer)
            GenServer.reply(from, {:ok, payload})
            %{state | pending: pending, last_rx: rx_meta}

          {nil, _} ->
            %{state | last_rx: rx_meta}
        end

      {:ok, %{type: :error, trans_id: tid, flags: flags} = frame} ->
        rx_meta = %{
          profile: frame.profile,
          type: :error,
          svc: frame.service_id,
          op: frame.operation_id,
          tid: tid,
          payload_hex: Base.encode16(<<flags::8>>, case: :lower),
          bytes: byte_size(packet) + 1
        }

        key = pending_key(frame.profile, tid)
        case Map.pop(state.pending, key) do
          {{from, timer}, pending} ->
            Process.cancel_timer(timer)
            GenServer.reply(from, {:error, {:avr_error, flags}})
            %{state | pending: pending, last_rx: rx_meta}

          {nil, _} ->
            %{state | last_rx: rx_meta}
        end

      {:ok, %{type: :pulse} = frame} ->
        if is_pid(state.notify), do: send(state.notify, {:srr_pulse, frame})
        state

      {:ok, _other} ->
        state

      {:error, reason} ->
        Logger.warning("SRR wire decode error: #{inspect(reason)}")
        state
    end
  end

  defp normalize_bit(true), do: 1
  defp normalize_bit(false), do: 0
  defp normalize_bit(0), do: 0
  defp normalize_bit(n) when is_integer(n), do: 1
end
