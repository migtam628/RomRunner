/* CD drive, sound, memory card and controller checks: the registers are
 * driven the way a game drives them, against a disc image made here. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/ps1.h"

static int failures, checks;
#define CHECK(name, got, want)                                                                         \
  do {                                                                                                 \
    long long g_ = (long long)(got), w_ = (long long)(want);                                           \
    checks++;                                                                                          \
    if (g_ != w_) { failures++; printf("FAIL %-44s got %llx want %llx\n", name, g_, w_); }             \
  } while (0)

static PS1 *p;
static uint8_t resp[16];
static int resp_len;

static void run(uint32_t cycles) { for (uint32_t i = 0; i < cycles; i += 128) { p->cpu.cycles += 128; ps1_tick(p, 128); } }
static void cw(int index, int reg, uint8_t v) { bus_write(p, 0x1F801800, 1, (uint32_t)index); bus_write(p, 0x1F801800u + (uint32_t)reg, 1, v); }
static uint32_t cr(int reg) { uint32_t v; bus_read(p, 0x1F801800u + (uint32_t)reg, 1, &v); return v; }
static uint8_t bcd(int v) { return (uint8_t)(v / 10 << 4 | v % 10); }

/* Wait for the next interrupt, take its response and acknowledge it. */
static int wait_irq(uint32_t limit) {
  for (uint32_t t = 0; t < limit; t += 128) {
    bus_write(p, 0x1F801800, 1, 1);
    int f = cr(3) & 7;
    if (f) {
      resp_len = 0;
      while (cr(0) & 0x20) resp[resp_len++ & 15] = (uint8_t)cr(1);
      cw(1, 3, 0x1F);
      return f;
    }
    run(128);
  }
  return 0;
}
static int cmd(uint8_t c, int n, uint8_t a, uint8_t b, uint8_t d) {
  uint8_t v[3] = {a, b, d};
  for (int i = 0; i < n; i++) cw(0, 2, v[i]);
  cw(0, 1, c);
  return wait_irq(4000000);
}

#define DATA_SECTORS 400
#define AUDIO_SECTORS 200

/* Track 1: mode 2 data with XA audio on every eighth sector from 100 on;
 * track 2: CD audio, a 441 Hz square wave, after a two second gap. */
static void make_disc(const char *dir, char *cue, size_t n) {
  char path[600];
  snprintf(path, sizeof path, "%s/rrps1_test.bin", dir);
  FILE *f = fopen(path, "wb");
  for (int s = 0; s < DATA_SECTORS; s++) {
    uint8_t raw[2352] = {0};
    memset(raw + 1, 0xFF, 10);
    int a = s + 150;
    raw[12] = bcd(a / 4500); raw[13] = bcd(a / 75 % 60); raw[14] = bcd(a % 75); raw[15] = 2;
    bool xa = s >= 100 && s < 300 && s % 8 == 4;
    raw[16] = raw[20] = 1;
    raw[17] = raw[21] = xa ? 3 : 0;
    raw[18] = raw[22] = xa ? 0x64 : 0x08;
    raw[19] = raw[23] = xa ? 0x01 : 0;   /* stereo, 37.8 kHz, 4-bit */
    if (xa) {
      for (int g = 0; g < 18; g++) {
        uint8_t *b = raw + 24 + g * 128;
        for (int i = 0; i < 16; i++) b[i] = 0x00;   /* shift 0, filter 0: full scale nibbles */
        memset(b + 16, 0x33, 112);
      }
    } else {
      for (int i = 0; i < 2048; i++) raw[24 + i] = (uint8_t)(s * 7 + i);
      if (s == 4) memcpy(raw + 24, "          Licensed  by          Sony Computer Entertainment Euro pe   ", 70);
    }
    fwrite(raw, 1, 2352, f);
  }
  for (int i = 0; i < (150 + AUDIO_SECTORS) * 588; i++) {
    int16_t v = i < 150 * 588 ? 0 : (i / 50 & 1) ? 8000 : -8000;
    uint8_t b[4];
    wr16le(b, (uint16_t)v);
    wr16le(b + 2, (uint16_t)(v / 2));
    fwrite(b, 1, 4, f);
  }
  fclose(f);
  snprintf(cue, n, "%s/rrps1_test.cue", dir);
  f = fopen(cue, "w");
  fprintf(f, "FILE \"rrps1_test.bin\" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n"
             "  TRACK 02 AUDIO\r\n    INDEX 00 00:05:25\r\n    INDEX 01 00:07:25\r\n");
  fclose(f);
}

