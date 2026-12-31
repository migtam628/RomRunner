/* CD-ROM drive and its controller (0x1F801800-1803).
 *
 * The CPU writes parameters and a command; the controller answers with up
 * to 16 response bytes and an interrupt type: INT3 acknowledge, INT2
 * complete, INT1 sector ready, INT4 end of track, INT5 error. The next
 * interrupt waits until the current one is acknowledged. Delays follow the
 * averages measured on a console (ps1-tests cdrom/timing).
 *
 * Audio: XA-ADPCM sectors and CD-DA tracks are decoded into a ring of
 * 44.1 kHz samples the SPU takes from (cd_audio_sample). */
#include <string.h>

#include "ps1.h"

enum { ST_ERROR = 0x01, ST_MOTOR = 0x02, ST_SEEKERR = 0x04, ST_IDERR = 0x08, ST_SHELL = 0x10, ST_READ = 0x20, ST_SEEK = 0x40, ST_PLAY = 0x80 };
enum { MODE_CDDA = 0x01, MODE_AUTOPAUSE = 0x02, MODE_REPORT = 0x04, MODE_FILTER = 0x08, MODE_RAW = 0x20, MODE_XA = 0x40, MODE_FAST = 0x80 };
enum { DRV_IDLE, DRV_SEEK, DRV_READ, DRV_PLAY };

#define SECTOR (CPU_HZ / 75)
#define ACK_CYCLES 46000

static uint8_t bcd(int32_t v) { return (uint8_t)((v / 10 % 10) << 4 | v % 10); }
static int32_t from_bcd(uint8_t v) { return (v >> 4) * 10 + (v & 15); }
static bool bcd_ok(uint8_t v) { return (v & 15) <= 9 && (v >> 4) <= 9; }
static int32_t sector_cycles(const Cd *c) { return (c->mode & MODE_FAST) ? SECTOR / 2 : SECTOR; }

/* ------------------------------------------------------------------ */
/* Interrupts and responses                                             */

static void push(Cd *c, int type, const uint8_t *data, int len) {
  if (type == 1)   /* a sector interrupt nobody took is replaced, not queued twice */
    for (int i = 0; i < c->q_len; i++) if (c->q[i].type == 1) return;
  if (c->q_len == CD_QUEUE) return;
  CdResponse *r = &c->q[c->q_len++];
  r->type = (uint8_t)type;
  r->len = (uint8_t)len;
  memcpy(r->data, data, (size_t)len);
}

static void push_stat(Cd *c, int type) { push(c, type, &c->stat, 1); }

static void push_error(Cd *c, uint8_t stat_bits, uint8_t code) {
  uint8_t e[2] = {(uint8_t)(c->stat | stat_bits), code};
  push(c, 5, e, 2);
}

static void deliver(PS1 *p) {
  Cd *c = &p->cd;
  if (!c->q_len || (c->irq_flag & 7) || c->gap > 0) return;
  CdResponse *r = &c->q[0];
  memcpy(c->resp, r->data, sizeof c->resp);
  c->resp_len = r->len;
  c->resp_pos = 0;
  c->irq_flag = (uint8_t)((c->irq_flag & 0x18) | r->type);
  c->q_len--;
  memmove(c->q, c->q + 1, sizeof c->q[0] * (size_t)c->q_len);
  if (c->irq_flag & c->irq_enable) irq_raise(p, IRQ_CDROM);
}

/* ------------------------------------------------------------------ */
/* Audio                                                                */

static void ring_put(Cd *c, int16_t l, int16_t r) {
  uint32_t next = (c->ring_w + 1) % CD_RING;
  if (next == c->ring_r) return;
  c->ring[c->ring_w][0] = l;
  c->ring[c->ring_w][1] = r;
  c->ring_w = next;
}

static int16_t sat16(int32_t v) { return (int16_t)(v < -32768 ? -32768 : v > 32767 ? 32767 : v); }

