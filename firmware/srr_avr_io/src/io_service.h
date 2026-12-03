#ifndef IO_SERVICE_H
#define IO_SERVICE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SRR_IO_SERVICE_ID    1

/* Operation IDs */
#define SRR_IO_OP_PING       0x01
#define SRR_IO_OP_PIN_MODE   0x02  /* req: [pin, mode]       rep: [pin, mode] */
#define SRR_IO_OP_GPIO_WRITE 0x03  /* req: [pin, val]        rep: [pin, val]  */
#define SRR_IO_OP_GPIO_READ  0x04  /* req: [pin]             rep: [pin, val]  */
#define SRR_IO_OP_ADC_READ   0x05  /* req: [channel]         rep: [ch, lo, hi] */
#define SRR_IO_OP_PWM_WRITE  0x06  /* req: [pin, duty]       rep: [pin, duty] */

/* Pin mode values */
#define SRR_IO_MODE_INPUT        0
#define SRR_IO_MODE_OUTPUT       1
#define SRR_IO_MODE_INPUT_PULLUP 2

/* Hardware Abstraction Layer implemented by hal_avr.cpp or avr_sim.c */
void     hal_pin_mode(uint8_t pin, uint8_t mode);
void     hal_digital_write(uint8_t pin, uint8_t val);
uint8_t  hal_digital_read(uint8_t pin);
uint16_t hal_analog_read(uint8_t channel);
void     hal_analog_write(uint8_t pin, uint8_t duty);

/* SRR Tiny service handler */
int srr_io_handler(
    uint16_t service_id,
    uint16_t operation_id,
    const uint8_t *req,
    uint8_t req_len,
    uint8_t *reply,
    uint8_t reply_cap,
    uint8_t *out_reply_len,
    void *user_data
);

#ifdef __cplusplus
}
#endif

#endif /* IO_SERVICE_H */
