#include "crow_prefix.h"
#ifndef _FCEU_PPU_H
#define _FCEU_PPU_H

void FCEUPPU_Init(void);
void FCEUPPU_Reset(void);
void FCEUPPU_Power(void);
int FCEUPPU_Loop(int skip);

void FCEUPPU_LineUpdate(void);
void FCEUPPU_SetVideoSystem(int w);

extern void (*GameHBIRQHook)(void), (*GameHBIRQHook2)(void);
extern void FP_FASTAPASS(1) (*PPU_hook)(uint32_t A);

/* For cart.c and banksw.h, mostly */
extern uint8_t NTARAM[0x800], *vnapage[4];
extern uint8_t PPUNTARAM;
extern uint8_t PPUCHRRAM;

void FCEUPPU_SaveState(void);
void FCEUPPU_LoadState(int version);

extern int scanline;
extern uint8_t PPU[4];

#endif
