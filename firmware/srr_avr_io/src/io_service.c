#include "io_service.h"
#include <stddef.h>

static void write_reply2(uint8_t *reply, uint8_t reply_cap, uint8_t *out_len, uint8_t a, uint8_t b) {
    if (reply && reply_cap >= 2) {
        reply[0] = a;
        reply[1] = b;
        *out_len = 2;
    } else if (out_len) {
        *out_len = 0;
    }
}

/* Pins 0 and 1 are hardware UART RX/TX on ATmega328P; reject digital/PWM ops on them. */
static int valid_digital_pin(uint8_t pin) {
    return pin >= 2;
}

int srr_io_handler(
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
        case SRR_IO_OP_PING: {
            static const uint8_t pong[4] = {'P', 'O', 'N', 'G'};
            if (reply && reply_cap >= 4) {
                for (uint8_t i = 0; i < 4; i++) {
                    reply[i] = pong[i];
                }
                *out_reply_len = 4;
            }
            return 0;
        }

        case SRR_IO_OP_PIN_MODE: {
            if (!req || req_len < 2) return -1;
            uint8_t pin = req[0];
            uint8_t mode = req[1];
            if (!valid_digital_pin(pin) || mode > SRR_IO_MODE_INPUT_PULLUP) return -1;
            hal_pin_mode(pin, mode);
            write_reply2(reply, reply_cap, out_reply_len, pin, mode);
            return 0;
        }

        case SRR_IO_OP_GPIO_WRITE: {
            if (!req || req_len < 2) return -1;
            uint8_t pin = req[0];
            if (!valid_digital_pin(pin)) return -1;
            uint8_t val = req[1] ? 1 : 0;
            hal_digital_write(pin, val);
            write_reply2(reply, reply_cap, out_reply_len, pin, val);
            return 0;
        }

        case SRR_IO_OP_GPIO_READ: {
            if (!req || req_len < 1) return -1;
            uint8_t pin = req[0];
            if (!valid_digital_pin(pin)) return -1;
            uint8_t val = hal_digital_read(pin) ? 1 : 0;
            write_reply2(reply, reply_cap, out_reply_len, pin, val);
            return 0;
        }

        case SRR_IO_OP_ADC_READ: {
            if (!req || req_len < 1) return -1;
            uint8_t ch = req[0];
            uint16_t raw = hal_analog_read(ch);
            if (reply && reply_cap >= 3) {
                reply[0] = ch;
                reply[1] = (uint8_t)(raw & 0xFFU);
                reply[2] = (uint8_t)((raw >> 8) & 0xFFU);
                *out_reply_len = 3;
            }
            return 0;
        }

        case SRR_IO_OP_PWM_WRITE: {
            if (!req || req_len < 2) return -1;
            uint8_t pin = req[0];
            if (!valid_digital_pin(pin)) return -1;
            uint8_t duty = req[1];
            hal_analog_write(pin, duty);
            write_reply2(reply, reply_cap, out_reply_len, pin, duty);
            return 0;
        }

        default:
            return -1;
    }
}
