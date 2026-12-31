/* SPU: 24 ADPCM voices with envelopes and pitch modulation, noise, reverb,
 * CD audio input and the 512 KB of sound memory. One stereo sample every
 * 768 CPU cycles (44.1 kHz).
 *
 * Voice registers (16 bytes each): 0/2 volume, 4 pitch, 6 start, 8/A ADSR,
 * C envelope level, E repeat address. Control registers from 0x1F801D80. */
#include <math.h>
#include <string.h>

#include "ps1.h"

#define SAMPLE_CYCLES 768
enum { CNT_CD = 0x01, CNT_CD_REVERB = 0x04, CNT_IRQ = 0x40, CNT_REVERB = 0x80, CNT_UNMUTE = 0x4000, CNT_ON = 0x8000 };
enum { ENV_OFF, ENV_ATTACK, ENV_DECAY, ENV_SUSTAIN, ENV_RELEASE };

/* Register indices (halfwords from 0x1F801C00). */
#define REG(addr) (((addr) - 0xC00) >> 1)
enum {
  R_MAINL = REG(0xD80), R_MAINR, R_REVL, R_REVR, R_KON, R_KON_HI, R_KOFF, R_KOFF_HI, R_PMON, R_PMON_HI, R_NON, R_NON_HI,
  R_EON, R_EON_HI, R_ENDX, R_ENDX_HI, R_MBASE = REG(0xDA2), R_IRQ, R_ADDR, R_FIFO, R_CNT, R_DTC, R_STAT, R_CDL, R_CDR,
  R_CURL = REG(0xDB8), R_CURR, R_REVERB = REG(0xDC0),
};
/* Reverb registers, in order from 0x1F801DC0. */
enum { dAPF1, dAPF2, vIIR, vCOMB1, vCOMB2, vCOMB3, vCOMB4, vWALL, vAPF1, vAPF2, mLSAME, mRSAME, mLCOMB1, mRCOMB1, mLCOMB2, mRCOMB2,
       dLSAME, dRSAME, mLDIFF, mRDIFF, mLCOMB3, mRCOMB3, mLCOMB4, mRCOMB4, dLDIFF, dRDIFF, mLAPF1, mRAPF1, mLAPF2, mRAPF2, vLIN, vRIN };

static inline int32_t sat(int32_t v) { return v < -32768 ? -32768 : v > 32767 ? 32767 : v; }
static inline uint32_t reg32(const Spu *s, int r) { return s->reg[r] | (uint32_t)s->reg[r + 1] << 16; }

/* ------------------------------------------------------------------ */
/* Sound memory                                                         */

static inline void irq_check(PS1 *p, uint32_t addr, uint32_t len) {
  Spu *s = &p->spu;
  if (!(s->reg[R_CNT] & CNT_IRQ)) return;
  uint32_t at = (uint32_t)s->reg[R_IRQ] << 3;
  if (at >= addr && at < addr + len && !s->irq) {
    s->irq = true;
    irq_raise(p, IRQ_SPU);
  }
}

static uint16_t ram_get(PS1 *p, uint32_t a) { a &= SPU_RAM - 2; irq_check(p, a, 2); return rd16le(p->spu.ram + a); }
static void ram_put(PS1 *p, uint32_t a, uint16_t v) { a &= SPU_RAM - 2; irq_check(p, a, 2); wr16le(p->spu.ram + a, v); }

static void transfer_in(PS1 *p, uint16_t v) {
  Spu *s = &p->spu;
  ram_put(p, s->addr, v);
  s->addr = (s->addr + 2) & (SPU_RAM - 1);
}

void spu_dma_write(PS1 *p, uint32_t v) { transfer_in(p, (uint16_t)v); transfer_in(p, (uint16_t)(v >> 16)); }
uint32_t spu_dma_read(PS1 *p) {
  Spu *s = &p->spu;
  uint32_t v = ram_get(p, s->addr) | (uint32_t)ram_get(p, s->addr + 2) << 16;
  s->addr = (s->addr + 4) & (SPU_RAM - 1);
  return v;
}

