#ifdef ARDUINO

#include <Arduino.h>
#include "io_service.h"

extern "C" {

void hal_pin_mode(uint8_t pin, uint8_t mode) {
    switch (mode) {
        case SRR_IO_MODE_OUTPUT:
            pinMode(pin, OUTPUT);
            break;
        case SRR_IO_MODE_INPUT_PULLUP:
            pinMode(pin, INPUT_PULLUP);
            break;
        case SRR_IO_MODE_INPUT:
        default:
            pinMode(pin, INPUT);
            break;
    }
}

void hal_digital_write(uint8_t pin, uint8_t val) {
    digitalWrite(pin, val ? HIGH : LOW);
}

uint8_t hal_digital_read(uint8_t pin) {
    return digitalRead(pin) == HIGH ? 1 : 0;
}

uint16_t hal_analog_read(uint8_t channel) {
    /* On AVR Arduino, A0..A5 map sequentially starting at A0 (14 on Uno/Nano). */
    uint8_t pin = (channel < 14) ? (uint8_t)(A0 + channel) : channel;
    return (uint16_t)analogRead(pin);
}

void hal_analog_write(uint8_t pin, uint8_t duty) {
    analogWrite(pin, duty);
}

} /* extern "C" */

#endif /* ARDUINO */
