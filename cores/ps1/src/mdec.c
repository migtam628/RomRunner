/* MDEC, the video decoder behind full-motion video: run-length coded 8x8
 * blocks through dequantisation, the inverse cosine transform and colour
 * conversion, one 16x16 macroblock at a time.
 *
 * Commands (0x1F801820): 1 decode, 2 quantisation tables, 3 cosine table.
 * Read through the register the blocks come one after the other; DMA1
 * reorders them into whole macroblock lines. */
#include <string.h>

#include "ps1.h"

#define BLOCK_CYCLES 448   /* time for one 8x8 block */

static const uint8_t zigzag[64] = {
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63};

static inline int32_t sext(uint32_t v, int bits) { return (int32_t)(v << (32 - bits)) >> (32 - bits); }
static inline int32_t clamp(int32_t v, int32_t lo, int32_t hi) { return v < lo ? lo : v > hi ? hi : v; }
/* Fewer bits per channel are rounded, not cut. */
static inline uint32_t round_to(uint32_t v, int bits) { v = (v + (0x80u >> bits)) >> (8 - bits); return v >> bits ? (1u << bits) - 1 : v; }

void mdec_reset(PS1 *p) {
  /* The tables survive a reset. */
  Mdec *m = &p->mdec;
  m->cmd = 0; m->left = 0; m->in_len = 0; m->out_len = m->out_pos = 0;
  m->k = 64; m->block = 0; m->wait = 0; m->dma_in = m->dma_out = false;
}

/* The transform in two passes over the uploaded cosine table. The rounding
 * is the closest found to a console's output: a step or two in 255 away on some pixels. */
static void idct(Mdec *m, int32_t *blk) {
  int32_t tmp[64];
  for (int x = 0; x < 8; x++)
    for (int y = 0; y < 8; y++) {
      int64_t sum = 0;
      for (int z = 0; z < 8; z++) sum += (int64_t)blk[x + z * 8] * (m->scale[y + z * 8] >> 3);
      tmp[x + y * 8] = (int32_t)(sum >> 11);
    }
  for (int y = 0; y < 8; y++)
    for (int x = 0; x < 8; x++) {
      int64_t sum = 0;
      for (int z = 0; z < 8; z++) sum += (int64_t)tmp[z + y * 8] * (m->scale[x + z * 8] >> 3);
      blk[x + y * 8] = clamp((int32_t)((sum + 0x4000) >> 15), -128, 127);
    }
}

/* Feed one halfword to the run-length decoder; true when a block is complete. */
static bool rle(Mdec *m, uint16_t n) {
  int32_t *blk = m->blk[m->block];
  const uint8_t *qt = m->quant[m->depth >= 2 && m->block < 2 ? 1 : 0];
  if (m->k >= 64) {
    if (n == 0xFE00) return false;   /* padding between blocks */
    memset(blk, 0, sizeof m->blk[0]);
    m->q = n >> 10;
    m->k = 0;
    int32_t v = sext(n & 0x3FF, 10);
    blk[0] = clamp(m->q ? v * qt[0] : v * 2, -0x400, 0x3FF);
    return false;
  }
  m->k += (n >> 10) + 1u;
  if (m->k < 64) {
    int32_t v = sext(n & 0x3FF, 10);
    v = m->q ? (v * qt[m->k] * (int32_t)m->q + 4) >> 3 : v * 2;
    blk[m->q ? zigzag[m->k] : m->k] = clamp(v, -0x400, 0x3FF);
  }
  if (m->k < 63) return false;
  m->k = 64;
  idct(m, blk);
  return true;
}

static void put_byte(Mdec *m, uint32_t i, uint8_t v) {
  uint32_t *w = &m->out[i >> 2];
  uint32_t sh = (i & 3) * 8;
  *w = (*w & ~(0xFFu << sh)) | (uint32_t)v << sh;
}

static void emit_mono(Mdec *m) {
  const int32_t *y = m->blk[0];
  int32_t flip = m->is_signed ? 0 : 128;
  if (m->depth == 1) {
    for (uint32_t i = 0; i < 64; i++) put_byte(m, i, (uint8_t)(y[i] + flip));
    m->out_len = 16;
  } else {
    for (uint32_t i = 0; i < 32; i++) {
      uint32_t a = round_to((uint8_t)(y[i * 2] + flip), 4), b = round_to((uint8_t)(y[i * 2 + 1] + flip), 4);
      put_byte(m, i, (uint8_t)(a | b << 4));
    }
    m->out_len = 8;
  }
}

/* Blocks arrive as Cr, Cb, then four luminance blocks. */
static void emit_colour(Mdec *m) {
  uint32_t at = 0;
  for (int b = 0; b < 4; b++)
    for (int i = 0; i < 64; i++) {
      int x = (i & 7) + (b & 1) * 8, y = (i >> 3) + (b >> 1) * 8;
      int c = (x >> 1) + (y >> 1) * 8;
      int32_t cr = m->blk[0][c], cb = m->blk[1][c], l = m->blk[2 + b][i];
      int32_t rgb[3] = {l + ((cr * 1435 + 512) >> 10), l + ((-cb * 352 - cr * 731 + 512) >> 10), l + ((cb * 1815 + 512) >> 10)};
      uint32_t px = m->bit15 ? 0x8000 : 0;
      for (int k = 0; k < 3; k++) {
        uint8_t v = (uint8_t)(clamp(rgb[k], -128, 127) + (m->is_signed ? 0 : 128));
        if (m->depth == 2) put_byte(m, at++, v);
        else px |= round_to(v, 5) << (k * 5);
      }
      if (m->depth == 3) { put_byte(m, at++, (uint8_t)px); put_byte(m, at++, (uint8_t)(px >> 8)); }
    }
  m->out_len = at / 4;
}