/* XA rates (37.8 / 18.9 kHz) to 44.1 kHz with a four-point cubic. */
static void resample(Cd *c, int16_t l, int16_t r, uint32_t rate) {
  for (int ch = 0; ch < 2; ch++) {
    for (int i = 0; i < 3; i++) c->hist[ch][i] = c->hist[ch][i + 1];
    c->hist[ch][3] = ch ? r : l;
  }
  while (c->phase < 44100) {
    int16_t out[2];
    int32_t t = (int32_t)((uint64_t)c->phase * 4096 / 44100);
    for (int ch = 0; ch < 2; ch++) {
      int32_t a = c->hist[ch][0], b = c->hist[ch][1], d = c->hist[ch][2], e = c->hist[ch][3];
      int64_t c3 = 3 * (b - d) + e - a, c2 = 2 * a - 5 * b + 4 * d - e, c1 = d - a;
      int64_t y = ((c3 * t >> 12) + c2) * t >> 12;
      y = (y + c1) * t >> 13;
      out[ch] = sat16(b + (int32_t)y);
    }
    ring_put(c, out[0], out[1]);
    c->phase += rate;
  }
  c->phase -= 44100;
}

static void xa_unit(Cd *c, const uint8_t *g, int unit, bool eight, int ch, int16_t out[28]) {
  static const int32_t f0[4] = {0, 60, 115, 98}, f1[4] = {0, 0, -52, -55};
  uint8_t h = g[4 + unit];
  int shift = h & 15, filter = (h >> 4) & 3;
  if (shift > (eight ? 8 : 12)) shift = 9;
  int32_t p1 = c->xa_prev[ch][0], p2 = c->xa_prev[ch][1];
  for (int i = 0; i < 28; i++) {
    int32_t s;
    if (eight) s = (int16_t)(g[16 + i * 4 + unit] << 8);
    else s = (int16_t)((g[16 + i * 4 + (unit >> 1)] >> ((unit & 1) * 4)) << 12);
    s = (s >> shift) + ((p1 * f0[filter] + p2 * f1[filter] + 32) >> 6);
    s = sat16(s);
    p2 = p1;
    p1 = s;
    out[i] = (int16_t)s;
  }
  c->xa_prev[ch][0] = p1;
  c->xa_prev[ch][1] = p2;
}

static void xa_sector(Cd *c, const uint8_t *raw) {
  uint8_t coding = raw[19];
  bool stereo = coding & 1, eight = (coding >> 4) & 1;
  uint32_t rate = (coding & 4) ? 18900 : 37800;
  int units = eight ? 4 : 8;
  int16_t a[28], b[28];
  for (int g = 0; g < 18; g++) {
    const uint8_t *group = raw + 24 + g * 128;
    for (int u = 0; u < units; u += stereo ? 2 : 1) {
      xa_unit(c, group, u, eight, 0, a);
      if (stereo) xa_unit(c, group, u + 1, eight, 1, b);
      for (int i = 0; i < 28; i++) resample(c, a[i], stereo ? b[i] : a[i], rate);
    }
  }
}

void cd_audio_sample(PS1 *p, int32_t *l, int32_t *r) {
  Cd *c = &p->cd;
  *l = *r = 0;
  if (c->ring_r == c->ring_w) return;
  int32_t a = c->ring[c->ring_r][0], b = c->ring[c->ring_r][1];
  c->ring_r = (c->ring_r + 1) % CD_RING;
  if (c->muted) return;
  *l = sat16((a * c->vol[0] + b * c->vol[3]) >> 7);
  *r = sat16((b * c->vol[2] + a * c->vol[1]) >> 7);
}

/* ------------------------------------------------------------------ */
/* The drive                                                            */

static void drive_stop(Cd *c) {
  c->drive = DRV_IDLE;
  c->ring_r = c->ring_w;   /* the sound stops with the drive */
  c->stat &= (uint8_t)~(ST_READ | ST_SEEK | ST_PLAY);
}

static int32_t seek_cycles(const Cd *c, int32_t to) {
  int32_t dist = to > c->pos ? to - c->pos : c->pos - to;
  return 300000 + dist * 40;
}