bool spu_wants_dma(const PS1 *p) { return p->spu.reg[R_CNT] & 0x20; }

/* ------------------------------------------------------------------ */
/* Envelopes                                                            */

/* One step of an envelope or volume sweep. rate: 5-bit shift and 2-bit step. */
static void env_step(int32_t *level, uint32_t *count, int shift, int step, bool exp, bool down) {
  int32_t inc = down ? -8 + step : 7 - step;
  uint32_t tick = 0x8000;
  if (shift < 11) inc *= 1 << (11 - shift);
  else tick >>= shift - 11;
  if (shift == 31 && step == 3 && !down) tick = 0;
  if (exp && !down && *level > 0x6000) {
    if (shift < 10) inc /= 4;
    else if (shift >= 11) tick /= 4;
    else { inc /= 4; }
  }
  if (exp && down) inc = (inc * *level) >> 15;
  if (!tick && !(shift == 31 && step == 3)) tick = 1;
  *count += tick;
  if (!(*count & 0x8000)) return;
  *count = 0;
  int32_t v = *level + inc;
  *level = v < 0 ? 0 : v > 0x7FFF ? 0x7FFF : v;
}

static void voice_env(Spu *s, int i) {
  Voice *v = &s->v[i];
  uint16_t lo = s->reg[i * 8 + 4], hi = s->reg[i * 8 + 5];
  int32_t sustain = ((lo & 15) + 1) * 0x800;
  switch (v->phase) {
    case ENV_ATTACK:
      env_step(&v->env, &v->env_count, (lo >> 10) & 31, (lo >> 8) & 3, lo >> 15, false);
      if (v->env >= 0x7FFF) { v->phase = ENV_DECAY; v->env_count = 0; }
      break;
    case ENV_DECAY:
      env_step(&v->env, &v->env_count, (lo >> 4) & 15, 0, true, true);
      if (v->env <= sustain) { v->phase = ENV_SUSTAIN; v->env_count = 0; }
      break;
    case ENV_SUSTAIN:
      env_step(&v->env, &v->env_count, (hi >> 8) & 31, (hi >> 6) & 3, hi >> 15, (hi >> 14) & 1);
      break;
    case ENV_RELEASE:
      env_step(&v->env, &v->env_count, hi & 31, 0, (hi >> 5) & 1, true);
      if (v->env == 0) v->phase = ENV_OFF;
      break;
    default: break;
  }
  s->reg[i * 8 + 6] = (uint16_t)v->env;
}

/* Volume registers are a fixed level, or a sweep when bit 15 is set. */
static int32_t volume(uint16_t r, Sweep *w) {
  if (!(r & 0x8000)) { w->level = (int16_t)(r << 1); return w->level; }
  bool neg = r & 0x1000;
  int32_t mag = w->level < 0 ? -w->level : w->level;
  if (mag > 0x7FFF) mag = 0x7FFF;
  env_step(&mag, &w->count, (r >> 2) & 31, r & 3, (r >> 14) & 1, (r >> 13) & 1);
  w->level = neg ? -mag : mag;
  return w->level;
}

/* ------------------------------------------------------------------ */
/* Voices                                                               */

/* The interpolation kernel spans four samples in 256 steps: a windowed
 * sinc whose centre matches the chip's documented peak (0x59B3) and whose
 * four taps always add up to unity gain (0x7F80). */