/* Decode while there is input and the last output has been taken. */
void mdec_run(PS1 *p) {
  Mdec *m = &p->mdec;
  while (m->in_len && m->out_pos >= m->out_len && m->wait <= 0 && m->cmd == 1) {
    uint16_t n = m->in[0];
    m->in_len--;
    memmove(m->in, m->in + 1, m->in_len * sizeof m->in[0]);
    if (!rle(m, n)) continue;
    m->block++;
    bool colour = m->depth >= 2;
    if (m->block < (colour ? 6 : 1)) continue;
    m->block = 0;
    m->out_pos = 0;
    if (colour) emit_colour(m); else emit_mono(m);
    m->wait = BLOCK_CYCLES * (colour ? 6 : 1);
  }
  if (m->cmd == 1 && !m->left && !m->in_len && m->out_pos >= m->out_len) m->cmd = 0;
}

void mdec_tick(PS1 *p, int32_t cycles) {
  if (p->mdec.wait > 0) p->mdec.wait -= cycles;
  mdec_run(p);
}

static void word_in(PS1 *p, uint32_t v) {
  Mdec *m = &p->mdec;
  if (!m->left) {
    uint32_t c = v >> 29;
    m->depth = (v >> 27) & 3;
    m->is_signed = (v >> 26) & 1;
    m->bit15 = (v >> 25) & 1;
    m->cmd = c <= 3 ? c : 0;
    m->pos = 0;
    m->left = c == 1 ? v & 0xFFFF : c == 2 ? ((v & 1) ? 32 : 16) : c == 3 ? 32 : 0;
    if (c == 1) { m->k = 64; m->block = 0; m->in_len = 0; m->out_len = m->out_pos = 0; }
    if (!m->left) m->cmd = 0;
    return;
  }
  m->left--;
  if (m->cmd == 1) {
    if (m->in_len + 2 <= MDEC_IN) { m->in[m->in_len++] = (uint16_t)v; m->in[m->in_len++] = (uint16_t)(v >> 16); }
    mdec_run(p);
    return;
  }
  if (m->cmd == 2)
    for (int i = 0; i < 4; i++, m->pos++) m->quant[m->pos >> 6 & 1][m->pos & 63] = (uint8_t)(v >> (i * 8));
  else if (m->cmd == 3)
    for (int i = 0; i < 2; i++, m->pos++) m->scale[m->pos & 63] = (int16_t)(v >> (i * 16));
  if (!m->left) m->cmd = 0;
}

/* DMA requests: room for a 32-word block in, words waiting out. */
bool mdec_wants(const PS1 *p) { return p->mdec.left && (p->mdec.cmd != 1 || p->mdec.in_len + 2 <= 64); }
bool mdec_has(const PS1 *p) { return p->mdec.out_pos < p->mdec.out_len; }

void mdec_dma_in(PS1 *p, uint32_t v) { word_in(p, v); }

uint32_t mdec_dma_out(PS1 *p) {
  Mdec *m = &p->mdec;
  if (!mdec_has(p)) return 0;
  uint32_t i = m->out_pos++;
  if (m->depth >= 2) {   /* whole lines across the macroblock */
    uint32_t w = m->depth == 3 ? 4 : 6;      /* words per block line */
    uint32_t row = i / (w * 2), col = i % (w * 2);
    i = ((row >> 3) * 2 + col / w) * w * 8 + (row & 7) * w + col % w;
  }
  uint32_t v = m->out[i];
  if (m->out_pos >= m->out_len) mdec_run(p);
  return v;
}

uint32_t mdec_read(PS1 *p, uint32_t off) {
  Mdec *m = &p->mdec;
  if (off == 0) {
    if (!mdec_has(p)) return 0;
    uint32_t v = m->out[m->out_pos++];
    mdec_run(p);
    return v;
  }
  bool has = mdec_has(p), full = m->cmd == 1 && m->in_len >= 62;
  uint32_t blk = (uint32_t)(m->block + 4) % 6;   /* 4 Cr, 5 Cb, 0-3 luminance */
  return ((m->left - 1) & 0xFFFF) | blk << 16 | (uint32_t)m->bit15 << 23 | (uint32_t)m->is_signed << 24 | (uint32_t)m->depth << 25 |
         (uint32_t)(m->dma_out && has) << 27 | (uint32_t)(m->dma_in && mdec_wants(p)) << 28 | (uint32_t)(m->cmd != 0) << 29 |
         (uint32_t)full << 30 | (uint32_t)!has << 31;
}

void mdec_write(PS1 *p, uint32_t off, uint32_t v) {
  if (off == 0) { word_in(p, v); return; }
  if (v & 0x80000000u) mdec_reset(p);
  p->mdec.dma_in = (v >> 30) & 1;
  p->mdec.dma_out = (v >> 29) & 1;
}
