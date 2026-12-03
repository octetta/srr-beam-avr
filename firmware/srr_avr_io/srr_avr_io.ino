/*
 * srr_avr_io.ino — SRR Tiny GPIO / ADC / PWM Server for AVR Arduino
 *
 * Canonical Arduino SDK sketch (ATmega328P Uno / Nano / Pro Mini).
 * Communicates over USB/UART Serial at 115200 baud using SRR Wire v1
 * (32B header + CRC-16-CCITT + COBS + 0x00 delimiter).
 */

#include "src/srr/srr_tiny.h"
#include "src/io_service.h"

static srr_tiny_endpoint_t g_ep;

static int uart_tx(const uint8_t *data, size_t len, void *user_data) {
    (void)user_data;
    size_t written = Serial.write(data, len);
    return (written == len) ? 0 : -1;
}

void setup() {
    Serial.begin(115200);
    srr_tiny_init(&g_ep, 1 /* session_id */, uart_tx, NULL);
    srr_tiny_register_service(&g_ep, SRR_IO_SERVICE_ID, srr_io_handler, NULL);
}

void loop() {
    while (Serial.available() > 0) {
        int ch = Serial.read();
        if (ch >= 0) {
            srr_tiny_feed_byte(&g_ep, (uint8_t)ch);
        }
    }
}
