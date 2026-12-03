CC      ?= cc
CFLAGS  ?= -std=c99 -O2 -Wall -Wextra -Werror -pedantic
SIM_BIN := build/avr_sim

# Server-only AVR Tiny configuration (~150 B static RAM, 72 B encode stack)
TINY_FLAGS := -DSRR_TINY_SERVER_ONLY \
              -DSRR_TINY_MAX_PAYLOAD=16 \
              -DSRR_TINY_MAX_SERVICES=1 \
              -DSRR_WIRE_ENCODE_BUF_SIZE=72

FW_DIR := firmware/srr_avr_io/src

.PHONY: all sim test sync-srr arduino-build clean

all: sim

$(SIM_BIN): sim/avr_sim.c $(FW_DIR)/io_service.c $(FW_DIR)/srr/srr_tiny.c $(FW_DIR)/srr/srr_wire.c
	@mkdir -p build
	$(CC) $(CFLAGS) $(TINY_FLAGS) -I$(FW_DIR) $^ -o $@

sim: $(SIM_BIN)

test: sim
	cd elixir/srr_avr && mix test

sync-srr:
	./scripts/sync_srr.sh ../srr

# Optional: compile the canonical Arduino SDK sketch with arduino-cli (Uno / Nano)
arduino-build:
	arduino-cli compile --fqbn arduino:avr:uno \
		--build-property "build.extra_flags=$(TINY_FLAGS)" \
		firmware/srr_avr_io

clean:
	rm -rf build elixir/srr_avr/_build
