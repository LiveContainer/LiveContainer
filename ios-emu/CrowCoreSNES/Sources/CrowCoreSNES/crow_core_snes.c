#include "snes_prefix.h"
#include "crow_retro_core.h"
/* libretro.h here has no prototypes; the prefix header renames these to snes_retro_*. */
void retro_set_environment(retro_environment_t);
void retro_set_video_refresh(retro_video_refresh_t);
void retro_set_audio_sample(retro_audio_sample_t);
void retro_set_audio_sample_batch(retro_audio_sample_batch_t);
void retro_set_input_poll(retro_input_poll_t);
void retro_set_input_state(retro_input_state_t);
void retro_init(void);
void retro_deinit(void);
unsigned retro_api_version(void);
void retro_get_system_info(struct retro_system_info *);
void retro_get_system_av_info(struct retro_system_av_info *);
void retro_set_controller_port_device(unsigned, unsigned);
void retro_reset(void);
void retro_run(void);
size_t retro_serialize_size(void);
bool retro_serialize(void *, size_t);
bool retro_unserialize(const void *, size_t);
bool retro_load_game(const struct retro_game_info *);
void retro_unload_game(void);
void *retro_get_memory_data(unsigned);
size_t retro_get_memory_size(unsigned);
static const CrowRetroCore core = {
    .id = "snes",
    .set_environment = retro_set_environment,
    .set_video_refresh = retro_set_video_refresh,
    .set_audio_sample = retro_set_audio_sample,
    .set_audio_sample_batch = retro_set_audio_sample_batch,
    .set_input_poll = retro_set_input_poll,
    .set_input_state = retro_set_input_state,
    .init = retro_init,
    .deinit = retro_deinit,
    .api_version = retro_api_version,
    .get_system_info = retro_get_system_info,
    .get_system_av_info = retro_get_system_av_info,
    .set_controller_port_device = retro_set_controller_port_device,
    .reset = retro_reset,
    .run = retro_run,
    .serialize_size = retro_serialize_size,
    .serialize = retro_serialize,
    .unserialize = retro_unserialize,
    .load_game = retro_load_game,
    .unload_game = retro_unload_game,
    .get_memory_data = retro_get_memory_data,
    .get_memory_size = retro_get_memory_size,
};
const CrowRetroCore *crow_retro_core_snes(void) { return &core; }
