# Measured Data for Slides (`srr-beam-avr`)

Every number in [`slides/index.html`](../slides/index.html) comes directly from the commands below.
Baseline commits: `srr` @ `bc51ae5`, `srr-beam-avr` @ `e1c0fd4`.

---

## 1. AVR Object Size, Endpoint RAM, and Stack Usage (`avr-gcc 7.3.0`)

Command:
```bash
avr-gcc -mmcu=atmega328p -Os -std=c99 -Wall -Wextra -Werror -pedantic \
  -ffunction-sections -fdata-sections -fstack-usage -fno-common <FLAGS> ...
avr-size srr_wire.o srr_tiny.o io_service.o ep_sz.o
```

| Profile | `sizeof(srr_tiny_endpoint_t)` | Peak Call-Chain Stack (`-fstack-usage`) | `srr_wire.o` | `srr_tiny.o` | `io_service.o` | Total Lib+IO Flash |
|---|---:|---:|---:|---:|---:|---:|
| Before (`-DSRR_WIRE_NO_COMPACT`, 32B, 4 svcs) | `337 B` | `252 B` (`62+48+6+116+10+10`) | `1906 B` | `2266 B` | `344 B` | `4516 B` |
| Default dual (`32B`, `4 svcs`) | `337 B` | `252 B` (`62+48+6+116+10+10`) | `2562 B` | `2266 B` | `344 B` | `5172 B` |
| Server-only dual (`16B`, `1 svc`, `ENCODE_BUF=72`) | `210 B` | `252 B` (`62+48+6+116+10+10`) | `2562 B` | `1126 B` | `344 B` | `4032 B` |
| **Server-only + compact-only** (`16B`, `1 svc`, `ENCODE_BUF=24`) | **`126 B`** | **`173 B`** (`62+48+6+37+10+10`) | **`1412 B`** | **`1130 B`** | **`344 B`** | **`2886 B`** |

*(Note: `s_next_tid` in `srr_tiny.c` adds `8 B` `.data` in non-server-only builds.)*

---

## 2. Whole-Sketch Totals (`arduino-cli compile --fqbn arduino:avr:uno`)

| Profile | Flash (`program storage`) | Global Variables (`SRAM`) | Free Local SRAM |
|---|---:|---:|---:|
| Default | `5154 B` (`15%`) | `521 B` (`25%`) | `1527 B` |
| Server-only (`16B`, `1 svc`) | `4826 B` (`14%`) | `394 B` (`19%`) | `1654 B` |
| **Server-only + compact-only** | **`4122 B`** (`12%`) | **`310 B`** (`15%`) | **`1738 B`** |

---

## 3. Captured Wire Frames

### `make sid-hook` (`NOTE_ON` UDP datagram)
Captured via `:gen_udp` listener on `127.0.0.1` during `SrrAvr.SidHook.play`:
```text
SID_HOOK_PKTS=12 NOTE_ON_BYTES=37
NOTE_ON_HEX=31525253010002000000500006000000010000000a0000000000000005000000003c4008a0
```
- **37 bytes** (`32 B` header + `5 B` `[voice=0, note=60, wave=0x40, ad=0x08, sr=0xA0]`).

### `GPIO_WRITE` (`pin=13, val=1`, `service=1, op=3, tid=1`)
Captured via `SrrAvr.Wire.encode_frame/6` (matching `srr/tests/vectors.json`):
```text
GPIO_FULL_BYTES=38
GPIO_FULL_HEX=0631525253010202010102010203010102010101020101010101010102020101050d01ca7900

GPIO_COMPACT_BYTES=10
GPIO_COMPACT_HEX=09a20103010d01b80400
```
- **Full**: `38 B` on wire (`34 B` CRC-checked raw; `68 B` CRC-checked per request+reply transaction).
- **Compact**: `10 B` on wire (`6 B` CRC-checked raw; `12 B` CRC-checked per request+reply transaction).

---

## 4. 1000-Op Round-Trip & Pulse Benchmark (`avr_sim` / `avr_sim_compact`)

*(Note: No physical `/dev/ttyACM*` or `/dev/ttyUSB*` Arduino board was attached during this run; timings are measured over POSIX pipes against `build/avr_sim` and `build/avr_sim_compact`.)*

```text
BENCH_FULL          med_us=41   p99_us=84   ops_s=22334.4   total_us=44774
BENCH_COMPACT       med_us=27   p99_us=49   ops_s=33889.1   total_us=29508
BENCH_PULSE_COMPACT                         ops_s=158805.8  total_us=6297
```

---

## 5. Test Suite (`make test`)
```text
Result: 8 passed
```
