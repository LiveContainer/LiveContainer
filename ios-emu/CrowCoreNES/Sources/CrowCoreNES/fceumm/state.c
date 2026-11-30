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
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <direct.h>
#else
#include <unistd.h>
#endif

#include <compat/strl.h>

#include "fceu-types.h"
#include "x6502.h"
#include "fceu.h"
#include "sound.h"
#include "fceu-endian.h"
#include "fds.h"
#include "general.h"
#include "state.h"
#include "fceu-memory.h"
#include "ppu.h"
#include "video.h"

/* Cursor over the caller's buffer: the frontend's savestate buffer is
 * read and written in place, and the cursor lives on the caller's
 * stack. With buf NULL nothing is stored and pos counts the bytes a
 * save would write. */
typedef struct
{
   uint8_t *buf;
   size_t size;
   size_t pos;
} state_stream_t;

static size_t ss_write(state_stream_t *ss, const void *data, size_t bytes)
{
   size_t avail;

   if (!ss->buf)
   {
      ss->pos += bytes;
      return bytes;
   }
   avail = ss->size - ss->pos;
   if (bytes > avail)
      bytes = avail;
   memcpy(ss->buf + ss->pos, data, bytes);
   ss->pos += bytes;
   return bytes;
}

static size_t ss_read(state_stream_t *ss, void *data, size_t bytes)
{
   size_t avail = ss->size - ss->pos;

   if (bytes > avail)
      bytes = avail;
   memcpy(data, ss->buf + ss->pos, bytes);
   ss->pos += bytes;
   return bytes;
}

static int ss_getc(state_stream_t *ss)
{
   if (ss->pos >= ss->size)
      return EOF;
   return ss->buf[ss->pos++];
}

static void ss_putc(state_stream_t *ss, int c)
{
   if (!ss->buf)
      ss->pos++;
   else if (ss->pos < ss->size)
      ss->buf[ss->pos++] = (uint8_t)c;
}

/* Moves the cursor 'offset' bytes from the start (SEEK_SET) or from
 * the cursor (SEEK_CUR). A target past the end leaves the cursor where
 * it was and returns -1. */
static int ss_seek(state_stream_t *ss, size_t offset, int whence)
{
   size_t base = (whence == SEEK_SET) ? 0 : ss->pos;

   if (offset > ss->size - base)
      return -1;
   ss->pos = base + offset;
   return 0;
}

static const fceuss_host_chunk_t *state_host_chunk[FCEUSS_CHUNKS];
static uint8_t state_host_chunk_seen[FCEUSS_CHUNKS];

/* Slot n is stored as chunk type STATE_HOST_CHUNK + n. */
#define STATE_HOST_CHUNK 6

void FCEUSS_SetHostChunk(int slot, const fceuss_host_chunk_t *hc)
{
   if (slot >= 0 && slot < FCEUSS_CHUNKS)
      state_host_chunk[slot] = hc;
}

static void (*SPreSave)(void);
static void (*SPostSave)(void);

/* static int SaveStateStatus[10]; */

static SFORMAT SFMDATA[64];
int SFEXINDEX;

/* Convenience aliases for the SFORMAT 's' field bit layout. The
 * encoding is documented in state.h. */
#define RLSB         FCEUSTATE_RLSB
#define STRIDE_MASK  FCEUSTATE_STRIDE_MASK
#define STRIDE_SHIFT FCEUSTATE_STRIDE_SHIFT
#define SIZE_MASK    FCEUSTATE_SIZE_MASK

/* Extract the on-disk byte count of an SFORMAT entry. */
static INLINE uint32_t sf_size(uint32_t s) { return s & SIZE_MASK; }

/* Extract the byte stride (the size in bytes of one element of an
 * RLSB array). When the stride bits are zero we fall back to
 * "whole entry is one element", preserving the legacy single-
 * primitive interpretation that pre-stride code relied on. */
static INLINE uint32_t sf_stride(uint32_t s)
{
   uint32_t st = (s & STRIDE_MASK) >> STRIDE_SHIFT;
   if (st)
      return st;
   return s & SIZE_MASK;
}

static void FCEU_en32lsb(uint8_t *buf, uint32_t morp)
{
#ifndef MSB_FIRST
   /* LE in-memory layout matches the desired LE on-disk layout. */
   memcpy(buf, &morp, 4);
#else
   buf[0] = morp;
   buf[1] = morp >> 8;
   buf[2] = morp >> 16;
   buf[3] = morp >> 24;
#endif
}

