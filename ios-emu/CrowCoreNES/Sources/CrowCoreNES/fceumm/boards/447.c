#include "crow_prefix.h"
/* FCE Ultra - NES/Famicom Emulator
 *
 * Copyright notice for this file:
 *  Copyright (C) 2025 NewRisingSun
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301  USA
 */

#include "mapinc.h"
#include "asic_vrc2and4.h"
#include "cartram.h"

static uint8_t submapper;
static uint8_t reg;
static uint8_t pad;

static void sync () {
	if (submapper == 2) {
		VRC24_syncPRG(0x1F, reg <<4 &~0x1F);
		VRC24_syncCHR(0x7F, reg <<6 &~0x7F);
	} else {
		VRC24_syncPRG(0x0F, reg <<4);
		VRC24_syncCHR(0x7F, reg <<7);
	}
	VRC24_syncMirror();
	VRC24_syncWRAM(0);
}

static int getPRGBank (uint8_t bank) {
	if (reg &0x04) {
		int mask = reg &(submapper == 0? 0x02: 0x08) ? 1: 3;
		return VRC24_getPRGBank(bank &1) &~mask | bank &mask;
	} else
		return VRC24_getPRGBank(bank);
}

static DECLFR (readPRG) {
	return CartBR(reg &0x08 && ~reg &0x04? (A &~0x03 | pad &0x03): A);
}

static DECLFW (writeReg) {
	if (~reg &0x01) {
		reg = A &0xFF;
		sync();
	}
	CartBW(A, V);
}

static void power (void) {
	reg = 0;
	pad = 0;
	VRC24_power();
	if (submapper == 0 || submapper == 2) SetReadHandler(0x8000, 0xFFFF, readPRG);
}

static void reset (void) {
	reg = 0;
	pad++;
	VRC24_clear();
}

void Mapper447_Init (CartInfo *info) {
	submapper = info->submapper;
	if (submapper == 2)
		VRC4_init(info, sync, 0x02, 0x04, 0, getPRGBank, NULL, NULL, writeReg, NULL );
	else
		VRC4_init(info, sync, 0x04, 0x08, 0, getPRGBank, NULL, NULL, writeReg, NULL );
	WRAM_init(info, 2);
	info->Power = power;
	info->Reset = reset;
	AddExState(&reg, 1, 0, "EXPR");
	if (submapper == 0) AddExState(&pad, 1, 0, "DIPS");
}
