/* GTE (COP2), the geometry coprocessor: fixed-point matrix, perspective,
 * lighting and colour commands on 64 registers.
 *
 * Data registers (0-31): V0-V2, RGBC, OTZ, IR0-IR3, SXY/SZ/RGB queues,
 * MAC0-MAC3, IRGB/ORGB, LZCS/LZCR. Control registers (0-31): rotation RT,
 * translation TR, light L, background BK, light colour LC, far colour FC,
 * screen offset OF, H, DQA/DQB, ZSF3/ZSF4, FLAG.
 *
 * Command word: bit 19 sf (shift results right 12), 17-18 matrix, 15-16
 * vector, 13-14 translation (MVMVA), 10 lm (clamp IR at 0), 0-5 command. */
#include "ps1.h"

#define D p->gte_data
#define C p->gte_ctrl
enum { R_RT = 0, R_TR = 5, R_L = 8, R_BK = 13, R_LC = 16, R_FC = 21, R_OFX = 24, R_OFY, R_H, R_DQA, R_DQB, R_ZSF3, R_ZSF4, R_FLAG };
enum { D_RGBC = 6, D_OTZ, D_IR0, D_IR1, D_SXY0 = 12, D_SXY2 = 14, D_SXYP, D_SZ0 = 16, D_SZ3 = 19, D_RGB0 = 20, D_MAC0 = 24, D_MAC1,
       D_IRGB = 28, D_ORGB, D_LZCS, D_LZCR };

static inline int32_t s16(uint32_t v) { return (int16_t)v; }
static inline int32_t hi16(uint32_t v) { return (int32_t)v >> 16; }
static inline void flag(PS1 *p, int bit) { C[R_FLAG] |= 1u << bit; }

/* ------------------------------------------------------------------ */
/* Register access                                                      */

static uint32_t count_leading(uint32_t v) {
  if (v & 0x80000000u) v = ~v;
  uint32_t n = 0;
  while (n < 32 && !(v & 0x80000000u)) { v <<= 1; n++; }
  return n;
}

static uint32_t to_5bit(uint32_t ir) {
  int32_t v = (int32_t)ir >> 7;
  return (uint32_t)(v < 0 ? 0 : v > 31 ? 31 : v);
}

static inline void wait_done(PS1 *p) {
  if (p->cpu.cycles < p->gte_ready) p->cpu.cycles = p->gte_ready;
}

uint32_t gte_read_data(PS1 *p, uint32_t r) {
  wait_done(p);
  r &= 31;
  if (r == D_SXYP) return D[D_SXY2];
  if (r == D_IRGB || r == D_ORGB) return to_5bit(D[D_IR1]) | to_5bit(D[D_IR1 + 1]) << 5 | to_5bit(D[D_IR1 + 2]) << 10;
  return D[r];
}

void gte_write_data(PS1 *p, uint32_t r, uint32_t v) {
  wait_done(p);
  r &= 31;
  switch (r) {
    case 1: case 3: case 5: case D_IR0: case 9: case 10: case 11: D[r] = (uint32_t)s16(v); break;
    case D_OTZ: case 16: case 17: case 18: case 19: D[r] = v & 0xFFFF; break;
    case D_SXYP:   /* a write pushes the queue */
      D[D_SXY0] = D[D_SXY0 + 1];
      D[D_SXY0 + 1] = D[D_SXY2];
      D[D_SXY2] = v;
      break;
    case D_IRGB:
      D[D_IR1] = (v & 31) << 7;
      D[D_IR1 + 1] = ((v >> 5) & 31) << 7;
      D[D_IR1 + 2] = ((v >> 10) & 31) << 7;
      break;
    case D_ORGB: case D_LZCR: break;   /* read-only */
    case D_LZCS: D[r] = v; D[D_LZCR] = count_leading(v); break;
    default: D[r] = v; break;
  }
}

uint32_t gte_read_ctrl(PS1 *p, uint32_t r) { wait_done(p); return C[r & 31]; }

static void set_flag_reg(PS1 *p, uint32_t v) {
  v &= 0x7FFFF000u;
  C[R_FLAG] = v | ((v & 0x7F87E000u) ? 0x80000000u : 0);   /* bit 31: any serious error */
}

