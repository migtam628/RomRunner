/* libretro API for the RomRunner PS1 core, so the app's bridge loads it
 * like any other core. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libretro.h"
#include "ps1.h"

static PS1 *g_p;
static uint8_t *g_bios, *g_exe;
static bool g_pal;
static uint32_t g_frame[640 * 576];

static retro_environment_t env_cb;
static retro_video_refresh_t video_cb;
static retro_audio_sample_batch_t audio_batch_cb;
static retro_input_poll_t poll_cb;
static retro_input_state_t input_cb;

/* BIOS images tried in the system folder, most compatible first. */
static const char *const bios_names[] = {
    "scph5501.bin", "scph1001.bin", "scph7001.bin", "scph7003.bin", "scph5500.bin", "scph5502.bin",
    "scph7502.bin", "scph101.bin", "psxonpsp660.bin", "ps1_rom.bin", "openbios.bin", "romrunner_openbios.bin", NULL,
};

RETRO_API unsigned retro_api_version(void) { return RETRO_API_VERSION; }

RETRO_API void retro_get_system_info(struct retro_system_info *info) {
  memset(info, 0, sizeof *info);
  info->library_name = "RomRunner PS1";
  info->library_version = "0.2";
  info->valid_extensions = "cue|iso|img|bin|exe|psexe|psx";
  info->need_fullpath = true;   /* discs are read as they play */
}

RETRO_API void retro_get_system_av_info(struct retro_system_av_info *info) {
  memset(info, 0, sizeof *info);
  info->geometry.base_width = 320;
  info->geometry.base_height = 240;
  info->geometry.max_width = 640;
  info->geometry.max_height = 576;
  info->geometry.aspect_ratio = 4.0f / 3.0f;
  bool pal = g_p && g_p->pal;
  info->timing.fps = pal ? 49.76 : 59.29;
  info->timing.sample_rate = 44100.0;
}

RETRO_API void retro_set_environment(retro_environment_t cb) {
  env_cb = cb;
  bool no_game = false;
  cb(RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME, &no_game);
}
RETRO_API void retro_set_video_refresh(retro_video_refresh_t cb) { video_cb = cb; }
RETRO_API void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
RETRO_API void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { audio_batch_cb = cb; }
RETRO_API void retro_set_input_poll(retro_input_poll_t cb) { poll_cb = cb; }
RETRO_API void retro_set_input_state(retro_input_state_t cb) { input_cb = cb; }
RETRO_API void retro_init(void) {}
RETRO_API void retro_deinit(void) {}

RETRO_API void retro_set_controller_port_device(unsigned port, unsigned device) {
  if (g_p && port < 2) g_p->pad[port].connected = device != RETRO_DEVICE_NONE;
}

static uint8_t *load_bios(void) {
  const char *dir = NULL;
  if (!env_cb || !env_cb(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY, &dir) || !dir) return NULL;
  char path[1024];
  for (int i = 0; bios_names[i]; i++) {
    snprintf(path, sizeof path, "%s/%s", dir, bios_names[i]);
    FILE *f = fopen(path, "rb");
    if (!f) continue;
    uint8_t *b = (uint8_t *)malloc(BIOS_SIZE);
    size_t n = b ? fread(b, 1, BIOS_SIZE, f) : 0;
    fclose(f);
    if (n == BIOS_SIZE) return b;
    free(b);
  }
  return NULL;
}

/* A PS-EXE program, or NULL if the file isn't one. */
static uint8_t *load_exe(const char *path, size_t *size) {
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  char magic[8];
  uint8_t *d = NULL;
  if (fread(magic, 1, 8, f) == 8 && !memcmp(magic, "PS-X EXE", 8) && !fseek(f, 0, SEEK_END)) {
    long n = ftell(f);
    if (n >= 0x800 && n <= 0x200800) {
      rewind(f);
      d = (uint8_t *)malloc((size_t)n);
      if (d) *size = fread(d, 1, (size_t)n, f);
    }
  }
  fclose(f);
  return d;
}

static void message(const char *text) {
  struct retro_message m = {text, 300};
  if (env_cb) env_cb(RETRO_ENVIRONMENT_SET_MESSAGE, &m);
}

RETRO_API bool retro_load_game(const struct retro_game_info *game) {
  if (!game || !game->path) return false;
  enum retro_pixel_format fmt = RETRO_PIXEL_FORMAT_XRGB8888;
  if (env_cb) env_cb(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &fmt);
  g_p = (PS1 *)calloc(1, sizeof(PS1));
  if (!g_p) return false;
  g_bios = load_bios();
  if (g_bios) ps1_load_bios(g_p, g_bios, BIOS_SIZE);
  size_t exe_size = 0;
  g_exe = load_exe(game->path, &exe_size);
  if (g_exe) {
    ps1_load_exe(g_p, g_exe, exe_size);
  } else {
    g_p->disc = disc_open(game->path);
    if (!g_p->disc || !g_bios) {   /* a disc needs a BIOS to start it */
      message(g_p->disc ? "PS1 games need a BIOS file in the system folder" : "This disc image can't be read");
      retro_unload_game();
      return false;
    }
    g_p->pal = disc_region(g_p->disc) == 'E';
  }
  g_pal = g_p->pal;
  g_p->pad[0].connected = true;
  for (int i = 0; i < 2; i++) memset(g_p->pad[i].stick, 0x80, 4);
  card_format(g_p->card[0]);
  ps1_reset(g_p);
  return true;
}

RETRO_API bool retro_load_game_special(unsigned type, const struct retro_game_info *info, size_t num) {
  (void)type; (void)info; (void)num;
  return false;
}