static void start_seek(Cd *c, int then) {
  drive_stop(c);
  if (!c->setloc_pending && then != DRV_IDLE) {   /* carry on from here */
    c->after_seek = then;
    c->drive = DRV_SEEK;
    c->drive_left = sector_cycles(c);
    return;
  }
  int32_t to = c->setloc;
  c->setloc_pending = false;
  c->drive_left = seek_cycles(c, to);
  c->pos = to;
  c->after_seek = then;
  c->drive = DRV_SEEK;
  c->stat |= ST_SEEK;
}

static void seek_done(PS1 *p) {
  Cd *c = &p->cd;
  c->stat &= (uint8_t)~ST_SEEK;
  if (c->pos > disc_end(p->disc) + 150) {   /* off the disc */
    drive_stop(c);
    c->header_ok = false;
    push_error(c, ST_SEEKERR, 0x04);
    return;
  }
  uint8_t raw[2352];
  if (c->after_seek == DRV_IDLE) {
    drive_stop(c);
    if (!c->seek_phys || !disc_track_audio(p->disc, disc_track_at(p->disc, c->pos))) {
      disc_read(p->disc, c->pos, raw);
      memcpy(c->header, raw + 12, 8);
      c->header_ok = true;
    }
    push_stat(c, 2);
    return;
  }
  c->drive = c->after_seek;
  c->stat |= c->drive == DRV_READ ? ST_READ : ST_PLAY;
  c->drive_left = sector_cycles(c);
}

static void read_sector(PS1 *p) {
  Cd *c = &p->cd;
  uint8_t raw[2352];
  if (c->pos >= disc_end(p->disc)) {
    drive_stop(c);
    push_error(c, ST_ERROR, 0x04);
    return;
  }
  bool audio = disc_track_audio(p->disc, disc_track_at(p->disc, c->pos));
  disc_read(p->disc, c->pos++, raw);
  if (!audio) { memcpy(c->header, raw + 12, 8); c->header_ok = true; }
  /* Mode 2 sectors marked audio + real time belong to XA playback. */
  if (!audio && raw[15] == 2 && (raw[18] & 0x44) == 0x44 && (c->mode & (MODE_XA | MODE_FILTER))) {
    bool match = !(c->mode & MODE_FILTER) || (raw[16] == c->filter_file && raw[17] == c->filter_channel);
    if (!match) return;
    if (c->mode & MODE_XA) { xa_sector(c, raw); return; }
  }
  memcpy(c->sector, raw, sizeof c->sector);
  push_stat(c, 1);
}

/* Position within the track and on the disc, as subchannel Q has it. */
static void position(PS1 *p, uint8_t out[8]) {
  int32_t pos = p->cd.pos;
  int track = pos < 0 ? 1 : disc_track_at(p->disc, pos);
  int32_t rel = pos - (track == 0xAA ? disc_end(p->disc) : disc_track_start(p->disc, track));
  int32_t a = pos + 150;
  out[0] = track == 0xAA ? 0xAA : bcd(track);
  out[1] = rel < 0 ? 0 : 1;
  if (rel < 0) rel = -rel;
  out[2] = bcd(rel / 4500); out[3] = bcd(rel / 75 % 60); out[4] = bcd(rel % 75);
  out[5] = bcd(a / 4500); out[6] = bcd(a / 75 % 60); out[7] = bcd(a % 75);
}

static void play_sector(PS1 *p) {
  Cd *c = &p->cd;
  uint8_t raw[2352], q[8];
  int track = disc_track_at(p->disc, c->pos);
  if (track == 0xAA || ((c->mode & MODE_AUTOPAUSE) && c->play_track && track != c->play_track)) {
    drive_stop(c);
    push_stat(c, 4);   /* end of the track or the disc */
    return;
  }
  c->play_track = track;
  position(p, q);
  bool audio = disc_track_audio(p->disc, track);
  disc_read(p->disc, c->pos++, raw);
  int32_t peak = 0;
  if (audio)
    for (int i = 0; i < 588; i++) {
      int16_t l = (int16_t)rd16le(raw + i * 4), r = (int16_t)rd16le(raw + i * 4 + 2);
      int32_t m = l < 0 ? -l : l;
      if (m > peak) peak = m;
      ring_put(c, l, r);
    }
  if ((c->mode & MODE_REPORT) && !(q[7] & 15)) {   /* every ten sectors, absolute and relative in turn */
    bool rel = (q[7] >> 4) & 1;
    if (peak > 0x7FFF) peak = 0x7FFF;
    uint8_t r[8] = {c->stat, q[0], q[1], rel ? q[2] : q[5], rel ? (uint8_t)(q[3] | 0x80) : q[6], rel ? q[4] : q[7],
                    (uint8_t)peak, (uint8_t)(peak >> 8)};
    push(c, 1, r, 8);
  }
}

