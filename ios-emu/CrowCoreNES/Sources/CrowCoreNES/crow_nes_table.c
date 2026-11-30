#include "crow_prefix.h"
#include "CrowCoreNES.h"
/* libretro.h here has no prototypes; the prefix header renames these to nes_retro_*. */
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
static const CrowRetroCore nes_core = {
    "nes", retro_set_environment, retro_set_video_refresh, retro_set_audio_sample,
    retro_set_audio_sample_batch, retro_set_input_poll, retro_set_input_state,
    retro_init, retro_deinit, retro_api_version, retro_get_system_info, retro_get_system_av_info,
    retro_set_controller_port_device, retro_reset, retro_run, retro_serialize_size,
    retro_serialize, retro_unserialize, retro_load_game, retro_unload_game,
    retro_get_memory_data, retro_get_memory_size
};
const CrowRetroCore *crow_retro_core_nes(void) { return &nes_core; }
