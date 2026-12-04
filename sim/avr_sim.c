/*
 * avr_sim.c — POSIX stdin/stdout simulator for the AVR srr_tiny I/O server.
 *
 * Compiles the exact same io_service.c + srr_tiny.c + srr_wire.c used by
 * the Arduino firmware, plus a simulator-only inspection service (service_id=2)
 * for live visibility into internal state, counters, and ADC injection.
 */

#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

#include "srr/srr_tiny.h"
#include "io_service.h"

#define SIM_MAX_PINS 32
#define SIM_MAX_ADC  8

#define SRR_SIM_SERVICE_ID 2
#define SRR_SIM_OP_STATS   0x01 /* rep: [ep_sz(2), rx_b(4), rx_f(4), tx_f(4), last_op(1), last_pin(1)] */
#define SRR_SIM_OP_PINS    0x02 /* rep: 5x [mode(1), pwm(1)] for D9..D13 */
#define SRR_SIM_OP_ADC_SET 0x03 /* req: [ch(1), raw_lo, raw_hi] rep: [ch(1), raw_lo, raw_hi] */

static uint8_t  g_pin_modes[SIM_MAX_PINS];
static uint8_t  g_pin_values[SIM_MAX_PINS];
static uint8_t  g_pwm_duty[SIM_MAX_PINS];
static uint16_t g_adc_values[SIM_MAX_ADC] = {512, 256, 768, 1023, 0, 333, 666, 900};

static uint32_t g_rx_bytes  = 0;
static uint32_t g_tx_bytes  = 0;
static uint16_t g_rx_frames = 0;
static uint16_t g_tx_frames = 0;
static uint8_t  g_last_op   = 0;
static uint8_t  g_last_pin  = 0xFF;

static void put_u16_le(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static void put_u32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

void hal_pin_mode(uint8_t pin, uint8_t mode) {
    g_last_pin = pin;
    if (pin < SIM_MAX_PINS) {
        g_pin_modes[pin] = mode;
    }
}

void hal_digital_write(uint8_t pin, uint8_t val) {
    g_last_pin = pin;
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
    g_last_pin = pin;
    if (pin < SIM_MAX_PINS) {
        g_pwm_duty[pin] = duty;
        g_pin_values[pin] = (duty > 0) ? 1 : 0;
    }
}

static int sim_io_tracked_handler(
    uint16_t service_id,
    uint16_t operation_id,
    const uint8_t *req,
    uint8_t req_len,
    uint8_t *reply,
    uint8_t reply_cap,
    uint8_t *out_reply_len,
    void *user_data)
{
    g_last_op = (uint8_t)(operation_id & 0xFFU);
    return srr_io_handler(service_id, operation_id, req, req_len, reply, reply_cap, out_reply_len, user_data);
}

static int sim_inspect_handler(
    uint16_t service_id,
    uint16_t operation_id,
    const uint8_t *req,
    uint8_t req_len,
    uint8_t *reply,
    uint8_t reply_cap,
    uint8_t *out_reply_len,
    void *user_data)
{
    (void)service_id;
    (void)user_data;

    if (out_reply_len) {
        *out_reply_len = 0;
    }

    switch (operation_id) {
        case SRR_SIM_OP_STATS: {
            if (!reply || reply_cap < 16) return -1;
            put_u16_le(reply + 0, (uint16_t)sizeof(srr_tiny_endpoint_t));
            put_u32_le(reply + 2, g_rx_bytes);
            put_u32_le(reply + 6, g_tx_bytes);
            put_u16_le(reply + 10, g_rx_frames);
            put_u16_le(reply + 12, g_tx_frames);
            reply[14] = g_last_op;
            reply[15] = g_last_pin;
            *out_reply_len = 16;
            return 0;
        }

        case SRR_SIM_OP_PINS: {
            if (!reply || reply_cap < 10) return -1;
            for (uint8_t i = 0; i < 5; i++) {
                uint8_t pin = (uint8_t)(9 + i);
                reply[i * 2 + 0] = g_pin_modes[pin];
                reply[i * 2 + 1] = g_pwm_duty[pin];
            }
            *out_reply_len = 10;
            return 0;
        }

        case SRR_SIM_OP_ADC_SET: {
            if (!req || req_len < 3) return -1;
            uint8_t ch = req[0];
            uint16_t raw = (uint16_t)req[1] | ((uint16_t)req[2] << 8);
            if (ch >= SIM_MAX_ADC) return -1;
            if (raw > 1023) raw = 1023;
            g_adc_values[ch] = raw;
            if (reply && reply_cap >= 3) {
                reply[0] = ch;
                put_u16_le(reply + 1, raw);
                *out_reply_len = 3;
            }
            return 0;
        }

        default:
            return -1;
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
    g_tx_bytes += (uint32_t)len;
    g_tx_frames++;
    return 0;
}

int main(void) {
    srr_tiny_endpoint_t ep;
    srr_tiny_init(&ep, 1 /* session_id */, stdout_tx, NULL);
    srr_tiny_register_service(&ep, SRR_IO_SERVICE_ID, sim_io_tracked_handler, NULL);
    srr_tiny_register_service(&ep, SRR_SIM_SERVICE_ID, sim_inspect_handler, NULL);

    uint8_t buf[64];
    for (;;) {
        ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
        if (n <= 0) {
            break;
        }
        for (ssize_t i = 0; i < n; i++) {
            g_rx_bytes++;
            if (srr_tiny_feed_byte(&ep, buf[i]) == SRR_PARSER_FRAME_READY) {
                g_rx_frames++;
            }
        }
    }
    return 0;
}