static int16_t gauss[512];
static void build_gauss(void) {
  if (gauss[511]) return;
  const double pi = 3.14159265358979323846;
  double lo = 0.2, hi = 1.0, t[512];
  for (int iter = 0; iter < 40; iter++) {
    double cut = (lo + hi) / 2;
    for (int n = 0; n < 512; n++) {
      double x = (n + 0.5) / 256.0;   /* distance from the centre in samples */
      double w = 0.42 + 0.5 * cos(pi * x / 2) + 0.08 * cos(pi * x);
      t[511 - n] = sin(pi * x * cut) / (pi * x) * w;
    }
    for (int f = 0; f < 128; f++) {
      double sum = t[f] + t[f + 256] + t[511 - f] + t[255 - f];
      double k = 0x7F80 / sum;
      t[f] *= k; t[f + 256] *= k; t[511 - f] *= k; t[255 - f] *= k;
    }
    if (t[511] > 0x59B3) hi = cut; else lo = cut;
  }
  for (int n = 0; n < 512; n++) gauss[n] = (int16_t)lrint(t[n]);
}

static void decode_block(PS1 *p, int i) {
  static const int32_t f0[5] = {0, 60, 115, 98, 122}, f1[5] = {0, 0, -52, -55, -60};
  Spu *s = &p->spu;
  Voice *v = &s->v[i];
  uint32_t a = v->addr & (SPU_RAM - 16);
  const uint8_t *b = s->ram + a;
  irq_check(p, a, 16);
  int shift = b[0] & 15, filter = (b[0] >> 4) & 7;
  uint8_t flags = b[1];
  if (shift > 12) shift = 9;
  if (filter > 4) filter = 4;
  for (int k = 0; k < 3; k++) v->smp[k] = v->smp[28 + k];   /* the kernel reaches back three samples */
  int32_t p1 = v->prev[0], p2 = v->prev[1];
  for (int n = 0; n < 28; n++) {
    int32_t t = (int16_t)((b[2 + n / 2] >> ((n & 1) * 4)) << 12);
    t = sat((t >> shift) + ((p1 * f0[filter] + p2 * f1[filter] + 32) >> 6));
    p2 = p1;
    p1 = t;
    v->smp[3 + n] = (int16_t)t;
  }
  v->prev[0] = p1;
  v->prev[1] = p2;
  if ((flags & 4) && !v->repeat_set) s->reg[i * 8 + 7] = (uint16_t)(a >> 3);
  v->addr = (a + 16) & (SPU_RAM - 1);
  if (flags & 1) {
    s->reg[R_ENDX + (i >> 4)] |= (uint16_t)(1u << (i & 15));
    v->addr = (uint32_t)s->reg[i * 8 + 7] << 3;
    if (!(flags & 2)) {   /* the sample is over */
      v->phase = ENV_OFF;
      v->env = 0;
    }
  }
}

static void key_on(PS1 *p, int i) {
  Spu *s = &p->spu;
  Voice *v = &s->v[i];
  v->addr = (uint32_t)s->reg[i * 8 + 3] << 3;
  v->phase = ENV_ATTACK;
  v->env = 0;
  v->env_count = 0;
  v->pos = 0;
  v->repeat_set = false;
  v->prev[0] = v->prev[1] = 0;
  memset(v->smp, 0, sizeof v->smp);
  s->reg[i * 8 + 7] = (uint16_t)(v->addr >> 3);
  s->reg[R_ENDX + (i >> 4)] &= (uint16_t)~(1u << (i & 15));
  decode_block(p, i);
}

static int32_t voice_sample(PS1 *p, int i, bool noise, bool modulate) {
  Spu *s = &p->spu;
  Voice *v = &s->v[i];
  int32_t out;
  if (noise) {
    out = (int16_t)s->noise;
  } else {
    uint32_t n = v->pos >> 12, f = (v->pos >> 4) & 0xFF;
    const int16_t *q = v->smp + n;
    out = (gauss[255 - f] * q[0]) >> 15;
    out += (gauss[511 - f] * q[1]) >> 15;
    out += (gauss[256 + f] * q[2]) >> 15;
    out += (gauss[f] * q[3]) >> 15;
  }
  out = (out * v->env) >> 15;
  int32_t step = s->reg[i * 8 + 2];
  if (modulate) step = (((int16_t)step * (s->v[i - 1].out + 0x8000)) >> 15) & 0xFFFF;
  if (step > 0x4000) step = 0x4000;
  v->pos += (uint32_t)step;
  while (v->pos >= 28 << 12) {
    v->pos -= 28 << 12;
    if (v->phase != ENV_OFF || (s->reg[R_CNT] & CNT_IRQ)) decode_block(p, i);
  }
  voice_env(s, i);
  v->out = out;
  return out;
}

