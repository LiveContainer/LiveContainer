#include "crow_prefix.h"
/* FCEUmm - NES/Famicom Emulator
 *
 * Copyright notice for this file:
 *  Copyright (C) 2020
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
 *
 *
 */

#include "mapinc.h"
#include "asic_mmc3.h"

static uint8_t submapper;
static uint8_t reg;
static uint8_t pad;

static void sync () {
	int prgAND, chrAND, prgOR, chrOR;
	if (submapper == 1) {
		prgAND = 0x0F;
		chrAND = 0x7F;
		prgOR = reg &0x20 | reg <<1 &0x10;
		chrOR = reg <<3 &0x180;
	} else {
		prgAND = reg &0x20? 0x1F: 0x0F;
		chrAND = reg &0x20? 0xFF: 0x7F;
		prgOR = reg <<1;
		chrOR = reg <<4;
	}
	MMC3_syncPRG(prgAND, prgOR &~prgAND);
	MMC3_syncCHR(chrAND, chrOR &~chrAND);
	MMC3_syncMirror();
}

static int getPRGBank (uint8_t bank) {
	if (reg &0x02) {
		int mask = reg &0x01? 3: 1;
		return MMC3_getPRGBank(0) &~mask | bank &mask;
	} else
		return MMC3_getPRGBank(bank);
}

static DECLFW (writeReg) {
	reg = A &0xFF;
	sync();
}

static DECLFR (interceptPRGRead0) {
	return reg &0x40? CartBR(A &~0xF | pad &0xF): CartBR(A);
}

static DECLFR (interceptPRGRead1) {
	return reg &0x40 && pad &1 || reg &0x80 && pad &2? X.DB: CartBR(A);
}

static void reset () {
	reg = 0;
	pad++;
	MMC3_clear();
}

static void power () {
	reg = 0;
	pad = 0;
	MMC3_power();
	SetReadHandler(0x8000, 0xFFFF, submapper == 1? interceptPRGRead1: interceptPRGRead0);
}

void Mapper568_Init (CartInfo *info) {
	submapper = info->submapper;
	MMC3_init(info, sync, MMC3_TYPE_AX5202P, getPRGBank, NULL, NULL, writeReg);
	info->Power = power;
	info->Reset = reset;
	AddExState(&reg, 1, 0, "EXPR");
	AddExState(&pad, 1, 0, "DIPS");
}
