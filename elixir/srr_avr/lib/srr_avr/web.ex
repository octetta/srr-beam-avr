defmodule SrrAvr.Web do
  @moduledoc """
  Minimal zero-dependency OTP `:gen_tcp` HTTP server + single-page HTML/JS UI
  for controlling and inspecting the AVR Arduino (`SrrAvr.Client`) live.
  """

  use GenServer
  require Logger
  alias SrrAvr.Client

  defstruct [:listen_socket, :port, :client, :acceptor]

  def start_link(opts \\ []) do
    {gen_opts, init_opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  def port(server), do: GenServer.call(server, :port)

  @impl true
  def init(opts) do
    port = Keyword.get(opts, :port, 4000)
    client = Keyword.get(opts, :client, SrrAvr.Client)

    case :gen_tcp.listen(port, [:binary, packet: :raw, active: false, reuseaddr: true]) do
      {:ok, listen_socket} ->
        {:ok, actual_port} = :inet.port(listen_socket)
        parent = self()
        acceptor = spawn_link(fn -> accept_loop(listen_socket, client, parent) end)

        Logger.info("SrrAvr.Web listening on http://localhost:#{actual_port}")

        {:ok,
         %__MODULE__{
           listen_socket: listen_socket,
           port: actual_port,
           client: client,
           acceptor: acceptor
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}

  @impl true
  def terminate(_reason, %{listen_socket: sock}) when is_port(sock) do
    :gen_tcp.close(sock)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # ---------------------------------------------------------------------------
  # TCP Accept & Minimal HTTP/1.1 Parser
  # ---------------------------------------------------------------------------

  defp accept_loop(listen_socket, client, parent) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, sock} ->
        spawn(fn -> serve_connection(sock, client) end)
        accept_loop(listen_socket, client, parent)

      {:error, :closed} ->
        :ok

      {:error, _reason} ->
        accept_loop(listen_socket, client, parent)
    end
  end

  defp serve_connection(sock, client) do
    case read_http_request(sock, <<>>) do
      {:ok, method, path, query} ->
        {status, content_type, body} = route(method, path, query, client)
        send_response(sock, status, content_type, body)

      :error ->
        :ok
    end

    :gen_tcp.close(sock)
  end

  defp read_http_request(sock, acc) do
    case :gen_tcp.recv(sock, 0, 2_000) do
      {:ok, chunk} ->
        buf = acc <> chunk

        case :binary.split(buf, "\r\n\r\n") do
          [head, _rest] ->
            [request_line | _headers] = String.split(head, "\r\n")

            case String.split(request_line, " ") do
              [method, target | _] ->
                {path, query} = parse_target(target)
                {:ok, method, path, query}

              _ ->
                :error
            end

          [_incomplete] when byte_size(buf) < 8_192 ->
            read_http_request(sock, buf)

          _ ->
            :error
        end

      {:error, _} ->
        :error
    end
  end

  defp parse_target(target) do
    case String.split(target, "?", parts: 2) do
      [path, qs] -> {path, URI.decode_query(qs)}
      [path] -> {path, %{}}
    end
  end

  defp send_response(sock, status, content_type, body) do
    reason =
      case status do
        200 -> "OK"
        400 -> "Bad Request"
        404 -> "Not Found"
        500 -> "Internal Server Error"
      end

    headers =
      "HTTP/1.1 #{status} #{reason}\r\n" <>
        "Content-Type: #{content_type}; charset=utf-8\r\n" <>
        "Content-Length: #{byte_size(body)}\r\n" <>
        "Connection: close\r\n" <>
        "Cache-Control: no-store\r\n\r\n"

    :gen_tcp.send(sock, headers <> body)
  end

  # ---------------------------------------------------------------------------
  # Routes
  # ---------------------------------------------------------------------------

  defp route("GET", "/", _q, _client) do
    {200, "text/html", html_page()}
  end

  defp route("GET", "/api/status", _q, client) do
    info = Client.info(client)
    pong = case Client.ping(client) do
      {:ok, p} -> p
      err -> inspect(err)
    end

    pins =
      for pin <- [9, 10, 11, 12, 13], into: %{} do
        val = case Client.gpio_read(client, pin) do
          {:ok, v} -> v
          _ -> 0
        end
        {Integer.to_string(pin), val}
      end

    adc =
      for ch <- 0..3 do
        case Client.adc_read(client, ch) do
          {:ok, v} -> v
          _ -> 0
        end
      end

    sim =
      with {:ok, stats} <- Client.sim_stats(client),
           {:ok, sim_pins} <- Client.sim_pins(client) do
        Map.put(stats, :pins, sim_pins)
      else
        _ -> nil
      end

    json(200, %{ok: true, client: info, pong: pong, pins: pins, adc: adc, sim: sim})
  end

  defp route("POST", "/api/sim/adc", q, client) do
    with {:ok, ch} <- parse_int(q["ch"], 0..7),
         {:ok, raw} <- parse_int(q["raw"], 0..1023),
         {:ok, val} <- Client.sim_adc_set(client, ch, raw) do
      json(200, %{ok: true, ch: ch, raw: val})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pin_mode", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, mode} <- parse_mode(q["mode"]),
         :ok <- Client.pin_mode(client, pin, mode) do
      json(200, %{ok: true, pin: pin, mode: mode})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/gpio", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, val} <- parse_int(q["val"], 0..1),
         :ok <- Client.gpio_write(client, pin, val) do
      json(200, %{ok: true, pin: pin, val: val})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pulse", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, val} <- parse_int(q["val"], 0..1),
         :ok <- Client.gpio_pulse(client, pin, val) do
      json(200, %{ok: true, pulse: true, pin: pin, val: val})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pwm", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, duty} <- parse_int(q["duty"], 0..255),
         :ok <- Client.pwm_write(client, pin, duty) do
      json(200, %{ok: true, pin: pin, duty: duty})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/crash", _q, client) do
    case GenServer.whereis(client) do
      pid when is_pid(pid) ->
        Process.exit(pid, :kill)
        json(200, %{ok: true, killed: inspect(pid)})

      nil ->
        json(400, %{ok: false, error: "client not registered"})
    end
  end

  defp route(_method, _path, _q, _client) do
    json(404, %{ok: false, error: "not_found"})
  end

  defp json(status, term) do
    {status, "application/json", JSON.encode!(term)}
  end

  defp parse_int(nil, _range), do: {:error, :missing_param}

  defp parse_int(str, range) do
    case Integer.parse(str) do
      {n, ""} ->
        if n in range, do: {:ok, n}, else: {:error, :out_of_range}

      _ ->
        {:error, :invalid_int}
    end
  end

  defp parse_mode("input"), do: {:ok, :input}
  defp parse_mode("output"), do: {:ok, :output}
  defp parse_mode("input_pullup"), do: {:ok, :input_pullup}
  defp parse_mode(_), do: {:error, :invalid_mode}

  # ---------------------------------------------------------------------------
  # Self-Contained HTML / CSS / JS UI (Zero Build Step)
  # ---------------------------------------------------------------------------

  defp html_page do
    """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>srr-beam-avr — Elixir + AVR Tiny Control</title>
      <style>
        :root { color-scheme: dark; --bg: #0f1117; --card: #181b24; --border: #2a3040; --fg: #e6edf3; --muted: #8b949e; --accent: #a371f7; --ok: #3fb950; --warn: #f85149; }
        body { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--bg); color: var(--fg); max-width: 780px; margin: 24px auto; padding: 0 16px; }
        h1 { font-size: 1.25rem; margin: 0 0 6px; }
        .sub { color: var(--muted); font-size: 0.85rem; margin-bottom: 18px; }
        .card { background: var(--card); border: 1px solid var(--border); border-radius: 8px; padding: 14px 16px; margin-bottom: 14px; }
        .row { display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap; }
        button { background: #212634; color: var(--fg); border: 1px solid var(--border); border-radius: 6px; padding: 6px 12px; font-family: inherit; cursor: pointer; }
        button:hover { border-color: var(--accent); }
        button.on { background: #1f4d2b; border-color: var(--ok); }
        button.danger { border-color: var(--warn); color: #ff9492; }
        .pill { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 0.8rem; border: 1px solid var(--border); }
        .pill.ok { border-color: var(--ok); color: var(--ok); }
        .adc-row { display: grid; grid-template-columns: 48px 1fr 56px; align-items: center; gap: 10px; margin: 6px 0; }
        .bar-wrap { background: #0b0d12; border: 1px solid var(--border); height: 12px; border-radius: 6px; overflow: hidden; }
        .bar { background: var(--accent); height: 100%; width: 0%; transition: width 120ms linear; }
        input[type=range] { width: 220px; accent-color: var(--accent); }
        pre { margin: 0; font-size: 0.8rem; color: var(--muted); max-height: 110px; overflow: auto; }
      </style>
    </head>
    <body>
      <h1>srr-beam-avr <span class="pill ok" id="pong">connecting...</span></h1>
      <div class="sub">Elixir/OTP :gen_tcp UI &harr; SRR Wire v1 (COBS + CRC-16) &harr; AVR srr_tiny</div>

      <div class="card row">
        <div>
          <div>Client PID: <strong id="pid">-</strong></div>
          <div class="sub" style="margin:4px 0 0">Transport: <span id="transport">-</span></div>
        </div>
        <button class="danger" onclick="crashClient()">Kill Client (Test OTP Supervisor)</button>
      </div>

      <div class="card">
        <div class="row" style="margin-bottom:8px"><strong>GPIO Digital Pins (D9..D13)</strong><span class="sub" style="margin:0">Click to toggle / Pulse D13</span></div>
        <div class="row" id="pins"></div>
      </div>

      <div class="card">
        <div class="row">
          <strong>PWM (Pin D9 analogWrite)</strong>
          <div>
            <input type="range" id="pwm" min="0" max="255" value="0" oninput="setPwm(9, this.value)" />
            <span id="pwm-val">0</span>
          </div>
        </div>
      </div>

      <div class="card">
        <div class="row">
          <strong>ADC Channels (A0..A3, 10-bit 0..1023)</strong>
          <div id="sim-adc-ctrl" style="display:none">
            <span class="sub">Sim A0:</span>
            <input type="range" id="sim-a0" min="0" max="1023" value="512" oninput="setSimAdc(0, this.value)" />
          </div>
        </div>
        <div id="adc"></div>
      </div>

      <div class="card" id="sim-card" style="display:none">
        <div class="row" style="margin-bottom:8px">
          <strong>AVR Simulator Internals (service_id=2)</strong>
          <span class="pill" id="sim-ram">-</span>
        </div>
        <div class="sub" style="margin:0 0 8px" id="sim-counters">-</div>
        <div class="row" id="sim-pins"></div>
      </div>

      <div class="card">
        <pre id="log">Ready.</pre>
      </div>

      <script>
        const logEl = document.getElementById('log');
        function log(msg) { logEl.textContent = msg + '\\n' + logEl.textContent.split('\\n').slice(0, 6).join('\\n'); }

        async function post(url) {
          const res = await fetch(url, { method: 'POST' });
          const data = await res.json();
          log('POST ' + url + ' -> ' + JSON.stringify(data));
          refresh();
        }

        async function setPwm(pin, duty) {
          document.getElementById('pwm-val').textContent = duty;
          await post(`/api/pwm?pin=${pin}&duty=${duty}`);
        }

        async function setSimAdc(ch, raw) {
          await post(`/api/sim/adc?ch=${ch}&raw=${raw}`);
        }

        async function crashClient() {
          await post('/api/crash');
          setTimeout(refresh, 150);
        }

        async function refresh() {
          try {
            const res = await fetch('/api/status');
            const d = await res.json();
            document.getElementById('pong').textContent = d.pong || 'ERR';
            document.getElementById('pid').textContent = d.client.pid;
            document.getElementById('transport').textContent = d.client.transport;

            const pinsEl = document.getElementById('pins');
            pinsEl.innerHTML = '';
            Object.keys(d.pins).sort((a,b) => Number(a)-Number(b)).forEach(pin => {
              const v = d.pins[pin];
              const b = document.createElement('button');
              b.className = v ? 'on' : '';
              b.textContent = `D${pin}: ${v ? 'HIGH' : 'LOW'}`;
              b.onclick = () => post(`/api/gpio?pin=${pin}&val=${v ? 0 : 1}`);
              pinsEl.appendChild(b);
            });

            const pulseBtn = document.createElement('button');
            pulseBtn.textContent = 'Pulse D13=1';
            pulseBtn.onclick = () => post('/api/pulse?pin=13&val=1');
            pinsEl.appendChild(pulseBtn);

            const adcEl = document.getElementById('adc');
            adcEl.innerHTML = '';
            d.adc.forEach((val, idx) => {
              const pct = Math.round((val / 1023) * 100);
              const row = document.createElement('div');
              row.className = 'adc-row';
              row.innerHTML = `<span>A${idx}</span><div class="bar-wrap"><div class="bar" style="width:${pct}%"></div></div><span>${val}</span>`;
              adcEl.appendChild(row);
            });

            const simCard = document.getElementById('sim-card');
            const simAdcCtrl = document.getElementById('sim-adc-ctrl');
            if (d.sim) {
              simCard.style.display = 'block';
              simAdcCtrl.style.display = 'block';
              document.getElementById('sim-ram').textContent = `endpoint: ${d.sim.ep_bytes} B`;
              document.getElementById('sim-counters').textContent =
                `rx_bytes=${d.sim.rx_bytes}  rx_frames=${d.sim.rx_frames}  tx_frames=${d.sim.tx_frames}  last_op=0x${d.sim.last_op.toString(16).padStart(2,'0')}  last_pin=${d.sim.last_pin}`;
              const simPinsEl = document.getElementById('sim-pins');
              simPinsEl.innerHTML = '';
              Object.keys(d.sim.pins).sort((a,b) => Number(a)-Number(b)).forEach(pin => {
                const p = d.sim.pins[pin];
                const span = document.createElement('span');
                span.className = 'pill';
                span.textContent = `D${pin}: ${p.mode} pwm=${p.pwm}`;
                simPinsEl.appendChild(span);
              });
            } else {
              simCard.style.display = 'none';
              simAdcCtrl.style.display = 'none';
            }
          } catch (e) {
            document.getElementById('pong').textContent = 'OFFLINE';
          }
        }

        refresh();
        setInterval(refresh, 1000);
      </script>
    </body>
    </html>
    """
  end
end