void gte_write_ctrl(PS1 *p, uint32_t r, uint32_t v) {
  wait_done(p);
  r &= 31;
  switch (r) {
    /* 16-bit registers read back sign-extended (H too, though it is unsigned). */
    case 4: case 12: case 20: case R_H: case R_DQA: case R_ZSF3: case R_ZSF4: C[r] = (uint32_t)s16(v); break;
    case R_FLAG: set_flag_reg(p, v); break;
    default: C[r] = v; break;
  }
}

/* ------------------------------------------------------------------ */
/* Arithmetic with the chip's overflow flags                            */

/* MAC1-MAC3 accumulate in 44 bits: every addition is checked and wraps. */
static int64_t acc44(PS1 *p, int i, int64_t v) {
  if (v > 0x7FFFFFFFFFFll) flag(p, 31 - i);
  else if (v < -0x80000000000ll) flag(p, 28 - i);
  return (int64_t)((uint64_t)v << 20) >> 20;
}

static void set_ir(PS1 *p, int i, int32_t v, bool lm) {
  int32_t lo = lm ? 0 : -0x8000;
  if (v < lo) { v = lo; flag(p, 25 - i); }
  else if (v > 0x7FFF) { v = 0x7FFF; flag(p, 25 - i); }
  D[D_IR0 + i] = (uint32_t)v;
}

static void set_mac(PS1 *p, int i, int64_t v, int sh) { D[D_MAC0 + i] = (uint32_t)(v >> sh); }

static void set_mac_ir(PS1 *p, int i, int64_t v, int sh, bool lm) {
  set_mac(p, i, v, sh);
  set_ir(p, i, (int32_t)D[D_MAC0 + i], lm);
}

static int64_t set_mac0(PS1 *p, int64_t v) {
  if (v > 0x7FFFFFFFll) flag(p, 16);
  else if (v < -0x80000000ll) flag(p, 15);
  D[D_MAC0] = (uint32_t)v;
  return v;
}

static int32_t clamp_flag(PS1 *p, int64_t v, int32_t lo, int32_t hi, int bit) {
  if (v < lo) { flag(p, bit); return lo; }
  if (v > hi) { flag(p, bit); return hi; }
  return (int32_t)v;
}

/* 3x3 matrix element of a control register block (five words). */
static inline int32_t mat(PS1 *p, int base, int row, int col) {
  int n = row * 3 + col;
  uint32_t w = C[base + (n >> 1)];
  return (n & 1) ? hi16(w) : s16(w);
}

static void vec(PS1 *p, int n, int32_t v[3]) {
  if (n == 3) { for (int i = 0; i < 3; i++) v[i] = (int32_t)D[D_IR1 + i]; return; }
  v[0] = s16(D[n * 2]);
  v[1] = hi16(D[n * 2]);
  v[2] = s16(D[n * 2 + 1]);
}

/* MAC[i] = tr * 4096 + row . v, checking after every addition. */
static int64_t dot(PS1 *p, int i, int64_t tr, const int32_t m[3], const int32_t v[3]) {
  int64_t a = acc44(p, i, tr * 4096 + (int64_t)m[0] * v[0]);
  a = acc44(p, i, a + (int64_t)m[1] * v[1]);
  return acc44(p, i, a + (int64_t)m[2] * v[2]);
}

static void mat_vec(PS1 *p, int base, int tr_base, const int32_t v[3], int sh, bool lm) {
  int64_t r[3];
  for (int i = 0; i < 3; i++) {
    int32_t m[3] = {mat(p, base, i, 0), mat(p, base, i, 1), mat(p, base, i, 2)};
    r[i] = dot(p, i + 1, tr_base < 0 ? 0 : (int32_t)C[tr_base + i], m, v);
  }
  for (int i = 0; i < 3; i++) set_mac_ir(p, i + 1, r[i], sh, lm);
}

/* ------------------------------------------------------------------ */
/* Perspective                                                          */

