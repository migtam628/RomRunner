/* Controller and memory card port (SIO0, 0x1F801040).
 *
 * The CPU selects a port (JOY_CTRL bit 1, port in bit 13) and exchanges
 * bytes through JOY_DATA. A digital pad answers 01 42 00 00 00 with
 * FF 41 5A <buttons low> <buttons high> (buttons active low), pulling /ACK
 * after every byte but the last; /ACK raises IRQ7 when JOY_CTRL bit 12 is
 * set. The memory card in slot 1 answers 0x81.
 *
 * JOY_STAT: bit 0 TX ready, 1 RX has data, 2 TX done, 7 /ACK low,
 * 9 IRQ. JOY_CTRL: bit 1 select, 4 acknowledge IRQ, 6 reset, 12 ACK IRQ
 * enable, 13 port 2. */
#include "ps1.h"

#define ACK_DELAY 1500   /* cycles from a byte to its /ACK (~8 bits at 250 kHz plus the pad's delay) */

/* ---- memory card ---- */

static uint8_t sum(const uint8_t *d) {
  uint8_t x = 0;
  for (int i = 0; i < 127; i++) x ^= d[i];
  return x;
}

/* An empty formatted card: header, 15 free directory entries, unused
 * broken-sector list, and the write-test sector. */
void card_format(uint8_t *card) {
  for (uint32_t i = 0; i < CARD_SIZE; i++) card[i] = 0;
  card[0] = card[63 * 128] = 'M';
  card[1] = card[63 * 128 + 1] = 'C';
  card[127] = card[63 * 128 + 127] = sum(card);
  for (int s = 1; s <= 15; s++) {
    uint8_t *d = card + s * 128;
    d[0] = 0xA0;
    d[8] = d[9] = 0xFF;
    d[127] = sum(d);
  }
  for (int s = 16; s < 36; s++) {
    uint8_t *d = card + s * 128;
    for (int i = 0; i < 4; i++) d[i] = 0xFF;
    d[8] = d[9] = 0xFF;
    d[127] = sum(d);
  }
}

/* Read:  81 52 00 00 HI LO 00 00 00 00 <128 bytes> 00 00
 * Write: 81 57 00 00 HI LO <128 bytes> SUM 00 00 00
 * The card answers one byte late, as every serial device here does. */
static uint8_t card_exchange(PS1 *p, int port, uint8_t tx, bool *ack) {
  Sio *s = &p->sio;
  int n = s->seq++;
  uint8_t *sector = p->card[port] + (s->card_sector & 1023) * 128;
  bool valid = s->card_sector < 1024;
  uint8_t prev = s->card_prev;
  s->card_prev = tx;
  *ack = true;
  if (n == 1) {
    s->cmd = tx;
    if (tx != 'R' && tx != 'W' && tx != 'S') { *ack = false; s->device = 0; }
    return s->card_new[port] ? 0x08 : 0x00;
  }
  if (n == 2) return 0x5A;
  if (n == 3) return 0x5D;
  if (s->cmd == 'S') {
    static const uint8_t id[6] = {0x5C, 0x5D, 0x04, 0x00, 0x00, 0x80};
    if (n == 9) *ack = false;
    return n <= 9 ? id[n - 4] : 0xFF;
  }
  if (n == 4) { s->card_sector = (uint32_t)tx << 8; s->card_sum = tx; return 0; }
  if (n == 5) { s->card_sector |= tx; s->card_sum ^= tx; return prev; }
  if (s->cmd == 'R') {
    if (n == 6) return 0x5C;
    if (n == 7) return 0x5D;
    if (n == 8) return valid ? (uint8_t)(s->card_sector >> 8) : 0xFF;
    if (n == 9) { if (!valid) *ack = false; return valid ? (uint8_t)s->card_sector : 0xFF; }
    if (n < 10 + 128) { uint8_t d = sector[n - 10]; s->card_sum ^= d; return d; }
    if (n == 138) return s->card_sum;
    *ack = false;
    return 0x47;   /* good */
  }
  if (n < 6 + 128) { s->card_buf[n - 6] = tx; s->card_sum ^= tx; return prev; }
  if (n == 134) { s->reply[0] = !valid ? 0xFF : tx == s->card_sum ? 0x47 : 0x4E; return prev; }
  if (n == 135) return 0x5C;
  if (n == 136) return 0x5D;
  *ack = false;
  if (s->reply[0] == 0x47) {
    for (int i = 0; i < 128; i++) sector[i] = s->card_buf[i];
    s->card_new[port] = false;
  }
  return s->reply[0];
}

/* ---- controller ---- */

/* A DualShock: a digital pad until the game (through the configuration
 * commands 43-4D) turns its sticks on. */