static void noise_step(Spu *s) {
  uint32_t cnt = s->reg[R_CNT];
  int step = 4 + ((cnt >> 8) & 3), shift = (cnt >> 10) & 15;
  s->noise_timer -= step;
  if (s->noise_timer >= 0) return;
  uint32_t l = s->noise;
  uint32_t parity = ((l >> 15) ^ (l >> 12) ^ (l >> 11) ^ (l >> 10) ^ 1) & 1;
  s->noise = (uint16_t)(l << 1 | parity);
  s->noise_timer += 0x20000 >> shift;
  if (s->noise_timer < 0) s->noise_timer += 0x20000 >> shift;
}

/* ------------------------------------------------------------------ */
/* Reverb (runs at 22.05 kHz)                                           */

static uint32_t rev_addr(Spu *s, int32_t off) {
  uint32_t base = (uint32_t)s->reg[R_MBASE] << 3, size = SPU_RAM - base;
  int64_t a = (int64_t)s->rev_pos - base + off;
  a %= (int64_t)size;
  if (a < 0) a += size;
  return (base + (uint32_t)a) & (SPU_RAM - 2);
}
static int32_t rr(PS1 *p, int r, int32_t extra) {
  return (int16_t)ram_get(p, rev_addr(&p->spu, (int32_t)p->spu.reg[R_REVERB + r] * 8 + extra));
}
static void rw(PS1 *p, int r, int32_t v) {
  if (p->spu.reg[R_CNT] & CNT_REVERB) ram_put(p, rev_addr(&p->spu, (int32_t)p->spu.reg[R_REVERB + r] * 8), (uint16_t)sat(v));
}
#define V(r) ((int32_t)(int16_t)s->reg[R_REVERB + (r)])
#define MUL(a, b) (((a) * (b)) >> 15)

/* One side: ch 0 left, 1 right (registers come in left/right pairs). */
static int32_t reverb_side(PS1 *p, int ch, int32_t in) {
  Spu *s = &p->spu;
  in = MUL(V(vLIN + ch), in);
  int32_t same = rr(p, mLSAME + ch, -2), diff = rr(p, mLDIFF + ch, -2);
  int32_t a = sat(in + MUL(rr(p, dLSAME + ch, 0), V(vWALL)) - same);
  rw(p, mLSAME + ch, MUL(a, V(vIIR)) + same);
  a = sat(in + MUL(rr(p, dLDIFF + (ch ^ 1), 0), V(vWALL)) - diff);
  rw(p, mLDIFF + ch, MUL(a, V(vIIR)) + diff);
  int32_t out = sat(MUL(V(vCOMB1), rr(p, mLCOMB1 + ch, 0)) + MUL(V(vCOMB2), rr(p, mLCOMB2 + ch, 0)) +
                    MUL(V(vCOMB3), rr(p, mLCOMB3 + ch, 0)) + MUL(V(vCOMB4), rr(p, mLCOMB4 + ch, 0)));
  static const int m[2] = {mLAPF1, mLAPF2}, d[2] = {dAPF1, dAPF2}, g[2] = {vAPF1, vAPF2};
  for (int k = 0; k < 2; k++) {   /* two all-pass filters */
    int32_t old = rr(p, m[k] + ch, -(int32_t)s->reg[R_REVERB + d[k]] * 8);
    out = sat(out - MUL(V(g[k]), old));
    rw(p, m[k] + ch, out);
    out = sat(MUL(out, V(g[k])) + old);
  }
  return MUL(out, (int32_t)(int16_t)s->reg[R_REVL + ch]);
}

