#ifndef CROW_RETRO_CORE_H
#define CROW_RETRO_CORE_H
#include "libretro.h"

/* Every statically linked libretro core is compiled with its retro_* symbols renamed (a prefix header that
 * #defines each retro_x to <id>_retro_x), so several cores can live in one binary. It then exposes this table. */
typedef struct CrowRetroCore {
    const char *id;                    /* "nes", "snes", ... */
    void (*set_environment)(retro_environment_t);
    void (*set_video_refresh)(retro_video_refresh_t);
    void (*set_audio_sample)(retro_audio_sample_t);
    void (*set_audio_sample_batch)(retro_audio_sample_batch_t);
    void (*set_input_poll)(retro_input_poll_t);
    void (*set_input_state)(retro_input_state_t);
    void (*init)(void);
    void (*deinit)(void);
    unsigned (*api_version)(void);
    void (*get_system_info)(struct retro_system_info *);
    void (*get_system_av_info)(struct retro_system_av_info *);
    void (*set_controller_port_device)(unsigned, unsigned);
    void (*reset)(void);
    void (*run)(void);
    size_t (*serialize_size)(void);
    bool (*serialize)(void *, size_t);
    bool (*unserialize)(const void *, size_t);
    bool (*load_game)(const struct retro_game_info *);
    void (*unload_game)(void);
    void *(*get_memory_data)(unsigned);
    size_t (*get_memory_size)(unsigned);
} CrowRetroCore;

#endif
