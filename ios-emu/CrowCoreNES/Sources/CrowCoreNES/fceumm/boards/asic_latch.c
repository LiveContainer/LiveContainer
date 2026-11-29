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
#include "asic_latch.h"

static void (*Latch_cbSync)();
static uint16_t Latch_from, Latch_to;
static void (*Latch_cbWrite)(uint16_t*, uint8_t*, uint8_t);
uint16_t Latch_address;
uint8_t Latch_data;

static SFORMAT Latch_state[] = {
	{&Latch_address, 2 | FCEUSTATE_RLSB, "LATA" },
	{&Latch_data,    1, "LATD" },
	{ 0 }
};

DECLFW (Latch_write) {
	uint16_t newAddress = A &0xFFFF;
	if (Latch_cbWrite) Latch_cbWrite(&newAddress, &V, CartBR(A));
	Latch_address = newAddress;
	Latch_data = V;
	Latch_cbSync();
}

void Latch_clear(void) {
	Latch_address = 0;
	Latch_data = 0;
	Latch_cbSync();
}

static void Latch_setHandlers() {
	SetReadHandler(0x6000, 0xFFFF, CartBR);
	SetWriteHandler(0x6000, 0x7FFF, CartBW);
	SetWriteHandler(Latch_from, Latch_to, Latch_write);
}

static void Latch_configure (void (*sync)(), uint16_t from, uint16_t to, void (*write)(uint16_t*, uint8_t*, uint8_t)) {
	Latch_cbSync = sync;
	Latch_from = from;
	Latch_to = to;
	Latch_cbWrite = write;
}

void Latch_activate (uint8_t clear, void (*sync)(), uint16_t from, uint16_t to, void (*write)(uint16_t*, uint8_t*, uint8_t)) {
	Latch_configure(sync, from, to, write);
	Latch_setHandlers();
	if (clear)
		Latch_clear();
	else
		Latch_cbSync();
}

void Latch_addExState(void) {
	AddExState(Latch_state, ~0, 0, 0);
}

void Latch_restore (int version) {
	Latch_cbSync();
}

void Latch_power(void) {
	Latch_setHandlers();
	Latch_clear();
	if (PRGsize[0x10]) FCEU_CheatAddRAM((PRGsize[0x10] >> 10) < 8 ? (PRGsize[0x10] >> 10) : 8, 0x6000, PRGptr[0x10]);
}

void Latch_init (CartInfo *info, void (*sync)(), uint16_t from, uint16_t to, void (*write)(uint16_t*, uint8_t*, uint8_t)) {
	Latch_addExState();
	Latch_configure(sync, from, to, write);
	info->Power = Latch_power;
	info->Reset = Latch_cbSync;
	GameStateRestore = Latch_restore;
}
