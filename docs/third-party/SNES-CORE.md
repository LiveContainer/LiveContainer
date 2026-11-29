# Snes9x core

## Upstream and pin

- Repository: `https://github.com/libretro/snes9x`
- Commit: `204ea1c0b851f960cbf223075eb1c25641cb483c`
- Tarball SHA256: `506b07a775401f9357258fdae0fb0638a6e0f82093657d294aa51c046dcee67c`
- Upstream `snes9x.h` defines `VERSION` as `"1.63"`. The upstream README identifies the Snes9x project but gives no separate release version.
- Retrieval: `curl -fL -o snes9x-204ea1c0b851f960cbf223075eb1c25641cb483c.tar.gz https://github.com/libretro/snes9x/archive/204ea1c0b851f960cbf223075eb1c25641cb483c.tar.gz`

Verify and extract with:

```sh
echo '506b07a775401f9357258fdae0fb0638a6e0f82093657d294aa51c046dcee67c  snes9x-204ea1c0b851f960cbf223075eb1c25641cb483c.tar.gz' | sha256sum -c
mkdir src
tar -xzf snes9x-204ea1c0b851f960cbf223075eb1c25641cb483c.tar.gz -C src
```

To refresh the vendor, repeat that retrieval and verification, rebuild the source set from `libretro/Makefile.common`, preserve its relative paths and included `.cpp` fragments, and reapply the private prefix macros in `Sources/CrowCoreSNES/snes_prefix.h`. The package keeps only the listed libretro source set and its transitive headers/data.

## Licences

Snes9x is under its **NON-COMMERCIAL licence**. It grants use, copying, modification, and distribution only for non-commercial purposes; it identifies Snes9x as freeware for personal use and says commercial users must seek permission. This is not an MIT or otherwise permissive licence. The verbatim upstream text is `ios-emu/CrowCoreSNES/Sources/CrowCoreSNES/LICENSE-snes9x.txt`, excluded from compilation. The user accepts this for a personal sideloaded app.

Other kept-file licences:

- `filter/snes_ntsc.c`, `filter/snes_ntsc.h`, and `filter/snes_ntsc_impl.h` are LGPL 2.1 or later per `filter/snes_ntsc-license.txt`; that upstream licence file is preserved and excluded from compilation.
- `apu/bapu/dsp/SPC_DSP.cpp` (included by `apu/bapu/dsp/sdsp.cpp`) is LGPL 2.1 or later; its notice is in the source. `LICENSE-LGPL-2.1.txt` is included and excluded from compilation. Static linking requires the distributor to meet LGPL 2.1 obligations, including providing the corresponding source and a way for recipients to relink the application with a modified LGPL library.
- The selected `libretro-common` files are MIT-licensed. Their per-file notices name the RetroArch team (mostly 2010–2020; `string/rstrtod.c` says 2010–2026). `LICENSE-libretro-common.txt` contains the MIT text and is excluded from compilation. No upstream aggregate `libretro-common/LICENSE` exists in this source archive.

## Vendored subset

Kept 167 package files: the 39 Snes9x/libretro translation units from `Makefile.common`, 19 libretro-common C translation units for stream/VFS and their support, 12 included C++ implementation fragments (excluded as standalone SwiftPM sources), their transitive headers/data, the public C header, prefix/glue, and licence files. The build needs no external zlib or unzip library: Snes9x's `zipfile.c` uses its internal inflater.

Removed upstream GUI and standalone platform frontends, OpenGL/GL, Mac/Windows/GTK/SDL port code, netplay, cheat UI, GUI screenshot/PNG code, unrelated libretro-common modules, and unused filters such as xBRZ. The libretro core's own cheat API remains.

## Symbol isolation

`Sources/CrowCoreSNES/snes_prefix.h` is private and included before the ABI header in the libretro glue and every kept translation unit/header that directly includes `libretro.h`. It renames all 25 libretro API functions defined by this core from `retro_*` to `snes_retro_*`, including cheat, special-load, and region functions not present in `CrowRetroCore`. It does not rename libretro typedefs or `struct retro_*` names.

The same prefix maps all 270 exported symbols from the selected libretro-common C sources to `snes_common_*` (their `retro_*` symbols use the `snes_retro_*` namespace). Generic Snes9x state globals are prefixed, including `CPU`, `DMA`, `IPPU`, `Memory`, `PPU`, `Settings`, `Timings`, `screen_buffer`, `log_cb`, `g_rom_dir`, and `g_basename`. Other chip-specific Snes9x identifiers keep their existing names.

`CrowCoreSNES.h` declares only `crow_retro_core_snes()`. The glue returns a static `CrowRetroCore` table with id `"snes"` and pointers to the renamed ABI functions.

## Build checks

All 59 SwiftPM translation units (35 C including the glue, and 24 C++) compiled with Linux-host `clang`/`clang++`, C11/C++17, and the iOS/generic Makefile defines. Three upstream-benign `-Wunary-minus-idiom` warnings remain in `dsp.c` lines 915–917. The Linux check used `_POSIX_C_SOURCE=200809L` for strict C11 timer declarations. The 12 included `.cpp` fragments are excluded from standalone compilation.

The CrowMGBA comparison compiled 115 of 116 `.c` files with its package defines. `mgba/src/util/formatting.c` did not compile on Linux because this host lacks Apple `snprintf_l`; the other files compiled. Apple SDK headers, `arm64-apple-ios`, Swift compilation, Xcode, and app linking were unavailable and were not checked.

The exact collision check was `nm -g --defined-only <objects> | grep -E ' [TDBRVS] _?retro_'`; it produced no output. The proof symbols include `T crow_retro_core_snes` and the exported `T snes_retro_*` functions. The unmangled SNES/CrowMGBA symbol intersection was empty (639 SNES names and 1,125 CrowMGBA names after the one Linux failure).
