// Small C API over mGBA (vendored in ../mgba, MPL-2.0) for Crow's Swift host.
// Swift only sees this header, so mGBA's build-flag-dependent structs never cross into Swift.
#ifndef CROW_MGBA_H
#define CROW_MGBA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CrowMGBA CrowMGBA;

/// Loads a GBA/GB/GBC ROM, backs battery saves with savePath (created if missing) and resets.
/// Audio comes out at sampleRate. Returns NULL if the file is not a ROM mGBA can run.
CrowMGBA* crow_mgba_create(const char* romPath, const char* savePath, unsigned sampleRate);
void crow_mgba_destroy(CrowMGBA* emu);

void crow_mgba_reset(CrowMGBA* emu);
void crow_mgba_run_frame(CrowMGBA* emu);
/// Key bits in mGBA order (A, B, Select, Start, Right, Left, Up, Down, R, L).
void crow_mgba_set_keys(CrowMGBA* emu, uint32_t keys);

/// Current frame: 4 bytes per pixel, memory order R, G, B, X. Valid until the next run_frame.
const void* crow_mgba_video(CrowMGBA* emu, unsigned* width, unsigned* height, size_t* bytesPerRow);
/// Copies up to maxFrames stereo frames (interleaved int16) produced so far. Returns frames copied.
size_t crow_mgba_read_audio(CrowMGBA* emu, int16_t* out, size_t maxFrames);

/// fsync of the battery save file (mGBA itself writes save changes into it a few frames after the game does).
void crow_mgba_flush_save(CrowMGBA* emu);

size_t crow_mgba_state_size(CrowMGBA* emu);
bool crow_mgba_save_state(CrowMGBA* emu, void* out);
bool crow_mgba_load_state(CrowMGBA* emu, const void* in);

#ifdef __cplusplus
}
#endif

#endif