static void cd_tests(const char *dir) {
  char cue[700];
  make_disc(dir, cue, sizeof cue);
  p->disc = disc_open(cue);
  CHECK("disc opens", p->disc != NULL, 1);
  if (!p->disc) return;
  ps1_reset(p);
  CHECK("two tracks", disc_tracks(p->disc), 2);
  CHECK("track 2 start", disc_track_start(p->disc, 2), 550);
  CHECK("lead-out", disc_end(p->disc), 750);
  CHECK("region from the licence text", disc_region(p->disc), 'E');

  cw(1, 2, 0x1F);   /* all interrupts */
  p->i_stat = 0;
  CHECK("getstat: INT3", cmd(0x01, 0, 0, 0, 0), 3);
  CHECK("getstat: motor on", resp[0], 0x02);
  CHECK("IRQ2 raised", p->i_stat & IRQ_CDROM, IRQ_CDROM);
  CHECK("test 20: INT3", cmd(0x19, 1, 0x20, 0, 0), 3);
  CHECK("controller version", resp[0] << 8 | resp[3], 0x94C0);
  CHECK("init: INT3", cmd(0x0A, 0, 0, 0, 0), 3);
  CHECK("init: INT2", wait_irq(2000000), 2);
  CHECK("getid: INT3", cmd(0x1A, 0, 0, 0, 0), 3);
  CHECK("getid: INT2", wait_irq(2000000), 2);
  CHECK("getid: SCEE", resp[4] == 'S' && resp[7] == 'E' && resp[1] == 0, 1);
  CHECK("gettn", cmd(0x13, 0, 0, 0, 0) == 3 && resp[1] == 1 && resp[2] == 2, 1);
  CHECK("gettd 2", cmd(0x14, 1, 2, 0, 0) == 3 && resp[1] == 0 && resp[2] == 0x09, 1);
  CHECK("gettd 0 (lead-out)", cmd(0x14, 1, 0, 0, 0) == 3 && resp[2] == 0x12, 1);
  CHECK("bad command: INT5", cmd(0x5F, 0, 0, 0, 0), 5);
  CHECK("bad command: code 40", resp[1], 0x40);
  CHECK("missing parameter: code 20", cmd(0x02, 1, 0, 0, 0) == 5 ? resp[1] : 0, 0x20);
  CHECK("getlocl before reading fails", cmd(0x10, 0, 0, 0, 0), 5);

  /* Read sectors 20-24 at double speed, by DMA. */
  cmd(0x0E, 1, 0x80, 0, 0);
  CHECK("setloc", cmd(0x02, 3, 0x00, 0x02, 0x20), 3);
  CHECK("readn: INT3", cmd(0x06, 0, 0, 0, 0), 3);
  dma_write(p, 0x70, 0x0FEDCBA9u);
  bool data_ok = true;
  uint64_t t0 = 0, t1 = 0;
  for (int s = 20; s < 25; s++) {
    if (wait_irq(8000000) != 1) { data_ok = false; break; }
    if (s == 21) t0 = p->cpu.cycles;
    if (s == 24) t1 = p->cpu.cycles;
    cw(0, 3, 0x80);
    dma_write(p, 0x30, 0x1000);
    dma_write(p, 0x34, 512);
    dma_write(p, 0x38, 0x11000000);
    cw(0, 3, 0x00);
    for (int i = 0; i < 2048; i++) data_ok &= p->ram[0x1000 + i] == (uint8_t)(s * 7 + i);
  }
  CHECK("sectors arrive in order and intact", data_ok, 1);
  CHECK("double speed: 150 sectors a second", (t1 - t0) / 3 > 215000 && (t1 - t0) / 3 < 235000, 1);
  CHECK("getlocl: header of the last sector", cmd(0x10, 0, 0, 0, 0) == 3 && resp[1] == 0x02 && resp[3] == 2, 1);
  int f = cmd(0x09, 0, 0, 0, 0);
  while (f == 1) f = wait_irq(4000000);
  CHECK("pause: INT3", f, 3);
  CHECK("pause: INT2", wait_irq(4000000), 2);
  CHECK("stopped reading", cmd(0x01, 0, 0, 0, 0) == 3 ? resp[0] : 0, 0x02);

  /* Seeks: a good one, and one past the end. */
  cmd(0x02, 3, 0x00, 0x03, 0x00);
  CHECK("seekl: INT3 then INT2", cmd(0x15, 0, 0, 0, 0) * 10 + wait_irq(40000000), 32);
  CHECK("getlocl after a seek", cmd(0x10, 0, 0, 0, 0) == 3 && resp[1] == 0x03 && resp[2] == 0x00, 1);
  cmd(0x02, 3, 0x60, 0x00, 0x00);
  CHECK("seek off the disc: INT5", cmd(0x15, 0, 0, 0, 0) * 10 + wait_irq(400000000), 35);

  /* XA audio: channel 3 plays, data sectors still arrive. */
  p->audio_len = 0;
  bus_write(p, 0x1F801DAA, 2, 0xC001);
  bus_write(p, 0x1F801DB0, 2, 0x7FFF);
  bus_write(p, 0x1F801DB2, 2, 0x7FFF);
  bus_write(p, 0x1F801D80, 2, 0x3FFF);
  bus_write(p, 0x1F801D82, 2, 0x3FFF);
  cmd(0x0D, 2, 1, 3, 0);
  cmd(0x0E, 1, 0xC8, 0, 0);
  cmd(0x02, 3, 0x00, 0x03, 0x25);   /* sector 100 */
  cmd(0x1B, 0, 0, 0, 0);
  run(12000000);   /* back from the edge of the disc */
  int loud = 0, data = 0;
  for (int i = 0; i < 60; i++) {
    int k = wait_irq(600000);
    if (k == 1) data++;
    for (uint32_t j = 0; j < p->audio_len; j++) loud += p->audio[j][0] > 11000 && p->audio[j][0] < 12600;
    p->audio_len = 0;
  }
  CHECK("XA: audio plays at its level", loud > 10000, 1);
  CHECK("XA: data sectors in between", data >= 58, 1);
  f = cmd(0x09, 0, 0, 0, 0);
  while (f == 1) f = wait_irq(4000000);
  wait_irq(4000000);
  run(3000000);

  /* CD audio with position reports. */
  cmd(0x0E, 1, 0x05, 0, 0);
  CHECK("play track 2: INT3", cmd(0x03, 1, 2, 0, 0), 3);
  run(1300000);   /* the seek */
  p->audio_len = 0;
  run(700000);
  loud = 0;
  int right = 0;
  for (uint32_t j = 0; j < p->audio_len; j++) { loud += abs(p->audio[j][0]) > 7800; right += abs(p->audio[j][1]) > 3800 && abs(p->audio[j][1]) < 4100; }
  CHECK("CD audio plays, left", loud > 500, 1);
  CHECK("CD audio plays, right", right > 500, 1);
  CHECK("CD audio report: INT1", wait_irq(40000000), 1);
  CHECK("report names track 2", resp[1], 0x02);
  CHECK("stat says playing", resp[0] & 0x80, 0x80);
  disc_close(p->disc);
  p->disc = NULL;
  cmd(0x01, 0, 0, 0, 0);
}

