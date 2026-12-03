CC      ?= cc
CFLAGS  ?= -std=c99 -O2 -Wall -Wextra -Werror -pedantic
SIM_BIN := build/avr_sim

# Arduino CLI settings (override via `make arduino-upload FQBN=arduino:avr:nano PORT=/dev/ttyUSB0`)
FQBN    ?= arduino:avr:uno
PORT    ?= /dev/ttyACM0

# Server-only AVR Tiny configuration (208 B endpoint static RAM, 72 B encode stack)
TINY_FLAGS := -DSRR_TINY_SERVER_ONLY \
              -DSRR_TINY_MAX_PAYLOAD=16 \
              -DSRR_TINY_MAX_SERVICES=1 \
              -DSRR_WIRE_ENCODE_BUF_SIZE=72

SIM_FLAGS := -DSRR_TINY_SERVER_ONLY \
             -DSRR_TINY_MAX_PAYLOAD=16 \
             -DSRR_TINY_MAX_SERVICES=2 \
             -DSRR_WIRE_ENCODE_BUF_SIZE=72

FW_DIR := firmware/srr_avr_io/src

.DEFAULT_GOAL := help

.PHONY: help all sim test web web-serial sid-hook sid-emu slides setup-avr arduino-build arduino-upload sync-srr clean

help: ## Show all Makefile targets, tests, and toolchain setup
	@echo "srr-beam-avr — AVR Arduino (srr_tiny) + Elixir/BEAM Wire"
	@echo ""
	@echo "Usage: make <target> [FQBN=arduino:avr:uno] [PORT=/dev/ttyACM0]"
	@echo ""
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

all: sim ## Build the host C simulator

$(SIM_BIN): sim/avr_sim.c $(FW_DIR)/io_service.c $(FW_DIR)/srr/srr_tiny.c $(FW_DIR)/srr/srr_wire.c
	@mkdir -p build
	$(CC) $(CFLAGS) $(SIM_FLAGS) -I$(FW_DIR) $^ -o $@

sim: $(SIM_BIN) ## Build POSIX C simulator (build/avr_sim)

test: sim ## Build simulator and run Elixir ExUnit + E2E tests
	cd elixir/srr_avr && mix test

web: sim ## Start zero-dependency Elixir Web UI on http://localhost:4000 (simulator)
	cd elixir/srr_avr && mix run --no-halt -e "SrrAvr.run_web(port: 4000)"

web-serial: ## Start Elixir Web UI against real Arduino at $(PORT) (e.g. PORT=/dev/ttyACM0)
	cd elixir/srr_avr && SRR_SERIAL=$(PORT) mix run --no-halt -e "SrrAvr.run_web(port: 4000)"

sid-hook: ## Play 30s SID opener arpeggio/chord (UDP 127.0.0.1:5555 or SID_SERIAL=/dev/ttyUSB0)
	cd elixir/srr_avr && mix run -e ":ok = SrrAvr.SidHook.play()"

sid-emu: ## Launch ../lux/build/sid_emu audio backend on UDP 5555 (stage backup for P1 SIDcog)
	../lux/build/sid_emu --port 5555

slides: ## Serve reveal.js presentation slides on http://localhost:8080
	python3 -m http.server 8080 --directory slides

setup-avr: ## Install mise tools (elixir, erlang, arduino-cli) and arduino:avr core (avr-gcc + SDK)
	mise install
	arduino-cli core update-index
	arduino-cli core install arduino:avr

arduino-build: ## Compile canonical Arduino sketch with avr-gcc (server-only tiny flags)
	arduino-cli compile --fqbn $(FQBN) \
		--build-property "build.extra_flags=$(TINY_FLAGS)" \
		firmware/srr_avr_io

arduino-upload: arduino-build ## Compile and flash Arduino sketch to $(PORT)
	arduino-cli upload -p $(PORT) --fqbn $(FQBN) firmware/srr_avr_io

sync-srr: ## Sync vendored srr_wire & srr_tiny from ../srr
	./scripts/sync_srr.sh ../srr

clean: ## Remove build artifacts (build/ and elixir/srr_avr/_build/)
	rm -rf build elixir/srr_avr/_build
