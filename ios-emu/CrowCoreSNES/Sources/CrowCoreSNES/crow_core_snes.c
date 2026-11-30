#include "snes_prefix.h"
#include "crow_retro_core.h"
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