static uint8_t pad_exchange(Sio *s, Pad *pad, uint8_t tx, bool *ack) {
  int n = s->seq++;
  uint16_t b = (uint16_t)~pad->buttons;
  *ack = true;
  if (n == 1) {
    s->cmd = tx;
    bool known = tx == 0x42 || tx == 0x43 || (pad->config && tx >= 0x40 && tx <= 0x4F);
    if (!known) { *ack = false; s->device = 0; }
    for (int i = 0; i < 6; i++) s->reply[i] = 0;
    return pad->config ? 0xF3 : pad->analog ? 0x73 : 0x41;
  }
  if (n == 2) return 0x5A;
  int i = n - 3, last = pad->config || pad->analog ? 5 : 1;
  if (i >= last) *ack = false;
  if (i > last) return 0xFF;
  uint8_t out = 0;
  if (s->cmd == 0x42 || (s->cmd == 0x43 && !pad->config)) {
    out = i == 0 ? (uint8_t)b : i == 1 ? (uint8_t)(b >> 8) : pad->stick[i - 2];
  } else if (s->cmd == 0x45) {
    const uint8_t r[6] = {0x01, 0x02, pad->analog, 0x02, 0x01, 0x00};
    out = r[i];
  } else if (s->cmd == 0x46) {
    static const uint8_t r[2][6] = {{0, 0, 1, 2, 0, 0x0A}, {0, 0, 1, 1, 1, 0x14}};
    out = i < 2 ? 0 : r[s->reply[0] & 1][i];
  } else if (s->cmd == 0x47) {
    static const uint8_t r[6] = {0, 0, 2, 0, 1, 0};
    out = r[i];
  } else if (s->cmd == 0x4C) {
    out = i == 3 ? (s->reply[0] & 1 ? 0x07 : 0x04) : 0;
  } else if (s->cmd == 0x4D) {
    out = 0xFF;   /* no rumble motors mapped */
  }
  if (i == 0) {
    s->reply[0] = tx;
    if (s->cmd == 0x43) s->reply[1] = tx;
    if (s->cmd == 0x44 && tx <= 1) pad->analog = tx;
  }
  if (i == last && s->cmd == 0x43) pad->config = s->reply[1] == 1;
  return out;
}

static uint8_t exchange(PS1 *p, uint8_t tx, bool *ack) {
  Sio *s = &p->sio;
  int port = (s->ctrl >> 13) & 1;
  *ack = false;
  if (s->seq == 0) {
    s->device = tx == 0x01 && p->pad[port].connected ? 1 : tx == 0x81 && port == 0 ? 2 : 0;
    s->seq = 1;
    *ack = s->device != 0;
    return 0xFF;
  }
  if (s->device == 1) return pad_exchange(s, &p->pad[port], tx, ack);
  if (s->device == 2) return card_exchange(p, port, tx, ack);
  return 0xFF;
}

uint32_t sio_read(PS1 *p, uint32_t off, int size) {
  Sio *s = &p->sio;
  switch (off) {
    case 0x0: {   /* JOY_DATA */
      uint32_t v = s->rx_full ? s->rx : 0xFF;
      s->rx_full = false;
      return size == 1 ? v : v | (uint32_t)v << 8 | (uint32_t)v << 16 | (uint32_t)v << 24;
    }
    case 0x4: {   /* JOY_STAT */
      uint32_t st = 0x5 | (s->rx_full ? 2u : 0u) | (s->stat & 0x280u);
      return st;
    }
    case 0x8: return s->mode;
    case 0xA: return s->ctrl;
    case 0xE: return s->baud;
    default: return 0;
  }
}

void sio_write(PS1 *p, uint32_t off, int size, uint32_t v) {
  Sio *s = &p->sio;
  (void)size;
  switch (off) {
    case 0x0: {   /* JOY_DATA: send a byte */
      if (!(s->ctrl & 2)) { s->rx = 0xFF; s->rx_full = true; break; }   /* nothing selected */
      bool ack;
      s->rx = exchange(p, (uint8_t)v, &ack);
      s->rx_full = true;
      if (ack) s->ack_at = ((uint32_t)p->cpu.cycles + ACK_DELAY) | 1;   /* never 0 (= none) */
      break;
    }
    case 0x8: s->mode = (uint16_t)v; break;
    case 0xA:
      if (v & 0x40) {   /* reset */
        s->stat = 0;
        s->seq = 0;
        s->rx_full = false;
        s->ack_at = 0;
        s->ctrl = 0;
        break;
      }
      if (v & 0x10) s->stat &= ~0x200u;           /* acknowledge IRQ */
      if (!(v & 2)) { s->seq = 0; s->device = 0; } /* deselected: next exchange starts over */
      s->ctrl = (uint16_t)(v & ~0x50u);
      break;
    case 0xE: s->baud = (uint16_t)v; break;
    default: break;
  }
}

void sio_tick(PS1 *p) {
  Sio *s = &p->sio;
  if (s->ack_at && (uint32_t)p->cpu.cycles - s->ack_at < 0x80000000u) {
    s->ack_at = 0;
    s->stat |= 0x80;            /* /ACK low */
    if (s->ctrl & 0x1000) {
      s->stat |= 0x200;
      irq_raise(p, IRQ_PAD);
    }
  } else if (!s->ack_at) {
    s->stat &= ~0x80u;
  }
}