/* ------------------------------------------------------------------ */
/* Commands                                                             */

static void second(Cd *c, int kind, int32_t cycles) { c->second = kind; c->second_left = cycles; }

static void command(PS1 *p, uint8_t cmd) {
  Cd *c = &p->cd;
  const uint8_t *a = c->run_param;
  int n = c->run_params;
  static const int8_t want[0x20] = {-1, 0, 3, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0, 0, 0, 1, 0, 1, 0, 0, -1, -1, -1, 0, 0, -1, -1, 0, -1};
  if (cmd >= 0x20 || want[cmd] == -1) {
    if (cmd != 0x03 && cmd != 0x19) { push_error(c, ST_ERROR, 0x40); return; }
  } else if (want[cmd] != n) {
    push_error(c, ST_ERROR, 0x20);
    return;
  }
  bool needs_disc = cmd == 0x03 || (cmd >= 0x04 && cmd <= 0x07) || (cmd >= 0x10 && cmd <= 0x16) || cmd == 0x1B || cmd == 0x1E;
  if (needs_disc && !p->disc) { push_error(c, ST_ERROR, 0x80); return; }

  switch (cmd) {
    case 0x01:                                         /* Getstat */
      push_stat(c, 3);
      if (p->disc) c->stat &= (uint8_t)~ST_SHELL;      /* the lid bit stays until it's been read */
      break;
    case 0x02:                                         /* Setloc */
      if (!bcd_ok(a[0]) || !bcd_ok(a[1]) || !bcd_ok(a[2]) || a[1] >= 0x60 || a[2] >= 0x75) { push_error(c, ST_ERROR, 0x10); break; }
      c->setloc = (from_bcd(a[0]) * 60 + from_bcd(a[1])) * 75 + from_bcd(a[2]) - 150;
      c->setloc_pending = true;
      push_stat(c, 3);
      break;
    case 0x03: {                                       /* Play [track] */
      push_stat(c, 3);
      int track = n ? from_bcd(a[0]) : 0;
      if (track) { c->setloc = disc_track_start(p->disc, track <= disc_tracks(p->disc) ? track : 1); c->setloc_pending = true; }
      c->play_track = 0;
      start_seek(c, DRV_PLAY);
      break;
    }
    case 0x04: case 0x05:                              /* Forward, Backward */
      c->pos += cmd == 0x04 ? 150 : -150;
      if (c->pos < 0) c->pos = 0;
      push_stat(c, 3);
      break;
    case 0x06: case 0x1B:                              /* ReadN, ReadS */
      push_stat(c, 3);
      if (c->drive == DRV_READ && !c->setloc_pending) break;   /* already reading */
      start_seek(c, DRV_READ);
      break;
    case 0x07: c->stat |= ST_MOTOR; push_stat(c, 3); second(c, 0x07, 400000); break;    /* MotorOn */
    case 0x08:                                         /* Stop */
      push_stat(c, 3);
      drive_stop(c);
      c->stat &= (uint8_t)~ST_MOTOR;
      c->pos = 0;
      second(c, 0x08, 800000);
      break;
    case 0x09: {                                       /* Pause */
      bool busy = c->drive != DRV_IDLE;
      push_stat(c, 3);
      drive_stop(c);
      second(c, 0x09, busy ? 1010000 : 8000);
      break;
    }
    case 0x0A:                                         /* Init */
      drive_stop(c);
      c->mode = MODE_RAW;
      c->stat |= ST_MOTOR;
      c->muted = false;
      c->setloc_pending = false;
      push_stat(c, 3);
      second(c, 0x0A, 480000);
      break;
    case 0x0B: c->muted = true; push_stat(c, 3); break;     /* Mute */
    case 0x0C: c->muted = false; push_stat(c, 3); break;    /* Demute */
    case 0x0D: c->filter_file = a[0]; c->filter_channel = a[1]; push_stat(c, 3); break;   /* Setfilter */
    case 0x0E: c->mode = a[0]; push_stat(c, 3); break;      /* Setmode */
    case 0x0F: {                                       /* Getparam */
      uint8_t r[5] = {c->stat, c->mode, 0, c->filter_file, c->filter_channel};
      push(c, 3, r, 5);
      break;
    }
    case 0x10:                                         /* GetlocL: the last data sector's header */
      if (!c->header_ok || c->drive == DRV_SEEK) push_error(c, ST_ERROR, 0x80);
      else push(c, 3, c->header, 8);
      break;
    case 0x11: {                                       /* GetlocP */
      uint8_t r[8];
      position(p, r);
      push(c, 3, r, 8);
      break;
    }
    case 0x12:                                         /* SetSession */
      push_stat(c, 3);
      second(c, a[0] == 1 ? 0x12 : 0x112, 1000000);
      break;
    case 0x13: {                                       /* GetTN */
      uint8_t r[3] = {c->stat, 1, bcd(disc_tracks(p->disc))};
      push(c, 3, r, 3);
      break;
    }
    case 0x14: {                                       /* GetTD */
      int t = from_bcd(a[0]);
      if (!bcd_ok(a[0]) || t > disc_tracks(p->disc)) { push_error(c, ST_ERROR, 0x10); break; }
      int32_t at = disc_track_start(p->disc, t) + 150;
      uint8_t r[3] = {c->stat, bcd(at / 4500), bcd(at / 75 % 60)};
      push(c, 3, r, 3);
      break;
    }
    case 0x15: case 0x16:                              /* SeekL, SeekP */
      push_stat(c, 3);
      c->seek_phys = cmd == 0x16;
      if (!c->setloc_pending) c->setloc = c->pos;
      start_seek(c, DRV_IDLE);
      break;
    case 0x19: {                                       /* Test */
      static const uint8_t version[4] = {0x94, 0x09, 0x19, 0xC0};
      uint8_t zero[2] = {0, 0};
      if (n == 1 && a[0] == 0x20) push(c, 3, version, 4);
      else if (n == 1 && a[0] == 0x04) push_stat(c, 3);
      else if (n == 1 && a[0] == 0x05) push(c, 3, zero, 2);
      else push_error(c, ST_ERROR, n ? 0x10 : 0x20);
      break;
    }
    case 0x1A: push_stat(c, 3); second(c, 0x1A, 19000); break;       /* GetID */
    case 0x1E: push_stat(c, 3); second(c, 0x1E, 16000000); break;    /* ReadTOC */
    default: push_error(c, ST_ERROR, 0x40); break;
  }
}

