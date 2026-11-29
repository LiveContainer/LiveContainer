#include "crow_prefix.h"
/* FCE Ultra - NES/Famicom Emulator
 *
 * Copyright notice for this file:
 *  Copyright (C) 2002 Xodnizel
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
 * FDS Conversion
 *
 */

#include "mapinc.h"

static uint8_t WRAM[2048];

static void MALEEPower(void) {
	setprg2r(0x10, 0x7000, 0);
	SetReadHandler(0x8000, 0xFFFF, CartBR);
	SetReadHandler(0x6000, 0x67FF, CartBR);
	SetReadHandler(0x7000, 0x77FF, CartBR);
	SetWriteHandler(0x7000, 0x77FF, CartBW);
	setprg2(0x6000, 16);
	setprg32(0x8000, 0);
	setchr8(0);
}

void MALEE_Init(CartInfo *info) {
	info->Power = MALEEPower;
	SetupCartPRGMapping(0x10, WRAM, 2048, 1);
	AddExState(WRAM, 2048, 0, "WRAM");
}