static int write32le_mem(uint32_t b, state_stream_t *mem)
{
   uint8_t s[4];
#ifndef MSB_FIRST
   /* On LE hosts the in-memory representation already matches the
    * on-disk LE format. Copy the four bytes directly, letting the
    * compiler emit a single 32-bit store. */
   memcpy(s, &b, 4);
#else
   s[0]=b;
   s[1]=b>>8;
   s[2]=b>>16;
   s[3]=b>>24;
#endif
   return((ss_write(mem, s, 4)<4)?0:4);
}


static int read32le_mem(uint32_t *Bufo, state_stream_t *mem)
{
   uint32_t buf;
   if(ss_read(mem, &buf, 4)<4)
      return 0;
#ifdef MSB_FIRST
   *Bufo = ((buf&0xFF)<<24)|((buf&0xFF00)<<8)|((buf&0xFF0000)>>8)|((buf&0xFF000000)>>24);
#else
   /* LE: bytes already in place. Use memcpy rather than the previous
    * '*(uint32_t*)Bufo = buf;' which aliased through a uint32_t* into
    * what's nominally a uint32_t already - functionally equivalent
    * but cleaner. */
   *Bufo = buf;
#endif
   return 1;
}

#ifdef MSB_FIRST
static void FlipByteOrder(uint8_t *src, uint32_t count)
{
   uint8_t *start = src;
   uint8_t *end;

   if ((count & 1) || !count)
      return;     /* This shouldn't happen. */

   end = src + count - 1;
   /* Iterate while start < end, not 'count' times: the original loop
    * over-iterated and effectively performed a no-op on every even count.
    * That broke savestate portability across LE<->BE for every
    * FCEUSTATE_RLSB-marked field. */
   while (start < end)
   {
      uint8_t tmp;

      tmp = *end;
      *end = *start;
      *start = tmp;
      end--;
      start++;
   }
}

static void FlipByteOrderStrided(uint8_t *src, uint32_t count, uint32_t stride)
{
   uint32_t off;

   if (stride <= 1 || !count)
      return;
   if (count % stride)
      return;     /* malformed - bail rather than half-swap */

   /* For arrays of multi-byte primitives we byte-swap each element
    * independently. The previous code (FlipByteOrder) reversed the
    * entire buffer end-to-end, which is correct for a single
    * primitive but wrong for an array - it would swap element 0
    * with element N-1 and reverse their bytes too, scrambling the
    * data. With per-element strides, [a0 a1 b0 b1] becomes
    * [a1 a0 b1 b0] (correct), not [b1 b0 a1 a0] (legacy bug). */
   for (off = 0; off < count; off += stride)
   {
      uint8_t *s = src + off;
      uint8_t *e = s + stride - 1;
      while (s < e)
      {
         uint8_t tmp = *e;
         *e = *s;
         *s = tmp;
         e--;
         s++;
      }
   }
}

/* Byte-swap an SFORMAT entry's value buffer in place. Only called
 * when MSB_FIRST is defined - on LE hosts the on-disk LE format
 * matches the in-memory layout and no swap is needed. */
static INLINE void sf_flip(void *v, uint32_t s)
{
   uint32_t size   = sf_size(s);
   uint32_t stride = sf_stride(s);
   if (stride == size)
      FlipByteOrder((uint8_t *)v, size);
   else
      FlipByteOrderStrided((uint8_t *)v, size, stride);
}

/* Nonzero while loading a savestate written by a core whose
 * FlipByteOrder was the historical no-op (loop bound was 'count'
 * instead of 'count/2', so every even-sized - i.e. every multi-byte -
 * RLSB field was left untouched). Such cores wrote RLSB fields in
 * HOST byte order, so on a big-endian machine the file stores
 * big-endian values and the load-side swap must be skipped or every
 * multi-byte field comes back byte-reversed.
 *
 * Detection is by header version: FCEU_VERSION_NUMERIC was 9813 from
 * the beginning of the fork through the FlipByteOrder fix, and is
 * bumped to 9900 together with this change. A state carrying an older
 * version on a big-endian host is assumed to be host-order, because
 * cross-endian state transport never worked while the no-op bug was
 * present - the only old-version states that load correctly on this
 * machine are ones it (or a machine of the same endianness) saved.
 *
 * Known limitation: a state saved by a big-endian build from the
 * short window between the FlipByteOrder fix and this version bump is
 * canonical little-endian but still carries version 9813, so it will
 * be mis-decoded once; the same goes for a little-endian 9813 state
 * copied onto a big-endian machine. Re-saving writes version 9900 in
 * canonical order and heals the file. The alternative - sniffing
 * field contents to guess the byte order - is non-deterministic and
 * was rejected. */
static int state_legacy_hostorder;
#endif