/* Half-band filter between 44.1 and 22.05 kHz (39 taps, odd ones zero but the centre). */
static const int16_t half[20] = {-1, 2, -10, 35, -103, 266, -616, 1332, -2960, 10246, 10246, -2960, 1332, -616, 266, -103, 35, -10, 2, -1};

static void reverb(PS1 *p, int32_t inl, int32_t inr, int32_t *l, int32_t *r) {
  Spu *s = &p->spu;
  uint32_t w = s->rev_w;
  s->rev_in[0][w] = (int16_t)sat(inl);
  s->rev_in[1][w] = (int16_t)sat(inr);
  if (w & 1) {
    for (int ch = 0; ch < 2; ch++) {
      int32_t sum = 0x4000 * s->rev_in[ch][(w - 19) & 63];
      for (int k = 0; k < 20; k++) sum += half[k] * s->rev_in[ch][(w - (uint32_t)k * 2) & 63];
      s->rev_out[ch][(w >> 1) & 31] = (int16_t)sat(reverb_side(p, ch, sat(sum >> 15)));
    }
    s->rev_pos += 2;
    uint32_t base = (uint32_t)s->reg[R_MBASE] << 3;
    if (s->rev_pos >= SPU_RAM || s->rev_pos < base) s->rev_pos = base;
  }
  int32_t out[2];
  for (int ch = 0; ch < 2; ch++) {
    if (w & 1) {
      int32_t sum = 0;
      for (int k = 0; k < 20; k++) sum += half[k] * s->rev_out[ch][((w >> 1) - (uint32_t)k) & 31];
      out[ch] = sat(sum >> 14);
    } else {
      out[ch] = s->rev_out[ch][((w >> 1) - 10) & 31];
    }
  }
  s->rev_w = (w + 1) & 63;
  *l = out[0];
  *r = out[1];
}

/* ------------------------------------------------------------------ */
/* The mix                                                              */

static void sample(PS1 *p) {
  Spu *s = &p->spu;
  uint32_t kon = s->kon, koff = s->koff, pmon = reg32(s, R_PMON), non = reg32(s, R_NON), eon = reg32(s, R_EON);
  s->kon = s->koff = 0;
  for (int i = 0; koff && i < 24; i++)
    if ((koff >> i & 1) && s->v[i].phase != ENV_OFF) { s->v[i].phase = ENV_RELEASE; s->v[i].env_count = 0; }
  for (int i = 0; kon && i < 24; i++) if (kon >> i & 1) key_on(p, i);
  noise_step(s);

  int32_t l = 0, r = 0, el = 0, er = 0;
  bool irq_on = s->reg[R_CNT] & CNT_IRQ;
  for (int i = 0; i < 24; i++) {
    Voice *v = &s->v[i];
    if (v->phase == ENV_OFF && !irq_on) { v->out = 0; continue; }
    int32_t o = voice_sample(p, i, non >> i & 1, i && (pmon >> i & 1));
    int32_t vl = (o * volume(s->reg[i * 8], &v->sweep[0])) >> 15, vr = (o * volume(s->reg[i * 8 + 1], &v->sweep[1])) >> 15;
    l += vl;
    r += vr;
    if (eon >> i & 1) { el += vl; er += vr; }
  }
  if (!(s->reg[R_CNT] & CNT_UNMUTE)) l = r = el = er = 0;

  int32_t cl, cr;
  cd_audio_sample(p, &cl, &cr);
  /* Capture buffers: the last 512 samples of CD left/right and voices 1 and 3. */
  ram_put(p, s->capture, (uint16_t)cl);
  ram_put(p, 0x400 + s->capture, (uint16_t)cr);
  ram_put(p, 0x800 + s->capture, (uint16_t)sat(s->v[1].out));
  ram_put(p, 0xC00 + s->capture, (uint16_t)sat(s->v[3].out));
  s->capture = (s->capture + 2) & 0x3FF;
  if (s->reg[R_CNT] & CNT_CD) {
    cl = (cl * (int16_t)s->reg[R_CDL]) >> 15;
    cr = (cr * (int16_t)s->reg[R_CDR]) >> 15;
    l += cl;
    r += cr;
    if (s->reg[R_CNT] & CNT_CD_REVERB) { el += cl; er += cr; }
  }
  int32_t wl, wr;
  reverb(p, el, er, &wl, &wr);
  l = sat(l + wl);
  r = sat(r + wr);
  l = sat((l * volume(s->reg[R_MAINL], &s->main[0])) >> 15);
  r = sat((r * volume(s->reg[R_MAINR], &s->main[1])) >> 15);
  if (p->audio_len < AUDIO_MAX) {
    p->audio[p->audio_len][0] = (int16_t)l;
    p->audio[p->audio_len][1] = (int16_t)r;
    p->audio_len++;
  }
}

