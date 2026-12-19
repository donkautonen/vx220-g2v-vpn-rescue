#include <avr/io.h>
#include <avr/interrupt.h>

static void uart_init_115200() {
  // 16 MHz, U2X0 = 1, UBRR0 = 16 -> 117647 baud (+2.1%, slightly faster than 115200)
  UCSR0A = (1 << U2X0);
  UBRR0H = 0;
  UBRR0L = 16;
  UCSR0B = (1 << RXEN0) | (1 << TXEN0);
  UCSR0C = (1 << UCSZ01) | (1 << UCSZ00); // 8N1
}

static inline void uart_tx(uint8_t c) {
  while (!(UCSR0A & (1 << UDRE0))) {}
  UDR0 = c;
}

static void uart_puts(const char *s) {
  while (*s) uart_tx((uint8_t)*s++);
}

// Open-drain TX on D9 (PB1): LOW = drive 0V, HIGH = Hi-Z (modem's 3.3V pull-up)
static inline void tx_d9_byte(uint8_t b) {
  uint16_t t0 = TCNT1;
  // Start bit (LOW)
  DDRB |= (1 << PB1);
  while ((uint16_t)(TCNT1 - t0) < 139) {}
  for (uint8_t i = 0; i < 8; i++) {
    if (b & (1 << i)) {
      DDRB &= ~(1 << PB1); // HIGH (Hi-Z)
    } else {
      DDRB |= (1 << PB1);  // LOW
    }
    uint16_t target = (uint16_t)(i + 2) * 139;
    while ((uint16_t)(TCNT1 - t0) < target) {}
  }
  // Stop bit (HIGH)
  DDRB &= ~(1 << PB1);
  while ((uint16_t)(TCNT1 - t0) < 1390) {}
}

void setup() {
  // D8 (PB0) = INPUT (no pull-up), D9 (PB1) = INPUT (open-drain idle HIGH, PORTB1=0)
  DDRB &= ~((1 << PB0) | (1 << PB1));
  PORTB &= ~((1 << PB0) | (1 << PB1));

  uart_init_115200();

  // Timer1 at 16 MHz (no prescaler) -> 1 bit @ 115200 = 138.89 ticks
  TCCR1A = 0;
  TCCR1B = (1 << CS10);
  TCNT1 = 0;

  uart_puts("\r\nBRIDGE_READY_115200\r\n");
  cli(); // Disable all interrupts for zero-jitter bit timing
}

void loop() {
  static const uint16_t sample_ticks[8] = {
    208, 347, 486, 625, 764, 903, 1042, 1181
  };

  for (;;) {
    // Wait for start bit on D8 (PB0 == 0), while forwarding any Mac -> Modem bytes
    while (PINB & (1 << PB0)) {
      if (UCSR0A & (1 << RXC0)) {
        uint8_t out = UDR0;
        tx_d9_byte(out);
      }
    }
    uint16_t t0 = TCNT1;
    uint8_t val = 0;
    for (uint8_t i = 0; i < 8; i++) {
      uint16_t target = sample_ticks[i];
      while ((uint16_t)(TCNT1 - t0) < target) {}
      if (PINB & (1 << PB0)) {
        val |= (1 << i);
      }
    }
    UDR0 = val;
    // Wait into stop bit (~9.2 bits = 1278 ticks) so we don't re-trigger on bit 7 == 0
    while ((uint16_t)(TCNT1 - t0) < 1278) {}
  }
}