static void spu_tests(void) {
  ps1_reset(p);
  /* A looping block: filter 0, shift 0, sample value 0x4000. */
  p->spu.ram[0x1000] = 0x00;
  p->spu.ram[0x1001] = 0x07;
  memset(p->spu.ram + 0x1002, 0x44, 14);
  bus_write(p, 0x1F801DAA, 2, 0xC000);
  bus_write(p, 0x1F801D80, 2, 0x3FFF);
  bus_write(p, 0x1F801D82, 2, 0x3FFF);
  bus_write(p, 0x1F801C00, 2, 0x3FFF);     /* left full, right half */
  bus_write(p, 0x1F801C02, 2, 0x1FFF);
  bus_write(p, 0x1F801C04, 2, 0x1000);     /* 44.1 kHz */
  bus_write(p, 0x1F801C06, 2, 0x1000 >> 3);
  bus_write(p, 0x1F801C08, 2, 0x000F);     /* fastest attack, sustain at full */
  bus_write(p, 0x1F801C0A, 2, 0x0000);
  bus_write(p, 0x1F801D88, 2, 1);
  p->audio_len = 0;
  run(768 * 900);
  int l = p->audio[800][0], r = p->audio[800][1];
  CHECK("voice plays at its level, left", l > 0x3E00 && l < 0x4080, 1);
  CHECK("voice plays at its level, right", r > 0x1E00 && r < 0x2080, 1);
  uint32_t v;
  bus_read(p, 0x1F801D9C, 2, &v);
  CHECK("ENDX: voice 0 looped", v & 1, 1);
  bus_read(p, 0x1F801C0C, 2, &v);
  CHECK("envelope at full", v, 0x7FFF);
  bus_write(p, 0x1F801D8C, 2, 1);          /* key off */
  p->audio_len = 0;
  run(768 * 200);
  CHECK("silence after release", p->audio[190][0], 0);
  /* The interrupt address. */
  p->i_stat = 0;
  bus_write(p, 0x1F801DA4, 2, 0x1000 >> 3);
  bus_write(p, 0x1F801DAA, 2, 0xC040);
  bus_write(p, 0x1F801D88, 2, 1);
  run(768 * 4);
  CHECK("SPU interrupt at its address", p->i_stat & IRQ_SPU, IRQ_SPU);
}