RETRO_API void retro_unload_game(void) {
  if (g_p) disc_close(g_p->disc);
  free(g_p); free(g_bios); free(g_exe);
  g_p = NULL; g_bios = NULL; g_exe = NULL;
}

RETRO_API unsigned retro_get_region(void) { return (g_p && g_p->pal) ? RETRO_REGION_PAL : RETRO_REGION_NTSC; }
RETRO_API void retro_reset(void) { if (g_p) ps1_reset(g_p); }

/* PS1 pad bits: Select L3 R3 Start Up Right Down Left, L2 R2 L1 R1 Triangle Circle Cross Square. */
static void read_input(void) {
  if (poll_cb) poll_cb();
  if (!input_cb) return;
  static const struct { unsigned id; uint16_t bit; } map[] = {
      {RETRO_DEVICE_ID_JOYPAD_SELECT, 1 << 0}, {RETRO_DEVICE_ID_JOYPAD_L3, 1 << 1},
      {RETRO_DEVICE_ID_JOYPAD_R3, 1 << 2},     {RETRO_DEVICE_ID_JOYPAD_START, 1 << 3},
      {RETRO_DEVICE_ID_JOYPAD_UP, 1 << 4},     {RETRO_DEVICE_ID_JOYPAD_RIGHT, 1 << 5},
      {RETRO_DEVICE_ID_JOYPAD_DOWN, 1 << 6},   {RETRO_DEVICE_ID_JOYPAD_LEFT, 1 << 7},
      {RETRO_DEVICE_ID_JOYPAD_L2, 1 << 8},     {RETRO_DEVICE_ID_JOYPAD_R2, 1 << 9},
      {RETRO_DEVICE_ID_JOYPAD_L, 1 << 10},     {RETRO_DEVICE_ID_JOYPAD_R, 1 << 11},
      {RETRO_DEVICE_ID_JOYPAD_X, 1 << 12},     {RETRO_DEVICE_ID_JOYPAD_A, 1 << 13},
      {RETRO_DEVICE_ID_JOYPAD_B, 1 << 14},     {RETRO_DEVICE_ID_JOYPAD_Y, 1 << 15},
  };
  for (unsigned port = 0; port < 2; port++) {
    uint16_t b = 0;
    for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
      if (input_cb(port, RETRO_DEVICE_JOYPAD, 0, map[i].id)) b |= map[i].bit;
    g_p->pad[port].buttons = b;
    static const uint8_t which[4][2] = {{RETRO_DEVICE_INDEX_ANALOG_RIGHT, RETRO_DEVICE_ID_ANALOG_X}, {RETRO_DEVICE_INDEX_ANALOG_RIGHT, RETRO_DEVICE_ID_ANALOG_Y},
                                        {RETRO_DEVICE_INDEX_ANALOG_LEFT, RETRO_DEVICE_ID_ANALOG_X}, {RETRO_DEVICE_INDEX_ANALOG_LEFT, RETRO_DEVICE_ID_ANALOG_Y}};
    for (int i = 0; i < 4; i++)
      g_p->pad[port].stick[i] = (uint8_t)((input_cb(port, RETRO_DEVICE_ANALOG, which[i][0], which[i][1]) >> 8) + 128);
  }
}

RETRO_API void retro_run(void) {
  if (!g_p) return;
  read_input();
  ps1_run_frame(g_p);
  uint32_t w = 0, h = 0;
  gpu_render(g_p, g_frame, 640, 576, &w, &h);
  if (video_cb) video_cb(g_frame, w, h, (size_t)w * 4);
  if (audio_batch_cb && g_p->audio_len) audio_batch_cb(&g_p->audio[0][0], g_p->audio_len);
  if (g_p->pal != g_pal) {   /* the game switched between 50 and 60 Hz */
    g_pal = g_p->pal;
    struct retro_system_av_info av;
    retro_get_system_av_info(&av);
    if (env_cb) env_cb(RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO, &av);
  }
}

/* Save states: a tag, then the whole machine as one struct (pointers and
 * memory cards at its end are left out). The tag keeps states made by
 * another core or an older layout from loading as garbage. */
#define STATE_SIZE offsetof(PS1, bios)
static void state_tag(uint8_t t[16]) {
  memset(t, 0, 16);
  memcpy(t, "RRPS1", 5);
  wr32le(t + 8, (uint32_t)STATE_SIZE);
}
RETRO_API size_t retro_serialize_size(void) { return 16 + STATE_SIZE; }
RETRO_API bool retro_serialize(void *data, size_t size) {
  if (!g_p || size < 16 + STATE_SIZE) return false;
  state_tag((uint8_t *)data);
  memcpy((uint8_t *)data + 16, g_p, STATE_SIZE);
  return true;
}
RETRO_API bool retro_unserialize(const void *data, size_t size) {
  uint8_t tag[16];
  state_tag(tag);
  if (!g_p || size < 16 + STATE_SIZE || memcmp(data, tag, 16)) return false;
  memcpy(g_p, (const uint8_t *)data + 16, STATE_SIZE);
  return true;
}

RETRO_API void retro_cheat_reset(void) {}
RETRO_API void retro_cheat_set(unsigned index, bool enabled, const char *code) { (void)index; (void)enabled; (void)code; }
RETRO_API void *retro_get_memory_data(unsigned id) {
  if (g_p && id == RETRO_MEMORY_SAVE_RAM) return g_p->card[0];   /* memory card, slot 1 */
  return (g_p && id == RETRO_MEMORY_SYSTEM_RAM) ? g_p->ram : NULL;
}
RETRO_API size_t retro_get_memory_size(unsigned id) {
  if (g_p && id == RETRO_MEMORY_SAVE_RAM) return CARD_SIZE;
  return (g_p && id == RETRO_MEMORY_SYSTEM_RAM) ? RAM_SIZE : 0;
}
