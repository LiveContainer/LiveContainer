#include "crow_prefix.h"
#include "CrowCoreNES.h"
static const CrowRetroCore nes_core = {
    "nes", retro_set_environment, retro_set_video_refresh, retro_set_audio_sample,
    retro_set_audio_sample_batch, retro_set_input_poll, retro_set_input_state,
    retro_init, retro_deinit, retro_api_version, retro_get_system_info, retro_get_system_av_info,
    retro_set_controller_port_device, retro_reset, retro_run, retro_serialize_size,
    retro_serialize, retro_unserialize, retro_load_game, retro_unload_game,
    retro_get_memory_data, retro_get_memory_size
};
const CrowRetroCore *crow_retro_core_nes(void) { return &nes_core; }
