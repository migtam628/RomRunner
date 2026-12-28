// A tiny libretro core for bridge tests: every frame it draws what it read
// from the input callbacks, so a test can check values arrive exactly.
// Pixel 0..3 = left X, left Y, right X, right Y (int16 in the low 16 bits);
// pixel 4 = joypad bitmask.
#include "../src/third_party/libretro.h"
#include <string.h>

static retro_video_refresh_t video;
static retro_input_state_t input;
static retro_input_poll_t poll_;
static retro_environment_t env;
static uint32_t fb[16 * 16];

RETRO_API void retro_set_environment(retro_environment_t cb) { env = cb; }
RETRO_API void retro_set_video_refresh(retro_video_refresh_t cb) { video = cb; }
RETRO_API void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
RETRO_API void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { (void)cb; }
RETRO_API void retro_set_input_poll(retro_input_poll_t cb) { poll_ = cb; }
RETRO_API void retro_set_input_state(retro_input_state_t cb) { input = cb; }
RETRO_API void retro_init(void) {}
RETRO_API void retro_deinit(void) {}
RETRO_API unsigned retro_api_version(void) { return RETRO_API_VERSION; }
RETRO_API void retro_get_system_info(struct retro_system_info *i) {
  memset(i, 0, sizeof *i);
  i->library_name = "probe";
  i->library_version = "1";
  i->valid_extensions = "bin";
  i->need_fullpath = true;
}
RETRO_API void retro_get_system_av_info(struct retro_system_av_info *i) {
  memset(i, 0, sizeof *i);
  i->geometry.base_width = i->geometry.max_width = 16;
  i->geometry.base_height = i->geometry.max_height = 16;
  i->geometry.aspect_ratio = 1;
  i->timing.fps = 60;
  i->timing.sample_rate = 48000;
}
RETRO_API void retro_set_controller_port_device(unsigned p, unsigned d) { (void)p; (void)d; }
RETRO_API void retro_reset(void) {}
RETRO_API void retro_run(void) {
  poll_();
  for (unsigned s = 0; s < 2; s++)
    for (unsigned a = 0; a < 2; a++) fb[s * 2 + a] = (uint16_t)input(0, RETRO_DEVICE_ANALOG, s, a);
  fb[4] = (uint16_t)input(0, RETRO_DEVICE_JOYPAD, 0, RETRO_DEVICE_ID_JOYPAD_MASK);
  video(fb, 16, 16, 16 * 4);
}
RETRO_API size_t retro_serialize_size(void) { return 0; }
RETRO_API bool retro_serialize(void *d, size_t s) { (void)d; (void)s; return false; }
RETRO_API bool retro_unserialize(const void *d, size_t s) { (void)d; (void)s; return false; }
RETRO_API bool retro_load_game(const struct retro_game_info *g) {
  (void)g;
  enum retro_pixel_format f = RETRO_PIXEL_FORMAT_XRGB8888;
  return env(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &f);
}
RETRO_API void retro_unload_game(void) {}
RETRO_API void *retro_get_memory_data(unsigned id) { (void)id; return NULL; }
RETRO_API size_t retro_get_memory_size(unsigned id) { (void)id; return 0; }
RETRO_API void retro_cheat_reset(void) {}
RETRO_API void retro_cheat_set(unsigned i, bool e, const char *c) { (void)i; (void)e; (void)c; }
RETRO_API bool retro_load_game_special(unsigned t, const struct retro_game_info *i, size_t n) { (void)t; (void)i; (void)n; return false; }
RETRO_API unsigned retro_get_region(void) { return RETRO_REGION_NTSC; }