/* H / SZ3 in 1.16 fixed point, by the chip's table-seeded Newton steps. */
static uint32_t divide(PS1 *p, uint32_t h, uint32_t sz) {
  if (h >= sz * 2) { flag(p, 17); return 0x1FFFF; }
  uint32_t z = 0;
  while (!((sz << z) & 0x8000u)) z++;
  uint32_t n = h << z, d = sz << z;
  uint32_t i = (d - 0x7FC0) >> 7;
  int32_t t = (int32_t)((0x40000 / (i + 0x100) + 1) / 2) - 0x101;
  uint32_t u = (uint32_t)(t < 0 ? 0 : t) + 0x101;
  d = (0x2000080 - d * u) >> 8;
  d = (0x0000080 + d * u) >> 8;
  uint64_t q = ((uint64_t)n * d + 0x8000) >> 16;
  return q > 0x1FFFF ? 0x1FFFF : (uint32_t)q;
}

static void rtp(PS1 *p, int n, int sh, bool lm, bool last) {
  int32_t v[3];
  int64_t r[3];
  vec(p, n, v);
  for (int i = 0; i < 3; i++) {
    int32_t m[3] = {mat(p, R_RT, i, 0), mat(p, R_RT, i, 1), mat(p, R_RT, i, 2)};
    r[i] = dot(p, i + 1, (int32_t)C[R_TR + i], m, v);
  }
  set_mac_ir(p, 1, r[0], sh, lm);
  set_mac_ir(p, 2, r[1], sh, lm);
  /* IR3's saturation flag looks at the value shifted by 12 whatever sf is. */
  set_mac(p, 3, r[2], sh);
  int32_t z = (int32_t)(r[2] >> 12), m3 = (int32_t)D[D_MAC0 + 3], lo = lm ? 0 : -0x8000;
  if (z < -0x8000 || z > 0x7FFF) flag(p, 22);
  D[D_IR0 + 3] = (uint32_t)(m3 < lo ? lo : m3 > 0x7FFF ? 0x7FFF : m3);

  for (int i = 0; i < 3; i++) D[D_SZ0 + i] = D[D_SZ0 + i + 1];
  D[D_SZ3] = (uint32_t)clamp_flag(p, z, 0, 0xFFFF, 18);

  int64_t q = divide(p, C[R_H] & 0xFFFF, D[D_SZ3]);
  int64_t x = set_mac0(p, q * (int32_t)D[D_IR1] + (int32_t)C[R_OFX]) >> 16;
  int64_t y = set_mac0(p, q * (int32_t)D[D_IR1 + 1] + (int32_t)C[R_OFY]) >> 16;
  int32_t sx = clamp_flag(p, x, -0x400, 0x3FF, 14);
  int32_t sy = clamp_flag(p, y, -0x400, 0x3FF, 13);
  D[D_SXY0] = D[D_SXY0 + 1];
  D[D_SXY0 + 1] = D[D_SXY2];
  D[D_SXY2] = ((uint32_t)sx & 0xFFFF) | (uint32_t)sy << 16;
  if (last) {   /* depth cueing factor */
    int64_t dq = set_mac0(p, q * (int32_t)C[R_DQA] + (int32_t)C[R_DQB]) >> 12;
    D[D_IR0] = (uint32_t)clamp_flag(p, dq, 0, 0x1000, 12);
  }
}

/* ------------------------------------------------------------------ */
/* Colour                                                               */

static void push_rgb(PS1 *p) {
  uint32_t c = D[D_RGBC] & 0xFF000000u;
  for (int i = 0; i < 3; i++)
    c |= (uint32_t)clamp_flag(p, (int32_t)D[D_MAC1 + i] >> 4, 0, 255, 21 - i) << (i * 8);
  D[D_RGB0] = D[D_RGB0 + 1];
  D[D_RGB0 + 1] = D[D_RGB0 + 2];
  D[D_RGB0 + 2] = c;
}

/* mac + (far colour - mac) * IR0 */
static void to_far(PS1 *p, const int64_t mac[3], int sh, bool lm) {
  for (int i = 0; i < 3; i++)
    set_mac_ir(p, i + 1, acc44(p, i + 1, (int64_t)(int32_t)C[R_FC + i] * 4096 - mac[i]), sh, false);
  for (int i = 0; i < 3; i++)
    set_mac_ir(p, i + 1, acc44(p, i + 1, (int64_t)(int32_t)D[D_IR1 + i] * (int32_t)D[D_IR0] + mac[i]), sh, lm);
}

/* The vertex colour times IR, in the scale MAC uses. */
static void rgb_ir(PS1 *p, int64_t mac[3]) {
  for (int i = 0; i < 3; i++) mac[i] = (int64_t)((D[D_RGBC] >> (i * 8)) & 0xFF) * (int32_t)D[D_IR1 + i] * 16;
}

