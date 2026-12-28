// Checks analog sticks travel through the bridge exactly as set
// (rr_set_analog → RETRO_DEVICE_ANALOG), using probe_core.
//
//   analog_check <probe_core.so>
#include "../src/romrunner_core.h"
#include <stdio.h>
#include <stdlib.h>

static unsigned char px[16 * 16 * 4];

// The bridge hands frames back as RGBA, so the core's low 16 bits are G and B.
static int16_t read16(int i) {
  return (int16_t)((px[i * 4 + 1] << 8) | px[i * 4 + 2]);
}

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: analog_check probe_core\n"); return 2; }
  FILE *f = fopen("probe.bin", "wb");
  if (f) fclose(f);
  rr_set_directories(".", ".");
  rr_set_audio_enabled(0);
  if (rr_load_core(argv[1]) || rr_load_game("probe.bin")) { fprintf(stderr, "%s\n", rr_last_error()); return 2; }
  struct { int stick; int32_t x, y; } cases[] = {{0, 32767, 0}, {0, -32767, 12345}, {1, 100, -32767}, {0, 99999, -99999}};
  int fails = 0;
  for (unsigned c = 0; c < sizeof cases / sizeof cases[0]; c++) {
    rr_set_analog(0, cases[c].stick, cases[c].x, cases[c].y);
    rr_run_frames(1);
    int32_t w, h;
    rr_copy_frame(px, sizeof px, &w, &h);
    int32_t ex = cases[c].x > 32767 ? 32767 : cases[c].x < -32767 ? -32767 : cases[c].x;
    int32_t ey = cases[c].y > 32767 ? 32767 : cases[c].y < -32767 ? -32767 : cases[c].y;
    int gx = read16(cases[c].stick * 2), gy = read16(cases[c].stick * 2 + 1);
    int ok = gx == ex && gy == ey;
    printf("%s stick %d: set (%d, %d), core read (%d, %d)\n", ok ? "ok  " : "FAIL", cases[c].stick, cases[c].x, cases[c].y, gx, gy);
    fails += !ok;
  }
  rr_unload();
  printf(fails ? "FAIL\n" : "PASS: analog sticks reach the core\n");
  return fails ? 1 : 0;
}