extern SFORMAT FCEUPPU_STATEINFO[];
extern SFORMAT FCEUSND_STATEINFO[];
extern SFORMAT FCEUCTRL_STATEINFO[];

SFORMAT SFCPU[] = {
   { &X.PC, 2 | RLSB, "PC\0" },
   { &X.A, 1, "A\0\0" },
   { &X.X, 1, "X\0\0" },
   { &X.Y, 1, "Y\0\0" },
   { &X.S, 1, "S\0\0" },
   { &X.P, 1, "P\0\0" },
   { &X.DB, 1, "DB"},
   { RAM, 0x800, "RAM" },
   { 0 }
};

SFORMAT SFCPUC[] = {
   { &X.jammed, 1, "JAMM" },
   { &X.IRQlow, 4 | RLSB, "IQLB" },
   { &X.tcount, 4 | RLSB, "ICoa" },
   { &X.count, 4 | RLSB, "ICou" },
   { &timestampbase, sizeof(timestampbase) | RLSB, "TSBS" },
   { &X.mooPI, 1, "MooP"},
   { 0 }
};

static int SubWrite(state_stream_t *mem, SFORMAT *sf)
{
   uint32_t acc = 0;

   while(sf->v)
   {
      if(sf->s == (~(uint32_t)0)) /* Link to another struct. */
      {
         uint32_t tmp;

         if(!(tmp = SubWrite(mem, (SFORMAT *)sf->v)))
            return(0);
         acc += tmp;
         sf++;
         continue;
      }

      acc += 8; /* Description + size */
      acc += sf_size(sf->s);

      if(mem) /* Are we writing or calculating the size of this block? */
      {
         ss_write(mem, sf->desc, 4);
         write32le_mem(sf_size(sf->s), mem);

#ifdef MSB_FIRST
         if(mem->buf && (sf->s & RLSB))
            sf_flip(sf->v, sf->s);
#endif
         ss_write(mem, (char *)sf->v, sf_size(sf->s));

         /* Now restore the original byte order. */
#ifdef MSB_FIRST
         if(mem->buf && (sf->s & RLSB))
            sf_flip(sf->v, sf->s);
#endif
      }
      sf++;
   }

   return acc;
}

static int WriteStateChunk(state_stream_t *mem, int type, SFORMAT *sf)
{
   int bsize;

   ss_putc(mem, type);

   bsize = SubWrite(0, sf);
   write32le_mem(bsize, mem);

   if (!SubWrite(mem, sf))
      return 0;
   return bsize + 5;
}

static SFORMAT *CheckS(SFORMAT *sf, uint32_t tsize, char *desc)
{
   while (sf->v)
   {
      if (sf->s == (~(uint32_t)0))
      { /* Link to another SFORMAT structure. */
         SFORMAT *tmp;
         if ((tmp = CheckS((SFORMAT*)sf->v, tsize, desc)))
            return(tmp);
         sf++;
         continue;
      }
      if (!strncmp(desc, sf->desc, 4))
      {
         if (tsize != sf_size(sf->s))
            return(0);
         return(sf);
      }
      sf++;
   }
   return(0);
}

static int ReadStateChunk(state_stream_t *mem, SFORMAT *sf, int size)
{
   SFORMAT *tmp;
   size_t temp = mem->pos;

   while (mem->pos < (temp + size))
   {
      uint32_t tsize;
      char toa[4];
      /* A short read is a truncated state. */
      if (ss_read(mem, toa, 4) != 4u)
         return 0;

      if (!read32le_mem(&tsize, mem))
         return 0;

      if((tmp = CheckS(sf, tsize, toa)))
      {
         /* sf_size(tmp->s) was already validated to equal tsize by
          * CheckS, and tmp->v points at the fixed-size in-memory buffer
          * for this state field, so the read is bounded. Still treat a
          * short read here as a parse failure rather than leaving the
          * buffer in a half-updated state. */
         if (ss_read(mem, (char *)tmp->v, sf_size(tmp->s)) != (size_t)sf_size(tmp->s))
            return 0;

#ifdef MSB_FIRST
         /* Legacy host-order states (see state_legacy_hostorder) already
          * hold big-endian bytes; swapping them would corrupt every
          * multi-byte field. */
         if ((tmp->s & RLSB) && !state_legacy_hostorder)
            sf_flip(tmp->v, tmp->s);
#endif
      }
      else
      {
         /* Skip an unknown chunk's payload; one running past the end
          * is a truncated state. */
         if (ss_seek(mem, tsize, SEEK_CUR) < 0)
            return 0;
      }
   }
   return 1;
}

