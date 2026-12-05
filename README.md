# srr-beam-avr (`v0.1.0`)

**Controlling an 8-bit AVR Arduino (GPIO / ADC / PWM) from Elixir/BEAM over SRR Wire** — built for an **ElixirConf.eu** presentation.

Instead of inventing an ad-hoc ASCII serial parser or shipping heavy RPC frameworks to an ATmega328P (2 KB SRAM / 32 KB Flash), the Arduino runs the zero-heap [`srr_tiny`](https://github.com/octetta/srr) server using the canonical Arduino SDK (`Arduino.h`, `Serial`, `pinMode`, `digitalWrite`, `digitalRead`, `analogRead`, `analogWrite`), and Elixir talks to it via [`srr_wire`](https://github.com/octetta/srr_wire) over **SRR Wire v1** (`32`-byte full or `4`-byte compact header + payload + `CRC-16-CCITT` + `COBS` + `0x00` delimiter).

---

## Architecture

```text
+-----------------------------------+          USB / UART (115200 baud)          +-----------------------------------+
|  Elixir / OTP (BEAM)              |   COBS + CRC-16-CCITT + 32B SRR Header     |  AVR Arduino (ATmega328P)         |
|                                   |  =======================================>  |                                   |
|  SrrAvr.Supervisor (:one_for_one) |   SRR_WIRE_REQUEST / SRR_WIRE_PULSE        |  srr_avr_io.ino                   |
|   |- SrrAvr.Client (GenServer)    |  <=======================================  |  srr_tiny + io_service (C99)      |
|   `- SrrAvr.Web    (:gen_tcp UI)  |   SRR_WIRE_REPLY / SRR_WIRE_ERROR          |  Arduino SDK (GPIO / ADC / PWM)   |
+-----------------------------------+                                            +-----------------------------------+
```

### Layering & Boundaries

| Layer | Repo / Module | Responsibility |
| :--- | :--- | :--- |
| **Wire & Transport (BEAM)** | [`srr_wire`](https://github.com/octetta/srr_wire) (`SRR.Wire`, `SRR.Client`) | Framing, COBS, CRC-16-CCITT, Serial/Port/UDP transports, TIDs & DTR wait (hardware-agnostic) |
| **Wire & Tiny RPC (C)** | [`srr`](https://github.com/octetta/srr) (`firmware/srr_avr_io/src/srr/`) | Zero-heap `srr_wire` + `srr_tiny` `svc`/`op` dispatcher |
| **Hardware / HAL (Target)** | `firmware/srr_avr_io/` (`srr_avr_io.ino`, `io_service.c`, `hal_avr.cpp`) & `sim/avr_sim.c` | AVR `service_id = 1` GPIO/ADC/PWM handlers & pin 0/1 UART guard |
| **Project App (Elixir)** | `elixir/srr_avr` (`SrrAvr.Client`, `SrrAvr.Supervisor`, `SrrAvr.Web`) | Typed AVR helpers, `last_wire/1` inspector, and conference Web UI |

## AVR Footprint (`ATmega328P`, `avr-gcc -Os`)

| Profile | Static RAM (`ep`) | Peak Stack (`-fstack-usage`) | Flash (`srr_wire + srr_tiny`) |
|---|---|---|---|
| Default (`32B` payload, `4` services, client+server) | `337 B` | `252 B` | `4828 B` |
| Server-only (`-DSRR_TINY_SERVER_ONLY -DSRR_TINY_MAX_PAYLOAD=16 -DSRR_TINY_MAX_SERVICES=1`) | `210 B` | `252 B` | `3688 B` |
| Server-only + compact-only (`+ -DSRR_WIRE_COMPACT_ONLY`) | `126 B` | `173 B` | `2542 B` |

## Wire Service Contract (`service_id = 1`)

| Op ID | Name | Request Payload | Reply Payload | Notes |
|---|---|---|---|---|
| `0x01` | `PING` | `<<>>` | `"PONG"` | Health check |
| `0x02` | `PIN_MODE` | `<<pin, mode>>` | `<<pin, mode>>` | `0=INPUT`, `1=OUTPUT`, `2=INPUT_PULLUP` |
| `0x03` | `GPIO_WRITE` | `<<pin, val>>` | `<<pin, val>>` | Also accepts `SRR_WIRE_PULSE` (no reply) |
| `0x04` | `GPIO_READ` | `<<pin>>` | `<<pin, val>>` | `0` or `1` |
| `0x05` | `ADC_READ` | `<<channel>>` | `<<ch, raw::16-little>>` | 10-bit `0..1023` |
| `0x06` | `PWM_WRITE` | `<<pin, duty>>` | `<<pin, duty>>` | `analogWrite(pin, duty)` (`0..255`) |

---

## Quick Start (No Hardware Needed — Offline Simulator)

The POSIX simulator (`sim/avr_sim.c`) compiles the **exact same** `io_service.c`, `srr_tiny.c`, and `srr_wire.c` used by the Arduino sketch, plus a simulator-only inspection service (`service_id = 2`):

```bash
make test
```

### Try It from `iex` (`Mix.install`)

If you want to experiment in `iex` with **zero hardware**, use `srr_wire`'s built-in `SRR.FakeDevice`:

```elixir
Mix.install([{:srr_wire, github: "octetta/srr_wire"}])

{:ok, avr} = SRR.Client.start_link(transport: {SRR.FakeDevice, []}, profile: :compact)
{:ok, "PONG"} = SRR.AVR.ping(avr)
:ok = SRR.AVR.pin_mode(avr, 13, :output)
:ok = SRR.AVR.gpio_write(avr, 13, 1)
```

Or talk to a flashed Arduino directly from any directory:

```elixir
Mix.install([{:srr_avr, github: "octetta/srr-beam-avr", subdir: "elixir/srr_avr"}])

{:ok, avr} = SrrAvr.Client.start_link(transport: {:serial, "/dev/ttyACM0", 115_200}, profile: :compact)
{:ok, "PONG"} = SrrAvr.Client.ping(avr)
```

### Zero-Dependency Web UI (`:gen_tcp` + OTP Supervisor)

Start the live control panel (Saša Jurić style — pure `:gen_tcp`, single HTML/JS page, no Phoenix/npm):

```bash
make web
# Open http://localhost:4000
```

Features in the Web UI:
- **Live Control** tab: GPIO toggles (`D9..D13`), `SRR_WIRE_PULSE`, `PWM D9` slider, `ADC` bars (`A0..A3`), **Sim A0** slider + **Sine A0** animated wave, **AVR Simulator Internals** (`ep_bytes`, `rx_bytes`, `rx_frames`, `tx_frames`, per-pin mode/PWM), and **Kill Client** to demonstrate `:one_for_one` OTP supervision recovery live.
- **Code Tabs**: Clickable syntax-highlighted tabs reading the live C and Elixir source files (`srr_avr_io.ino`, `io_service.c`, `hal_avr.cpp`, `srr_tiny.c`, `srr_wire.c`, `wire.ex`, `client.ex`, `supervisor.ex`, `web.ex`) with exact line/byte counts.
- **Light / Dark Mode** toggle (persisted in `localStorage`).

Or point the exact same UI at a real flashed Arduino:

```bash
make web-serial PORT=/dev/ttyACM0
```

Run an interactive IEx demo against the simulator:

```bash
make sim
cd elixir/srr_avr
iex -S mix
```

```elixir
SrrAvr.demo()
# => {:ok, %{pong: "PONG", adc0: 512}}
```

---

## Presentation Slides (`reveal.js`)

```bash
make slides
# Open http://localhost:8080
```

Slides live in [`slides/index.html`](slides/index.html) (press `S` in `reveal.js` for speaker notes).

---

## 30-Second SID Audio Opener (ElixirConf.eu Hook)

Play a 3-voice C64-style SID arpeggio & chord from Elixir over SRR Wire (`service_id = 0x0050`):

- **Against Parallax P1 (`SIDcog` + `srr_p1` over USB serial):**
  ```bash
  SID_SERIAL=/dev/ttyUSB0 make sid-hook
  ```
- **Against `../lux/build/sid_emu` audio simulator (stage-safe backup):**
  ```bash
  # Terminal 1:
  make sid-emu
  # Terminal 2:
  make sid-hook
  ```

---

## Flashing a Real AVR Arduino (Uno / Nano)

### Toolchain Setup (`mise` + `arduino-cli`)
```bash
make setup-avr
```

### Arduino IDE
1. Open [`firmware/srr_avr_io/srr_avr_io.ino`](firmware/srr_avr_io/srr_avr_io.ino).
2. Select **Arduino Uno** (or **Arduino Nano**) and your serial port.
3. Click **Upload**.

### `arduino-cli` (with server-only RAM/Flash flags)
```bash
make arduino-build
make arduino-upload PORT=/dev/ttyACM0
```

Connecting from Elixir over serial uses `socat` on Linux/macOS (or swap `open_port/1` in [`client.ex`](elixir/srr_avr/lib/srr_avr/client.ex) for `Circuits.UART`):

```elixir
{:ok, avr} = SrrAvr.Client.start_link(transport: {:serial, "/dev/ttyACM0", 115_200})
{:ok, "PONG"} = SrrAvr.Client.ping(avr)
:ok = SrrAvr.Client.pin_mode(avr, 13, :output)
:ok = SrrAvr.Client.gpio_pulse(avr, 13, 1)
{:ok, raw} = SrrAvr.Client.adc_read(avr, 0)
```

---

## Keeping Vendored `srr` in Sync

Vendored without git submodules in [`firmware/srr_avr_io/src/srr/`](firmware/srr_avr_io/src/srr/) (pinned in [`SRR_REV`](firmware/srr_avr_io/src/srr/SRR_REV)):

```bash
make sync-srr
```

---

## License & Origin

- **SPDX-License-Identifier:** `MIT` — see [`LICENSE`](LICENSE).
- **Clean-room origin:** Inspired by QNX's Send/Receive/Reply (SRR) IPC model, with **zero QNX code present**. Resurrected and extended (including the 4-byte compact wire profile and BEAM/AVR integration) by **Joseph Ellis Stewart** (`octetta` on GitHub / LinkedIn).