static void second_done(PS1 *p, int kind) {
  Cd *c = &p->cd;
  if (kind == 0x1A) {
    if (!p->disc) { uint8_t r[8] = {0x08, 0x40, 0, 0, 0, 0, 0, 0}; push(c, 5, r, 8); return; }
    if (disc_track_audio(p->disc, 1)) { uint8_t r[8] = {0x0A, 0x90, 0, 0, 0, 0, 0, 0}; push(c, 5, r, 8); return; }
    uint8_t r[8] = {c->stat, 0x00, 0x20, 0x00, 'S', 'C', 'E', (uint8_t)disc_region(p->disc)};
    push(c, 2, r, 8);
    return;
  }
  if (kind == 0x112) { push_error(c, ST_SEEKERR, 0x40); return; }   /* only one session */
  push_stat(c, 2);
}

/* ------------------------------------------------------------------ */
/* Registers and time                                                   */

void cd_reset(PS1 *p) {
  Cd *c = &p->cd;
  memset(c, 0, sizeof *c);
  c->stat = p->disc ? ST_MOTOR : ST_SHELL;
  c->mode = MODE_RAW;
  c->vol[0] = c->vol[2] = 0x80;
  c->next_vol[0] = c->next_vol[2] = 0x80;
}

void cd_tick(PS1 *p, int32_t cycles) {
  Cd *c = &p->cd;
  if (c->gap > 0) c->gap -= cycles;
  if (c->busy) {
    c->ack_left -= cycles;
    if (c->ack_left <= 0) { c->busy = false; command(p, c->cmd); }
  }
  if (c->second) {
    c->second_left -= cycles;
    if (c->second_left <= 0) { int k = c->second; c->second = 0; second_done(p, k); }
  }
  if (c->drive != DRV_IDLE) {
    c->drive_left -= cycles;
    while (c->drive_left <= 0 && c->drive != DRV_IDLE) {
      if (c->drive == DRV_SEEK) { seek_done(p); break; }
      c->drive_left += sector_cycles(c);
      if (c->drive == DRV_READ) read_sector(p);
      else { play_sector(p); if (c->drive == DRV_PLAY) c->drive_left += SECTOR - sector_cycles(c); }
    }
  }
  deliver(p);
}

