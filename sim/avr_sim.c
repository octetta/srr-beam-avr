/*
 * avr_sim.c — POSIX stdin/stdout simulator for the AVR srr_tiny I/O server.
 *
 * Compiles the exact same io_service.c + srr_tiny.c + srr_wire.c used by
 * the Arduino firmware, allowing Elixir/BEAM clients and ExUnit tests to run
 * end-to-end without physical AVR hardware.
 */

#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

#include "srr/srr_tiny.h"
#include "io_service.h"

#define SIM_MAX_PINS 32
#define SIM_MAX_ADC  8

static uint8_t  g_pin_modes[SIM_MAX_PINS];
static uint8_t  g_pin_values[SIM_MAX_PINS];
static uint8_t  g_pwm_duty[SIM_MAX_PINS];
static uint16_t g_adc_values[SIM_MAX_ADC] = {512, 256, 768, 1023, 0, 333, 666, 900};

void hal_pin_mode(uint8_t pin, uint8_t mode) {
    if (pin < SIM_MAX_PINS) {
        g_pin_modes[pin] = mode;
    }
}

void hal_digital_write(uint8_t pin, uint8_t val) {
    if (pin < SIM_MAX_PINS) {
        g_pin_values[pin] = val ? 1 : 0;
    }
}

uint8_t hal_digital_read(uint8_t pin) {
    if (pin < SIM_MAX_PINS) {
        return g_pin_values[pin];
    }
    return 0;
}

uint16_t hal_analog_read(uint8_t channel) {
    if (channel < SIM_MAX_ADC) {
        return g_adc_values[channel];
    }
    return 0;
}

void hal_analog_write(uint8_t pin, uint8_t duty) {
    if (pin < SIM_MAX_PINS) {
        g_pwm_duty[pin] = duty;
        g_pin_values[pin] = (duty > 0) ? 1 : 0;
    }
}

static int stdout_tx(const uint8_t *data, size_t len, void *user_data) {
    (void)user_data;
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = write(STDOUT_FILENO, data + offset, len - offset);
        if (n <= 0) return -1;
        offset += (size_t)n;
    }
    return 0;
}

int main(void) {
    srr_tiny_endpoint_t ep;
    srr_tiny_init(&ep, 1 /* session_id */, stdout_tx, NULL);
    srr_tiny_register_service(&ep, SRR_IO_SERVICE_ID, srr_io_handler, NULL);

    uint8_t buf[64];
    for (;;) {
        ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
        if (n <= 0) {
            break;
        }
        for (ssize_t i = 0; i < n; i++) {
            srr_tiny_feed_byte(&ep, buf[i]);
        }
    }
    return 0;
}