void spu_reset(PS1 *p) {
  build_gauss();
  memset(&p->spu, 0, sizeof p->spu);
  p->spu.noise = 1;
}

void spu_tick(PS1 *p, uint32_t cycles) {
  p->spu.cycles += cycles;
  while (p->spu.cycles >= SAMPLE_CYCLES) { p->spu.cycles -= SAMPLE_CYCLES; sample(p); }
}

/* ------------------------------------------------------------------ */
/* Registers                                                            */

uint32_t spu_read(PS1 *p, uint32_t i) {
  Spu *s = &p->spu;
  if (i == R_STAT) {
    uint32_t cnt = s->reg[R_CNT], mode = (cnt >> 4) & 3;
    return (cnt & 0x3F) | (uint32_t)s->irq << 6 | (mode >> 1) << 7 | (uint32_t)(mode == 2) << 8 | (uint32_t)(mode == 3) << 9 |
           (uint32_t)(s->capture >= 0x200) << 11;
  }
  if (i == R_CURL || i == R_CURR) return (uint16_t)s->main[i - R_CURL].level;
  if (i >= REG(0xE00) && i < REG(0xE60)) return (uint16_t)s->v[(i - REG(0xE00)) >> 1].sweep[i & 1].level;
  return s->reg[i & 0x1FF];
}

void spu_write(PS1 *p, uint32_t i, uint32_t v32) {
  Spu *s = &p->spu;
  uint16_t v = (uint16_t)v32;
  i &= 0x1FF;
  s->reg[i] = v;
  if (i < 24 * 8 && (i & 7) == 7) s->v[i >> 3].repeat_set = true;   /* a written repeat address wins over the sample's flag */
  if (i < 24 * 8 && (i & 7) == 6) s->v[i >> 3].env = v & 0x7FFF;
  switch (i) {
    case R_KON: s->kon |= v; break;
    case R_KON_HI: s->kon |= (uint32_t)(v & 0xFF) << 16; break;
    case R_KOFF: s->koff |= v; break;
    case R_KOFF_HI: s->koff |= (uint32_t)(v & 0xFF) << 16; break;
    case R_ENDX: case R_ENDX_HI: s->reg[i] = 0; break;
    case R_MBASE: s->rev_pos = (uint32_t)v << 3; break;
    case R_ADDR: s->addr = (uint32_t)v << 3; break;
    case R_FIFO:
      if (((s->reg[R_CNT] >> 4) & 3) == 1) transfer_in(p, v);
      else if (s->fifo_len < 32) s->fifo[s->fifo_len++] = v;
      break;
    case R_CNT:
      if (!(v & CNT_IRQ)) s->irq = false;   /* turning the interrupt off acknowledges it */
      if (((v >> 4) & 3) == 1) {
        for (uint32_t k = 0; k < s->fifo_len; k++) transfer_in(p, s->fifo[k]);
        s->fifo_len = 0;
      }
      break;
    default: break;
  }
}