static uint8_t data_byte(Cd *c) {
  if (c->data_pos >= c->data_len) return 0;
  return c->data[c->data_pos++];
}

uint32_t cdrom_dma_word(PS1 *p) {
  uint32_t v = 0;
  for (int i = 0; i < 4; i++) v |= (uint32_t)data_byte(&p->cd) << (i * 8);
  return v;
}

uint32_t cdrom_read(PS1 *p, uint32_t off, int size) {
  Cd *c = &p->cd;
  switch (off) {
    case 0:
      return c->index | (c->params == 0 ? 0x08u : 0) | (c->params < 16 ? 0x10u : 0) | (c->resp_pos < c->resp_len ? 0x20u : 0) |
             (c->data_pos < c->data_len ? 0x40u : 0) | (c->busy ? 0x80u : 0);
    case 1: return c->resp_pos < c->resp_len ? c->resp[c->resp_pos++] : 0;
    case 2: {
      uint32_t v = 0;
      for (int i = 0; i < size; i++) v |= (uint32_t)data_byte(c) << (i * 8);
      return v;
    }
    default: return (c->index & 1) ? (c->irq_flag | 0xE0u) : (c->irq_enable | 0xE0u);
  }
}

void cdrom_write(PS1 *p, uint32_t off, uint32_t v32) {
  Cd *c = &p->cd;
  uint8_t v = (uint8_t)v32;
  if (off == 0) { c->index = v & 3; return; }
  switch (off * 4 + c->index) {
    case 4:                                            /* command */
      c->cmd = v;
      memcpy(c->run_param, c->param, sizeof c->param);
      c->run_params = c->params;
      c->params = 0;
      c->busy = true;
      c->ack_left = v == 0x0A ? 75000 : ACK_CYCLES;
      break;
    case 7: c->next_vol[2] = v; break;                 /* right CD to right */
    case 8: if (c->params < 16) c->param[c->params++] = v; break;
    case 9:
      c->irq_enable = v & 0x1F;
      if (c->irq_flag & c->irq_enable) irq_raise(p, IRQ_CDROM);
      break;
    case 10: c->next_vol[0] = v; break;                /* left CD to left */
    case 11: c->next_vol[3] = v; break;                /* right CD to left */
    case 12:                                           /* request: bit 7 loads the data FIFO */
      if (v & 0x80) {
        if (c->data_pos >= c->data_len) {
          bool raw = c->mode & MODE_RAW;
          c->data_len = raw ? 0x924 : 0x800;
          c->data_pos = 0;
          memcpy(c->data, c->sector + (raw ? 12 : 24), c->data_len);
        }
      } else {
        c->data_pos = c->data_len = 0;
      }
      break;
    case 13:                                           /* acknowledge */
      if ((c->irq_flag & 7) && !(c->irq_flag & ~v & 7)) c->gap = 1000;
      c->irq_flag &= (uint8_t)~(v & 0x1F);
      if (v & 0x40) c->params = 0;
      break;
    case 14: c->next_vol[1] = v; break;                /* left CD to right */
    case 15:
      if (v & 0x20) memcpy(c->vol, c->next_vol, sizeof c->vol);
      break;
    default: break;                                    /* sound map: not used by games */
  }
}
