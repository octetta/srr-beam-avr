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

  defp route("GET", "/slides", _q, _client) do
    serve_slide_file("index.html")
  end

  defp route("GET", "/slides/" <> rel, _q, _client) do
    target = if rel == "", do: "index.html", else: rel
    serve_slide_file(target)
  end

  defp route("GET", "/api/status", _q, client) do
    info = Client.info(client)

    pong =
      case Client.ping(client) do
        {:ok, p} -> p
        err -> inspect(err)
      end

    pins =
      for pin <- [9, 10, 11, 12, 13], into: %{} do
        val =
          case Client.gpio_read(client, pin) do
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

  defp route("GET", "/api/code", _q, _client) do
    root = Path.expand("../../../..", __DIR__)

    sources = [
      {"ino", "Arduino Sketch", "firmware/srr_avr_io/srr_avr_io.ino", "c"},
      {"io_c", "C I/O Service", "firmware/srr_avr_io/src/io_service.c", "c"},
      {"hal_cpp", "AVR HAL", "firmware/srr_avr_io/src/hal_avr.cpp", "c"},
      {"tiny_c", "srr_tiny.c", "firmware/srr_avr_io/src/srr/srr_tiny.c", "c"},
      {"wire_c", "srr_wire.c", "firmware/srr_avr_io/src/srr/srr_wire.c", "c"},
      {"wire_ex", "SRR.Wire", "elixir/srr_avr/deps/srr_wire/lib/srr/wire.ex", "ex"},
      {"client_ex", "Elixir Client", "elixir/srr_avr/lib/srr_avr/client.ex", "ex"},
      {"sup_ex", "OTP Supervisor", "elixir/srr_avr/lib/srr_avr/supervisor.ex", "ex"},
      {"web_ex", "Web Server", "elixir/srr_avr/lib/srr_avr/web.ex", "ex"}
    ]

    files =
      for {id, label, rel_path, lang} <- sources do
        abs = Path.join(root, rel_path)
        content = File.read!(abs)
        lines = length(String.split(content, "\n"))

        %{
          id: id,
          label: label,
          path: rel_path,
          lang: lang,
          lines: lines,
          bytes: byte_size(content),
          code: content
        }
      end

    json(200, %{ok: true, files: files})
  end

  defp route("POST", "/api/sim/adc", q, client) do
    with {:ok, ch} <- parse_int(q["ch"], 0..7),
         {:ok, raw} <- parse_int(q["raw"], 0..1023),
         {:ok, val} <- Client.sim_adc_set(client, ch, raw) do
      json(200, %{ok: true, ch: ch, raw: val, wire: Client.last_wire(client)})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pin_mode", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, mode} <- parse_mode(q["mode"]),
         :ok <- Client.pin_mode(client, pin, mode) do
      json(200, %{ok: true, pin: pin, mode: mode, wire: Client.last_wire(client)})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/gpio", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, val} <- parse_int(q["val"], 0..1),
         :ok <- Client.gpio_write(client, pin, val) do
      json(200, %{ok: true, pin: pin, val: val, wire: Client.last_wire(client)})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pulse", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, val} <- parse_int(q["val"], 0..1),
         :ok <- Client.gpio_pulse(client, pin, val) do
      json(200, %{ok: true, pulse: true, pin: pin, val: val, wire: Client.last_wire(client)})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/pwm", q, client) do
    with {:ok, pin} <- parse_int(q["pin"], 0..31),
         {:ok, duty} <- parse_int(q["duty"], 0..255),
         :ok <- Client.pwm_write(client, pin, duty) do
      json(200, %{ok: true, pin: pin, duty: duty, wire: Client.last_wire(client)})
    else
      err -> json(400, %{ok: false, error: inspect(err)})
    end
  end

  defp route("POST", "/api/profile", q, client) do
    case q["profile"] do
      "full" ->
        :ok = Client.set_profile(client, :full)
        json(200, %{ok: true, profile: "full"})

      "compact" ->
        :ok = Client.set_profile(client, :compact)
        json(200, %{ok: true, profile: "compact"})

      _ ->
        json(400, %{ok: false, error: "invalid_profile"})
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

  defp serve_slide_file(rel) do
    if String.contains?(rel, "..") do
      {404, "text/plain", "not found"}
    else
      slides_root = Path.expand("../../../../slides", __DIR__)
      abs = Path.join(slides_root, rel)

      case File.read(abs) do
        {:ok, bin} -> {200, content_type_for(rel), bin}
        {:error, _} -> {404, "text/plain", "not found"}
      end
    end
  end

  defp content_type_for(path) do
    case Path.extname(path) do
      ".html" -> "text/html"
      ".css" -> "text/css"
      ".js" -> "application/javascript"
      _ -> "application/octet-stream"
    end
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
        :root { color-scheme: dark; --bg: #0f1117; --card: #181b24; --btn: #212634; --bar-bg: #0b0d12; --border: #2a3040; --fg: #e6edf3; --muted: #8b949e; --accent: #a371f7; --ok: #3fb950; --ok-bg: #1f4d2b; --warn: #f85149; --warn-fg: #ff9492; }
        :root.light { color-scheme: light; --bg: #f4f6f9; --card: #ffffff; --btn: #eef1f5; --bar-bg: #e6eaf0; --border: #cfd7e3; --fg: #1b222c; --muted: #57606a; --accent: #6f42c1; --ok: #1a7f37; --ok-bg: #dafbe1; --warn: #cf222e; --warn-fg: #cf222e; }
        * { box-sizing: border-box; }
        body { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; background: var(--bg); color: var(--fg); max-width: 1040px; margin: 12px auto; padding: 0 12px; }
        .topbar { display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap; margin-bottom: 10px; }
        h1 { font-size: 1.1rem; margin: 0; display: inline-flex; align-items: center; gap: 8px; }
        .sub { color: var(--muted); font-size: 0.78rem; }
        .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(340px, 1fr)); gap: 10px; }
        .card { background: var(--card); border: 1px solid var(--border); border-radius: 7px; padding: 10px 12px; }
        .full { grid-column: 1 / -1; }
        .row { display: flex; align-items: center; justify-content: space-between; gap: 6px; flex-wrap: wrap; }
        button { background: var(--btn); color: var(--fg); border: 1px solid var(--border); border-radius: 5px; padding: 4px 9px; font-family: inherit; font-size: 0.8rem; cursor: pointer; }
        button:hover { border-color: var(--accent); }
        button.on { background: var(--ok-bg); border-color: var(--ok); color: var(--ok); font-weight: 600; }
        button.danger { border-color: var(--warn); color: var(--warn-fg); }
        .pill { display: inline-block; padding: 2px 7px; border-radius: 999px; font-size: 0.74rem; border: 1px solid var(--border); }
        .pill.ok { border-color: var(--ok); color: var(--ok); }
        .adc-row { display: grid; grid-template-columns: 32px 1fr 44px; align-items: center; gap: 8px; margin: 4px 0; font-size: 0.8rem; }
        .bar-wrap { background: var(--bar-bg); border: 1px solid var(--border); height: 10px; border-radius: 5px; overflow: hidden; }
        .bar { background: var(--accent); height: 100%; width: 0%; transition: width 120ms linear; }
        input[type=range] { width: 170px; accent-color: var(--accent); vertical-align: middle; }
        pre { margin: 0; font-size: 0.75rem; color: var(--muted); max-height: 68px; overflow: auto; line-height: 1.35; }
        .tabs { display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 10px; }
        .tab.active { background: var(--accent); border-color: var(--accent); color: #ffffff; font-weight: 600; }
        .code-view { max-height: 68vh; overflow: auto; background: var(--bar-bg); border: 1px solid var(--border); border-radius: 6px; padding: 10px; font-size: 0.76rem; line-height: 1.45; color: var(--fg); white-space: pre; tab-size: 2; }
        .tok-kw { color: var(--accent); font-weight: 600; }
        .tok-str { color: var(--ok); }
        .tok-com { color: var(--muted); font-style: italic; }
        .tok-num { color: #d29922; }
        .wire-row { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; font-size: 0.76rem; margin: 3px 0; }
        .w-dir { font-weight: 700; width: 28px; }
        .w-hdr { border-color: #58a6ff; color: #79c0ff; }
        .w-type { border-color: var(--accent); color: var(--accent); }
        .w-pl { border-color: var(--ok); color: var(--ok); }
        :root.light .w-hdr { border-color: #0969da; color: #0969da; }
      </style>
    </head>
    <body>
      <div class="topbar">
        <div>
          <h1>srr-beam-avr <span class="pill ok" id="pong">connecting...</span></h1>
          <div class="sub">Elixir/OTP :gen_tcp &harr; SRR Wire v1 (COBS + CRC-16) &harr; AVR srr_tiny</div>
        </div>
        <div class="row">
          <a href="/slides/" target="_blank" rel="noopener"><button type="button">Slides</button></a>
          <button id="theme-btn" onclick="toggleTheme()">Light Mode</button>
          <button class="danger" onclick="crashClient()">Kill Client</button>
        </div>
      </div>

      <div class="tabs" id="tabs">
        <button class="tab active" data-tab="control" onclick="selectTab('control')">Live Control</button>
      </div>

      <div id="tab-control" class="grid">
        <div class="card full row">
          <div>
            PID: <strong id="pid">-</strong> &middot;
            Wire Profile: <button id="profile-btn" class="w-hdr" onclick="toggleProfile()">Full (32 B hdr)</button>
          </div>
          <div class="sub">Transport: <span id="transport">-</span></div>
          <div class="sub" style="flex-basis:100%">
            <strong>AVR I/O Service (<code>svc=1</code>):</strong>
            <code>0x01</code> PING &middot;
            <code>0x02</code> PIN_MODE(pin,mode) &middot;
            <code>0x03</code> GPIO_WRITE(pin,val) &middot;
            <code>0x04</code> GPIO_READ(pin) &middot;
            <code>0x05</code> ADC_READ(ch) &middot;
            <code>0x06</code> PWM_WRITE(pin,duty)
          </div>
        </div>

        <div class="card">
          <div class="row" style="margin-bottom:6px"><strong>GPIO (D9..D13)</strong><span class="sub">Toggle / Pulse</span></div>
          <div class="row" id="pins" style="justify-content:flex-start"></div>
          <div class="row" style="margin-top:10px; padding-top:8px; border-top:1px solid var(--border)">
            <strong>PWM D9</strong>
            <div>
              <input type="range" id="pwm" min="0" max="255" value="0" oninput="setPwm(9, this.value)" />
              <span id="pwm-val">0</span>
            </div>
          </div>
        </div>

        <div class="card">
          <div class="row" style="margin-bottom:4px">
            <strong>ADC (A0..A3)</strong>
            <div id="sim-adc-ctrl" style="display:none">
              <span class="sub">Sim A0:</span>
              <input type="range" id="sim-a0" min="0" max="1023" value="512" oninput="setSimAdc(0, this.value)" />
              <button id="wave-btn" onclick="toggleWave()">Sine A0</button>
            </div>
          </div>
          <div id="adc"></div>
        </div>

        <div class="card full" id="sim-card" style="display:none">
          <div class="row" style="margin-bottom:6px">
            <strong>AVR Simulator Internals (service_id=2)</strong>
            <span class="pill" id="sim-ram">-</span>
          </div>
          <div class="sub" style="margin-bottom:6px" id="sim-counters">-</div>
          <div class="row" id="sim-pins" style="justify-content:flex-start"></div>
        </div>

        <div class="card full">
          <div id="wire-vis">
            <div class="wire-row"><span class="w-dir">TX</span><span class="sub">Click a GPIO, Pulse, or PWM control to inspect the live SRR frame.</span></div>
          </div>
          <pre id="log" style="margin-top:4px"></pre>
        </div>
      </div>

      <div id="tab-code" class="card" style="display:none">
        <div class="row" style="margin-bottom:8px">
          <strong id="code-path">-</strong>
          <span class="pill" id="code-stats">-</span>
        </div>
        <div class="code-view" id="code-body"></div>
      </div>

      <script>
        function applyTheme(theme) {
          const isLight = theme === 'light';
          document.documentElement.classList.toggle('light', isLight);
          document.getElementById('theme-btn').textContent = isLight ? 'Dark Mode' : 'Light Mode';
        }

        function toggleTheme() {
          const next = document.documentElement.classList.contains('light') ? 'dark' : 'light';
          localStorage.setItem('srr_theme', next);
          applyTheme(next);
        }

        applyTheme(localStorage.getItem('srr_theme') || 'dark');

        const logEl = document.getElementById('log');
        function log(msg) { logEl.textContent = msg; }

        function renderWireRow(dir, f) {
          if (!f) {
            return `<div class="wire-row"><span class="w-dir">${dir}</span><span class="sub">(none &mdash; 1-way PULSE)</span></div>`;
          }
          const pl = f.payload_hex ? f.payload_hex.match(/../g).join(' ') : 'empty';
          const prof = f.profile === 'compact' ? '4B' : '32B';
          return `<div class="wire-row">` +
            `<span class="w-dir">${dir}</span>` +
            `<span class="pill">${f.bytes} B (${prof} hdr)</span>` +
            `<span class="pill w-type">type=${f.type.toUpperCase()}</span>` +
            `<span class="pill w-hdr">svc=${f.svc}</span>` +
            `<span class="pill w-hdr">op=0x${f.op.toString(16).padStart(2,'0')}</span>` +
            `<span class="pill w-hdr">tid=${f.tid}</span>` +
            `<span class="pill w-pl">payload=[${pl}]</span>` +
            `</div>`;
        }

        function renderWire(w) {
          if (!w || !w.tx) return;
          const el = document.getElementById('wire-vis');
          el.innerHTML = renderWireRow('TX &rarr;', w.tx) + renderWireRow('RX &larr;', w.rx);
          if (w.tx.wire_hex) {
            log(`wire TX (${w.tx.bytes} B): ${w.tx.wire_hex}`);
          }
        }

        let codeFiles = {};
        let activeTab = 'control';

        function escHtml(s) {
          return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
        }

        function highlightCode(src, lang) {
          const kwList = lang === 'c'
            ? 'void|int|uint8_t|uint16_t|uint32_t|size_t|static|const|return|switch|case|default|if|else|while|for|break|include|define'
            : 'defmodule|defp|def|do|end|case|when|with|else|if|for|into|use|alias|require|import|fn|true|false|nil';
          const re = lang === 'c'
            ? new RegExp(`(\\/\\/.*$|"[^"]*"|\\b(?:${kwList})\\b|\\b(?:0x[0-9a-fA-F]+|\\d+)\\b)`, 'g')
            : new RegExp(`(#.*$|"[^"]*"|\\b(?:${kwList})\\b|\\b(?:0x[0-9a-fA-F]+|\\d+)\\b)`, 'g');
          return src.split('\\n').map((line, i) => {
            const num = String(i + 1).padStart(3, ' ') + '  ';
            const html = escHtml(line).replace(re, (m) => {
              if (m.startsWith('//') || m.startsWith('#')) return `<span class="tok-com">${m}</span>`;
              if (m.startsWith('"')) return `<span class="tok-str">${m}</span>`;
              if (/^(0x|\\d)/.test(m)) return `<span class="tok-num">${m}</span>`;
              return `<span class="tok-kw">${m}</span>`;
            });
            return `<span class="tok-com">${num}</span>${html}`;
          }).join('\\n');
        }

        function selectTab(id) {
          activeTab = id;
          document.querySelectorAll('#tabs .tab').forEach(b => b.classList.toggle('active', b.dataset.tab === id));
          const isControl = id === 'control';
          document.getElementById('tab-control').style.display = isControl ? 'grid' : 'none';
          document.getElementById('tab-code').style.display = isControl ? 'none' : 'block';
          if (!isControl && codeFiles[id]) {
            const f = codeFiles[id];
            document.getElementById('code-path').textContent = f.path;
            document.getElementById('code-stats').textContent = `${f.lines} lines · ${f.bytes} B`;
            document.getElementById('code-body').innerHTML = highlightCode(f.code, f.lang);
          }
        }

        async function loadCodeTabs() {
          const res = await fetch('/api/code');
          const d = await res.json();
          const tabsEl = document.getElementById('tabs');
          d.files.forEach(f => {
            codeFiles[f.id] = f;
            const b = document.createElement('button');
            b.className = 'tab';
            b.dataset.tab = f.id;
            b.textContent = `${f.label} (${f.lines}L)`;
            b.onclick = () => selectTab(f.id);
            tabsEl.appendChild(b);
          });
        }
        loadCodeTabs();

        async function post(url) {
          const res = await fetch(url, { method: 'POST' });
          const data = await res.json();
          if (data.wire) renderWire(data.wire);
          else log('POST ' + url + ' -> ' + JSON.stringify(data));
          refresh();
        }

        async function setPwm(pin, duty) {
          document.getElementById('pwm-val').textContent = duty;
          await post(`/api/pwm?pin=${pin}&duty=${duty}`);
        }

        async function setSimAdc(ch, raw) {
          await post(`/api/sim/adc?ch=${ch}&raw=${raw}`);
        }

        let waveTimer = null;
        let wavePhase = 0;

        function toggleWave() {
          const btn = document.getElementById('wave-btn');
          if (waveTimer) {
            clearInterval(waveTimer);
            waveTimer = null;
            btn.classList.remove('on');
            btn.textContent = 'Sine A0';
          } else {
            btn.classList.add('on');
            btn.textContent = 'Stop Sine';
            waveTimer = setInterval(async () => {
              wavePhase += 0.25;
              const raw = Math.round(511.5 + 511.5 * Math.sin(wavePhase));
              document.getElementById('sim-a0').value = raw;
              await fetch(`/api/sim/adc?ch=0&raw=${raw}`, { method: 'POST' });
              refresh();
            }, 120);
          }
        }

        let currentProfile = 'full';

        async function toggleProfile() {
          const next = currentProfile === 'compact' ? 'full' : 'compact';
          await post(`/api/profile?profile=${next}`);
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
            const prof = d.client.profile || 'full';
            currentProfile = prof;
            const profBtn = document.getElementById('profile-btn');
            profBtn.textContent = prof === 'compact' ? 'Compact (4 B hdr) -> Switch to Full' : 'Full (32 B hdr) -> Switch to Compact';
            profBtn.className = prof === 'compact' ? 'on' : 'w-hdr';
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
                `RX ${d.sim.rx_frames}f / ${d.sim.rx_bytes} B  ·  TX ${d.sim.tx_frames}f / ${d.sim.tx_bytes} B  ·  last op=0x${d.sim.last_op.toString(16).padStart(2,'0')} pin=${d.sim.last_pin}`;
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
