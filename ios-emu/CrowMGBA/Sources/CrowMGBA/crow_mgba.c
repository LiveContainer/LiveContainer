// Crow's shim over mGBA's mCore API. See include/CrowMGBA.h.
#include "CrowMGBA.h"

#include <mgba/core/blip_buf.h>
#include <mgba/core/core.h>
#include <mgba/core/log.h>
#include <mgba-util/vfs.h>

#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

// largest frame any core draws (Super Game Boy border), so the buffer never needs to grow
enum { CROW_MAX_WIDTH = 256, CROW_MAX_HEIGHT = 224 };

struct CrowMGBA {
	struct mCore* core;
	color_t* video;
	int saveFD; // owned by the core's save VFile; only used for fsync while the core is alive
};

// without a logger mGBA printf()s every message, some of them every frame
static void _quietLog(struct mLogger* logger, int category, enum mLogLevel level, const char* format, va_list args) {
	(void) logger;
	(void) category;
	(void) level;
	(void) format;
	(void) args;
}

static struct mLogger _quietLogger = { .log = _quietLog, .filter = NULL };

CrowMGBA* crow_mgba_create(const char* romPath, const char* savePath, unsigned sampleRate) {
	mLogSetDefaultLogger(&_quietLogger);
	struct mCore* core = mCoreFind(romPath);
	if (!core) {
		return NULL;
	}
	if (!core->init(core)) {
		return NULL; // only fails when out of memory
	}
	mCoreInitConfig(core, NULL);

	CrowMGBA* emu = calloc(1, sizeof(*emu));
	color_t* video = calloc(CROW_MAX_WIDTH * CROW_MAX_HEIGHT, sizeof(color_t));
	if (!emu || !video) {
		free(emu);
		free(video);
		mCoreConfigDeinit(&core->config);
		core->deinit(core);
		return NULL;
	}
	emu->core = core;
	emu->video = video;
	emu->saveFD = -1;
	core->setVideoBuffer(core, video, CROW_MAX_WIDTH);

	if (!mCoreLoadFile(core, romPath)) {
		crow_mgba_destroy(emu);
		return NULL;
	}
	// the save must be attached before reset, which applies the game's save-type override
	if (savePath) {
		int fd = open(savePath, O_CREAT | O_RDWR, 0666);
		struct VFile* vf = VFileFromFD(fd);
		if (vf && core->loadSave(core, vf)) {
			emu->saveFD = fd;
		} else if (vf) {
			vf->close(vf);
		}
	}
	core->reset(core);
	blip_set_rates(core->getAudioChannel(core, 0), core->frequency(core), sampleRate);
	blip_set_rates(core->getAudioChannel(core, 1), core->frequency(core), sampleRate);
	return emu;
}

void crow_mgba_destroy(CrowMGBA* emu) {
	if (!emu) {
		return;
	}
	crow_mgba_flush_save(emu);
	emu->core->unloadROM(emu->core);
	mCoreConfigDeinit(&emu->core->config);
	emu->core->deinit(emu->core);
	free(emu->video);
	free(emu);
}

void crow_mgba_reset(CrowMGBA* emu) {
	emu->core->reset(emu->core);
}

void crow_mgba_run_frame(CrowMGBA* emu) {
	emu->core->runFrame(emu->core);
}

void crow_mgba_set_keys(CrowMGBA* emu, uint32_t keys) {
	emu->core->setKeys(emu->core, keys);
}

const void* crow_mgba_video(CrowMGBA* emu, unsigned* width, unsigned* height, size_t* bytesPerRow) {
	emu->core->desiredVideoDimensions(emu->core, width, height);
	*bytesPerRow = CROW_MAX_WIDTH * sizeof(color_t);
	return emu->video;
}

size_t crow_mgba_read_audio(CrowMGBA* emu, int16_t* out, size_t maxFrames) {
	struct blip_t* left = emu->core->getAudioChannel(emu->core, 0);
	struct blip_t* right = emu->core->getAudioChannel(emu->core, 1);
	int frames = blip_samples_avail(left);
	if (frames > (int) maxFrames) {
		frames = (int) maxFrames;
	}
	if (frames <= 0) {
		return 0;
	}
	blip_read_samples(left, out, frames, 1);
	blip_read_samples(right, out + 1, frames, 1);
	return (size_t) frames;
}

void crow_mgba_flush_save(CrowMGBA* emu) {
	if (emu->saveFD >= 0) {
		fsync(emu->saveFD);
	}
}

size_t crow_mgba_state_size(CrowMGBA* emu) {
	return emu->core->stateSize(emu->core);
}

bool crow_mgba_save_state(CrowMGBA* emu, void* out) {
	return emu->core->saveState(emu->core, out);
}

bool crow_mgba_load_state(CrowMGBA* emu, const void* in) {
	return emu->core->loadState(emu->core, in);
}