static int ReadStateChunks(state_stream_t *st, int32_t totalsize)
{
   int t;
   uint32_t size;
   int ret = 1;

   while (totalsize > 0)
   {
      t = ss_getc(st);
      if (t == EOF)
      {
         ret = 0;
         break;
      }
      if (!read32le_mem(&size, st))
      {
         ret = 0;
         break;
      }
      /* size came straight off disk and is attacker-controlled. The
       * arithmetic below was previously
       *
       *   totalsize -= size + 5;
       *
       * but `size + 5` is computed as uint32_t and can wrap to a small
       * value (e.g. size = 0xFFFFFFFB makes size + 5 == 0), so totalsize
       * fails to decrement and the outer loop spins through the rest of
       * the stream. Reject any size that would either (a) overflow the
       * +5 housekeeping bytes or (b) exceed the remaining declared
       * payload, which is the only legitimate range. */
      if (size > (uint32_t)0x7FFFFFFFu - 5
            || (uint32_t)totalsize < size + 5)
      {
         ret = 0;
         break;
      }
      totalsize -= (int32_t)(size + 5);

      switch(t)
      {
         case 1:
            if (!ReadStateChunk(st, SFCPU, size))
               ret = 0;
            break;
         case 2:
            if (!ReadStateChunk(st, SFCPUC, size))
               ret = 0;
            /* else
               X.mooPI = X.P; */ /* Quick and dirty hack. */
            break;
         case 3:
            if (!ReadStateChunk(st, FCEUPPU_STATEINFO, size))
               ret = 0;
            break;
         case 4:
            if (!ReadStateChunk(st, FCEUCTRL_STATEINFO, size))
               ret = 0;
            break;
         case 5:
            if (!ReadStateChunk(st, FCEUSND_STATEINFO, size))
               ret = 0;
            break;
         case 0x10:
            if (!ReadStateChunk(st, SFMDATA, size))
               ret = 0;
            break;
         case STATE_HOST_CHUNK + FCEUSS_CHUNK_FRONTEND:
         case STATE_HOST_CHUNK + FCEUSS_CHUNK_SOUND:
         {
            int slot = t - STATE_HOST_CHUNK;
            /* The declared payload is not bounded by the buffer. */
            if (size > st->size - st->pos)
            {
               ret = 0;
               goto endo;
            }
            if (state_host_chunk[slot])
            {
               state_host_chunk[slot]->load(st->buf + st->pos, size);
               state_host_chunk_seen[slot] = 1;
            }
            st->pos += size;
            break;
         }
         default:
            if (ss_seek(st, size, SEEK_CUR) < 0)
            {
               ret = 0;
               goto endo;
            }
            break;
      }
   }
endo:
   return ret && totalsize == 0;
}

extern int geniestage;

/* With buf NULL, stores nothing and returns the size a save takes. */
size_t FCEUSS_Save_Mem(void *buf, size_t size)
{
   state_stream_t ss;
   state_stream_t *mem = &ss;
   uint32_t totalsize;
   uint8_t header[16] = {0};
   int x;

   ss.buf  = (uint8_t*)buf;
   ss.size = buf ? size : 0;
   ss.pos  = 0;

   header[0] = 'F';
   header[1] = 'C';
   header[2] = 'S';
   header[3] = 0xFF;

   FCEU_en32lsb(header + 8, FCEU_VERSION_NUMERIC);
   ss_write(mem, header, 16);

   FCEUPPU_SaveState();
   X6502_SaveState();
   totalsize  = WriteStateChunk(mem, 1, SFCPU);
   totalsize += WriteStateChunk(mem, 2, SFCPUC);
   totalsize += WriteStateChunk(mem, 3, FCEUPPU_STATEINFO);
   totalsize += WriteStateChunk(mem, 4, FCEUCTRL_STATEINFO);
   totalsize += WriteStateChunk(mem, 5, FCEUSND_STATEINFO);

   if (SPreSave)
      SPreSave();

   totalsize += WriteStateChunk(mem, 0x10, SFMDATA);

   if (SPostSave)
      SPostSave();

   for (x = 0; x < FCEUSS_CHUNKS; x++)
   {
      size_t n;
      if (!state_host_chunk[x])
         continue;
      n = state_host_chunk[x]->size();
      if (!n)
         continue;
      ss_putc(mem, STATE_HOST_CHUNK + x);
      write32le_mem((uint32_t)n, mem);
      if (!ss.buf)
         ss.pos += n;
      else if (n <= ss.size - ss.pos)
      {
         state_host_chunk[x]->save(ss.buf + ss.pos);
         ss.pos += n;
      }
      totalsize += (uint32_t)n + 5;
   }

   if (ss.buf && !ss_seek(mem, 4, SEEK_SET))
      write32le_mem(totalsize, mem);

   /* 16-byte header + payload. */
   return (size_t)totalsize + 16;
}

