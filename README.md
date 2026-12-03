# srr-beam-avr

**Controlling an 8-bit AVR Arduino (GPIO / ADC / PWM) from Elixir/BEAM over SRR Wire** — built for an **ElixirConf.eu** presentation.

Instead of inventing a one-off ad-hoc serial parser or shipping heavy RPC frameworks to an ATmega328P (2 KB SRAM / 32 KB Flash), the Arduino runs the zero-heap [`srr_tiny`](https://github.com/octetta/srr) server using the canonical Arduino SDK (`Arduino.h`, `Serial`, `pinMode`, `digitalWrite`, `digitalRead`, `analogRead`, `analogWrite`), and Elixir talks to it over **SRR Wire v1** (`32`-byte little-endian header + payload + `CRC-16-CCITT` + `COBS` + `0x00` delimiter).

---

## Architecture

```text
+-----------------------------------+          USB / UART (115200 baud)          +-----------------------------------+
|  Elixir / OTP (BEAM)              |   COBS + CRC-16-CCITT + 32B SRR Header     |  AVR Arduino (ATmega328P)         |
|                                   |  =======================================>  |                                   |
|  SrrAvr.Client (GenServer)        |   SRR_WIRE_REQUEST / SRR_WIRE_PULSE        |  srr_avr_io.ino                   |
|  SrrAvr.Wire   (pure Elixir)      |  <=======================================  |  srr_tiny + io_service (C99)      |
|                                   |   SRR_WIRE_REPLY / SRR_WIRE_ERROR          |  Arduino SDK (GPIO / ADC / PWM)   |
+-----------------------------------+                                            +-----------------------------------+
```

## AVR Footprint (`ATmega328P`, `avr-gcc -Os`)

| Profile | Static RAM | Encode Stack | Flash (`srr_wire + srr_tiny`) |
|---|---|---|---|
| Default (`32B` payload, `4` services, client+server) | `~335 B` | `~72 B` (`__AVR__`) | `~4.0 KB` |
| Trimmed (`-DSRR_TINY_SERVER_ONLY -DSRR_TINY_MAX_PAYLOAD=16 -DSRR_TINY_MAX_SERVICES=1`) | `~150 B` | `~72 B` | `~2.8 KB` |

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

The POSIX simulator (`sim/avr_sim.c`) compiles the **exact same** `io_service.c`, `srr_tiny.c`, and `srr_wire.c` used by the Arduino sketch:

```bash
make test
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

### Zero-Dependency Web UI (`:gen_tcp` + OTP Supervisor)

Start the live control panel (Saša Jurić style — pure `:gen_tcp`, single HTML/JS page, no Phoenix/npm):

```bash
make web
# Open http://localhost:4000
```

Or point the exact same UI at a flashed Arduino:

```bash
make web-serial PORT=/dev/ttyACM0
```

The UI displays the live `SrrAvr.Client` BEAM PID, GPIO toggles (`D9..D13`), `SRR_WIRE_PULSE`, `PWM` slider (`D9`), `ADC` bars (`A0..A3`), and a **"Kill Client"** button to demonstrate `:one_for_one` OTP supervision recovery live.

---

## Flashing a Real AVR Arduino (Uno / Nano)

### Arduino IDE
1. Open [`firmware/srr_avr_io/srr_avr_io.ino`](firmware/srr_avr_io/srr_avr_io.ino).
2. Select **Arduino Uno** (or **Arduino Nano**) and your serial port.
3. Click **Upload**.

### `arduino-cli` (with server-only RAM/Flash flags)
```bash
make arduino-build
arduino-cli upload -p /dev/ttyACM0 --fqbn arduino:avr:uno firmware/srr_avr_io
```

Then connect from Elixir (requires `socat` on Linux/macOS, or swap `open_port/1` in `SrrAvr.Client` for `Circuits.UART`):

```elixir
{:ok, avr} = SrrAvr.Client.start_link(transport: {:serial, "/dev/ttyACM0", 115_200})
{:ok, "PONG"} = SrrAvr.Client.ping(avr)
:ok = SrrAvr.Client.pin_mode(avr, 13, :output)
:ok = SrrAvr.Client.gpio_pulse(avr, 13, 1)
{:ok, raw} = SrrAvr.Client.adc_read(avr, 0)
```

---

## Keeping Vendored `srr` in Sync

```bash
make sync-srr
```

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
