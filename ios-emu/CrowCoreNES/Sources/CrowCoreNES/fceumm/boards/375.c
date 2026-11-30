#include "crow_prefix.h"
/* FCEUmm - NES/Famicom Emulator
 *
 * Copyright notice for this file:
 * Copyright (C) 2022
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.
 */

#include "mapinc.h"

static uint8_t *WRAM = NULL;
static uint32_t WRAMSIZE;

static uint16_t addrlatch;
static uint8_t datalatch;

static void Sync(void) {
	uint32_t S = addrlatch & 1;
	uint32_t p = ((addrlatch >> 2) & 0x1F) + ((addrlatch & 0x100) >> 3) + ((addrlatch & 0x400) >> 4);
	uint32_t L = (addrlatch >> 9) & 1;
	uint32_t p_8000 = p;

	if ((addrlatch >> 11) & 1)
		p_8000 = (p & 0x7E) | (datalatch & 7);

	if ((addrlatch >> 7) & 1) {
		if (S) {
			setprg32(0x8000, p >> 1);
		} else {
			setprg16(0x8000, p_8000);
			setprg16(0xC000, p);
		}
	} else {
		if (S) {
			if (L) {
				setprg16(0x8000, p_8000 & 0x7E);
				setprg16(0xC000, p | 7);
			} else {
				setprg16(0x8000, p_8000 & 0x7E);
				setprg16(0xC000, p & 0x78);
			}
		} else {
			if (L) {
				setprg16(0x8000, p_8000);
				setprg16(0xC000, p | 7);
			} else {
				setprg16(0x8000, p_8000);
				setprg16(0xC000, p & 0x78);
			}
		}
	}

	if ((addrlatch & 0x80) == 0x80)
		/* CHR-RAM write protect hack, needed for some multicarts */
		SetupCartCHRMapping(0, CHRptr[0], 0x2000, 0);
	else
		SetupCartCHRMapping(0, CHRptr[0], 0x2000, 1);

	setmirror(((addrlatch >> 1) & 1) ^ 1);
	setchr8(0);
	setprg8r(0x10, 0x6000, 0);
}

static DECLFW(M375Write) {
	if (addrlatch & 0x800)
		datalatch = V;
	else {
		addrlatch = A;
		datalatch = V;
	}
	Sync();
}

static void M375Reset(void) {
	addrlatch = 0;
	datalatch = 0;
	Sync();
}

static void M375Power(void) {
	addrlatch = 0;
	datalatch = 0;
	Sync();
	setchr8(0);
	SetReadHandler(0x8000, 0xFFFF, CartBR);
	SetWriteHandler(0x8000, 0xFFFF, M375Write);
	if (WRAMSIZE) {
		SetReadHandler(0x6000, 0xFFFF, CartBR);
		SetWriteHandler(0x6000, 0x7FFF, CartBW);
		FCEU_CheatAddRAM(WRAMSIZE >> 10, 0x6000, WRAM);
	}
}

static void StateRestore(int version) {
	Sync();
}

static void M375Close(void) {
	if (WRAM)
		FCEU_gfree(WRAM);
	WRAM = NULL;
}

void Mapper375_Init(CartInfo *info) {
	info->Power = M375Power;
	info->Reset = M375Reset;
	info->Close = M375Close;
	GameStateRestore = StateRestore;
	AddExState(&addrlatch, 2, 1, "ADDR");
	AddExState(&datalatch, 1, 0, "DATA");

	WRAMSIZE = 8192;
	WRAM = (uint8_t*)FCEU_gmalloc(WRAMSIZE);
	SetupCartPRGMapping(0x10, WRAM, WRAMSIZE, 1);
	AddExState(WRAM, WRAMSIZE, 0, "WRAM");
}