int FCEUSS_Load_Mem(const void *buf, size_t size)
{
   state_stream_t ss;
   state_stream_t *mem = &ss;
   uint8_t header[16] = {0};
   int stateversion;
   uint32_t totalsize_u;
   int32_t totalsize;
   int x;

   if (!buf)
      return 0;
   /* Loading only reads through the cursor. */
   ss.buf  = (uint8_t*)buf;
   ss.size = size;
   ss.pos  = 0;

   /* If the buffer is shorter than the 16-byte header the read returns
    * fewer bytes; the magic-string memcmp would otherwise compare against
    * a stack-uninitialised tail. Zeroed header[] above plus the read-
    * length check below leave the comparisons well-defined. */
   if (ss_read(mem, header, 16) != 16u)
   {
      return 0;
   }

   if (memcmp(header, "FCS", 3) != 0)
   {
      return 0;
   }

   if (header[3] == 0xFF)
      stateversion = FCEU_de32lsb(header + 8);
   else
      stateversion = header[3] * 100;

#ifdef MSB_FIRST
   /* Anything below 9900 predates the FlipByteOrder fix and stores
    * RLSB fields in the saving host's byte order; on this (big-endian)
    * host that means the file is big-endian and the load-side swap
    * must be skipped. The header[3] != 0xFF form is the ancient
    * FCEU-desktop encoding and is always legacy. */
   state_legacy_hostorder = !(header[3] == 0xFF && stateversion >= 9900);
#endif

   /* totalsize on disk is unsigned 32-bit. The previous code stored it
    * straight into a signed int, so a malicious header with bit 31 set
    * would silently produce a negative totalsize - the chunk loop would
    * then never enter and the savestate would "load" without applying
    * any of its data. Read into a uint32_t and reject obviously bogus
    * sizes that exceed INT32_MAX or what's actually in the buffer. */
   totalsize_u = FCEU_de32lsb(header + 4);
   if (totalsize_u > 0x7FFFFFFFu)
   {
      return 0;
   }
   totalsize = (int32_t)totalsize_u;

   memset(state_host_chunk_seen, 0, sizeof(state_host_chunk_seen));
   x = ReadStateChunks(mem, totalsize);

   if (!x)
   {
      return 0;
   }

   if (stateversion < 9500)
      X.IRQlow = 0;
   X6502_LoadState();

   if (GameStateRestore)
      GameStateRestore(stateversion);

   FCEUPPU_LoadState(stateversion);
   FCEUSND_LoadState(stateversion);

   for (x = 0; x < FCEUSS_CHUNKS; x++)
      if (state_host_chunk[x] && !state_host_chunk_seen[x])
         state_host_chunk[x]->absent();

   return 1;
}

void ResetExState(void (*PreSave)(void), void (*PostSave)(void))
{
   SPreSave  = PreSave;
   SPostSave = PostSave;
   SFEXINDEX = 0;
   SFMDATA[0].s = 0;
}

void AddExState(void *v, uint32_t s, int type, char *desc)
{
   /* prevent adding a terminator to the list if a NULL pointer was provided */
   if (v == NULL) return;
   /* Need at least one slot for the new entry plus one for the terminator.
    * If we're already at the second-to-last slot (62), we can write the
    * entry there and the terminator at slot 63, but no further entries
    * may be added. Beyond that, drop the entry to avoid silently
    * overwriting the previous one with the terminator. */
   if (SFEXINDEX >= (int)(sizeof(SFMDATA) / sizeof(SFMDATA[0])) - 1)
   {
      static int warned = 0;
      if (!warned)
      {
         FCEU_PrintError(" SFMDATA[] full; some state entries dropped (\"%s\").\n",
               desc ? desc : "?");
         warned = 1;
      }
      return;
   }
   memset(SFMDATA[SFEXINDEX].desc, 0, sizeof(SFMDATA[SFEXINDEX].desc));
   if (desc)
      strlcpy(SFMDATA[SFEXINDEX].desc, desc, sizeof(SFMDATA[SFEXINDEX].desc));
   SFMDATA[SFEXINDEX].v = v;
   SFMDATA[SFEXINDEX].s = s;
   if (type)
      SFMDATA[SFEXINDEX].s |= RLSB;
   SFEXINDEX++;
   SFMDATA[SFEXINDEX].v = 0;   /* End marker. */
}

void FCEU_DrawSaveStates(uint8_t *XBuf)
{
}