/* Exchange bytes with the device in slot 1. */
static uint8_t sio(uint8_t tx) {
  uint32_t v;
  bus_write(p, 0x1F801040, 1, tx);
  run(2000);
  bus_read(p, 0x1F801040, 1, &v);
  return (uint8_t)v;
}
static void sio_select(bool on) { bus_write(p, 0x1F80104A, 2, on ? 0x1003 : 0); }

static void card_tests(void) {
  ps1_reset(p);
  uint8_t sum = 0x01 ^ 0x23, reply = 0;
  sio_select(true);
  sio(0x81);
  CHECK("card: new-card flag", sio('W'), 0x08);
  CHECK("card: id", sio(0) << 8 | sio(0), 0x5A5D);
  sio(0x01); sio(0x23);
  for (int i = 0; i < 128; i++) { sio((uint8_t)(i * 3)); sum ^= (uint8_t)(i * 3); }
  sio(sum); sio(0); sio(0);
  reply = sio(0);
  sio_select(false);
  CHECK("card: write accepted", reply, 0x47);
  CHECK("card: written where asked", p->card[0][0x123 * 128 + 5], 15);
  sio_select(true);
  sio(0x81);
  CHECK("card: flag cleared by the write", sio('R'), 0x00);
  sio(0); sio(0); sio(0x01); sio(0x23); sio(0); sio(0);
  CHECK("card: sector confirmed", sio(0) << 8 | sio(0), 0x0123);
  bool same = true;
  for (int i = 0; i < 128; i++) same &= sio(0) == (uint8_t)(i * 3);
  CHECK("card: reads back", same, 1);
  CHECK("card: checksum", sio(0), sum);
  CHECK("card: good read", sio(0), 0x47);
  sio_select(false);

  /* DualShock: configuration mode turns the sticks on. */
  p->pad[0].stick[2] = 0x12;
  sio_select(true); sio(0x01); CHECK("pad: digital at first", sio(0x42), 0x41); sio(0); sio(0); sio(0); sio_select(false);
  sio_select(true); sio(0x01); sio(0x43); sio(0); sio(1); sio(0); sio_select(false);
  sio_select(true); sio(0x01); CHECK("pad: configuration id", sio(0x44), 0xF3); sio(0); sio(1); sio(3); sio(0); sio(0); sio(0); sio(0); sio_select(false);
  sio_select(true); sio(0x01); sio(0x43); sio(0); sio(0); sio(0); sio(0); sio(0); sio(0); sio(0); sio_select(false);
  sio_select(true); sio(0x01); CHECK("pad: analog id", sio(0x42), 0x73); sio(0); sio(0); sio(0); sio(0); sio(0);
  CHECK("pad: left stick x", sio(0), 0x12);
  sio_select(false);
}

int main(int argc, char **argv) {
  p = (PS1 *)calloc(1, sizeof(PS1));
  p->pad[0].connected = true;
  cd_tests(argc > 1 ? argv[1] : ".");
  spu_tests();
  card_tests();
  printf("system: %d/%d checks passed\n", checks - failures, checks);
  free(p);
  return failures ? 1 : 0;
}