static void set_all(PS1 *p, const int64_t mac[3], int sh, bool lm) {
  for (int i = 0; i < 3; i++) set_mac_ir(p, i + 1, acc44(p, i + 1, mac[i]), sh, lm);
}

static void light_colour(PS1 *p, int sh, bool lm) {
  int32_t ir[3];
  vec(p, 3, ir);
  mat_vec(p, R_LC, R_BK, ir, sh, lm);
}

enum { NC_PLAIN, NC_COLOR, NC_DEPTH };
static void normal_colour(PS1 *p, int n, int kind, int sh, bool lm) {
  int32_t v[3];
  int64_t mac[3];
  vec(p, n, v);
  mat_vec(p, R_L, -1, v, sh, lm);
  light_colour(p, sh, lm);
  if (kind != NC_PLAIN) {
    rgb_ir(p, mac);
    if (kind == NC_DEPTH) to_far(p, mac, sh, lm);
    else set_all(p, mac, sh, lm);
  }
  push_rgb(p);
}

static void depth_cue(PS1 *p, uint32_t rgb, int sh, bool lm) {
  int64_t mac[3];
  for (int i = 0; i < 3; i++) mac[i] = (int64_t)((rgb >> (i * 8)) & 0xFF) << 16;
  to_far(p, mac, sh, lm);
  push_rgb(p);
}

/* ------------------------------------------------------------------ */
/* MVMVA                                                                */

static void mvmva(PS1 *p, uint32_t op, int sh, bool lm) {
  int mx = (op >> 17) & 3, vx = (op >> 15) & 3, tx = (op >> 13) & 3;
  static const int bases[3] = {R_RT, R_L, R_LC}, trs[3] = {R_TR, R_BK, R_FC};
  int32_t v[3], m[3][3];
  vec(p, vx, v);
  if (mx < 3) {
    for (int i = 0; i < 9; i++) m[i / 3][i % 3] = mat(p, bases[mx], i / 3, i % 3);
  } else {
    /* Matrix 3 doesn't exist: the multiplier sees leftovers. */
    int32_t r = (int32_t)(D[D_RGBC] & 0xFF) << 4;
    m[0][0] = -r; m[0][1] = r; m[0][2] = (int32_t)D[D_IR0];
    for (int i = 0; i < 3; i++) { m[1][i] = mat(p, R_RT, 0, 2); m[2][i] = mat(p, R_RT, 1, 1); }
  }
  int64_t r[3];
  for (int i = 0; i < 3; i++) {
    if (tx == 2) {
      /* With the far colour as translation the first product only sets flags;
       * the result is the other two. */
      int64_t a = acc44(p, i + 1, (int64_t)(int32_t)C[R_FC + i] * 4096 + (int64_t)m[i][0] * v[0]);
      int32_t t = (int32_t)(a >> sh);
      if (t < -0x8000 || t > 0x7FFF) flag(p, 24 - i);
      a = acc44(p, i + 1, (int64_t)m[i][1] * v[1]);
      r[i] = acc44(p, i + 1, a + (int64_t)m[i][2] * v[2]);
    } else {
      r[i] = dot(p, i + 1, tx == 3 ? 0 : (int32_t)C[trs[tx] + i], m[i], v);
    }
  }
  for (int i = 0; i < 3; i++) set_mac_ir(p, i + 1, r[i], sh, lm);
}

/* ------------------------------------------------------------------ */

