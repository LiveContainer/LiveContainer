#include "snes_prefix.h"
#include "crow_retro_core.h"
static const CrowRetroCore core = {
    .id = "snes",
    .set_environment = snes_retro_set_environment,
    .set_video_refresh = snes_retro_set_video_refresh,
    .set_audio_sample = snes_retro_set_audio_sample,
    .set_audio_sample_batch = snes_retro_set_audio_sample_batch,
    .set_input_poll = snes_retro_set_input_poll,
    .set_input_state = snes_retro_set_input_state,
    .init = snes_retro_init,
    .deinit = snes_retro_deinit,
    .api_version = snes_retro_api_version,
    .get_system_info = snes_retro_get_system_info,
    .get_system_av_info = snes_retro_get_system_av_info,
    .set_controller_port_device = snes_retro_set_controller_port_device,
    .reset = snes_retro_reset,
    .run = snes_retro_run,
    .serialize_size = snes_retro_serialize_size,
    .serialize = snes_retro_serialize,
    .unserialize = snes_retro_unserialize,
    .load_game = snes_retro_load_game,
    .unload_game = snes_retro_unload_game,
    .get_memory_data = snes_retro_get_memory_data,
    .get_memory_size = snes_retro_get_memory_size,
};
const CrowRetroCore *crow_retro_core_snes(void) { return &core; }
