#include "crow_prefix.h"
#ifndef _FCEU_VIDEO_H
#define _FCEU_VIDEO_H

int FCEU_InitVirtualVideo(void);
void FCEU_KillVirtualVideo(void);
extern uint8_t *XBuf;
extern uint8_t *XDBuf;
extern int show_crosshair;
void FCEU_DrawNumberRow(uint8_t *XBuf, int *nstatus, int cur);

#endif