void gte_command(PS1 *p, uint32_t op) {
  wait_done(p);
  int sh = (op & (1u << 19)) ? 12 : 0;
  bool lm = op & (1u << 10);
  uint32_t cycles = 5;
  int64_t mac[3];
  C[R_FLAG] = 0;
  switch (op & 0x3F) {
    case 0x01: rtp(p, 0, sh, lm, true); cycles = 15; break;                                   /* RTPS */
    case 0x06: {                                                                               /* NCLIP */
      int64_t x0 = s16(D[12]), y0 = hi16(D[12]), x1 = s16(D[13]), y1 = hi16(D[13]), x2 = s16(D[14]), y2 = hi16(D[14]);
      set_mac0(p, x0 * y1 + x1 * y2 + x2 * y0 - x0 * y2 - x1 * y0 - x2 * y1);
      cycles = 8;
      break;
    }
    case 0x0C: {                                                                               /* OP */
      int64_t d1 = mat(p, R_RT, 0, 0), d2 = mat(p, R_RT, 1, 1), d3 = mat(p, R_RT, 2, 2);
      int64_t a = (int32_t)D[9], b = (int32_t)D[10], c = (int32_t)D[11];
      mac[0] = c * d2 - b * d3; mac[1] = a * d3 - c * d1; mac[2] = b * d1 - a * d2;
      set_all(p, mac, sh, lm);
      cycles = 6;
      break;
    }
    case 0x10: depth_cue(p, D[D_RGBC], sh, lm); cycles = 8; break;                            /* DPCS */
    case 0x11:                                                                                 /* INTPL */
      for (int i = 0; i < 3; i++) mac[i] = (int64_t)(int32_t)D[D_IR1 + i] * 4096;
      to_far(p, mac, sh, lm); push_rgb(p); cycles = 8;
      break;
    case 0x12: mvmva(p, op, sh, lm); cycles = 8; break;                                        /* MVMVA */
    case 0x13: normal_colour(p, 0, NC_DEPTH, sh, lm); cycles = 19; break;                      /* NCDS */
    case 0x14: light_colour(p, sh, lm); rgb_ir(p, mac); to_far(p, mac, sh, lm); push_rgb(p); cycles = 13; break;   /* CDP */
    case 0x16: for (int i = 0; i < 3; i++) normal_colour(p, i, NC_DEPTH, sh, lm); cycles = 44; break;              /* NCDT */
    case 0x1B: normal_colour(p, 0, NC_COLOR, sh, lm); cycles = 17; break;                      /* NCCS */
    case 0x1C: light_colour(p, sh, lm); rgb_ir(p, mac); set_all(p, mac, sh, lm); push_rgb(p); cycles = 11; break;  /* CC */
    case 0x1E: normal_colour(p, 0, NC_PLAIN, sh, lm); cycles = 14; break;                      /* NCS */
    case 0x20: for (int i = 0; i < 3; i++) normal_colour(p, i, NC_PLAIN, sh, lm); cycles = 30; break;              /* NCT */
    case 0x28:                                                                                 /* SQR */
      for (int i = 0; i < 3; i++) mac[i] = (int64_t)(int32_t)D[D_IR1 + i] * (int32_t)D[D_IR1 + i];
      set_all(p, mac, sh, lm);
      break;
    case 0x29: rgb_ir(p, mac); to_far(p, mac, sh, lm); push_rgb(p); cycles = 8; break;         /* DCPL */
    case 0x2A: for (int i = 0; i < 3; i++) depth_cue(p, D[D_RGB0], sh, lm); cycles = 17; break; /* DPCT */
    case 0x2D: case 0x2E: {                                                                    /* AVSZ3, AVSZ4 */
      bool four = (op & 0x3F) == 0x2E;
      int64_t sum = (int64_t)D[17] + D[18] + D[19] + (four ? D[16] : 0);
      int64_t m = set_mac0(p, (int64_t)(int32_t)C[four ? R_ZSF4 : R_ZSF3] * sum);
      D[D_OTZ] = (uint32_t)clamp_flag(p, m >> 12, 0, 0xFFFF, 18);
      cycles = four ? 6 : 5;
      break;
    }
    case 0x30: for (int i = 0; i < 3; i++) rtp(p, i, sh, lm, i == 2); cycles = 23; break;      /* RTPT */
    case 0x3D: case 0x3E:                                                                      /* GPF, GPL */
      for (int i = 0; i < 3; i++) {
        mac[i] = (int64_t)(int32_t)D[D_IR1 + i] * (int32_t)D[D_IR0];
        if ((op & 0x3F) == 0x3E) mac[i] += (int64_t)(int32_t)D[D_MAC1 + i] * (1 << sh);
      }
      set_all(p, mac, sh, lm); push_rgb(p);
      break;
    case 0x3F: for (int i = 0; i < 3; i++) normal_colour(p, i, NC_COLOR, sh, lm); cycles = 39; break;              /* NCCT */
    default: break;
  }
  set_flag_reg(p, C[R_FLAG]);
  p->gte_ready = p->cpu.cycles + cycles;
}
