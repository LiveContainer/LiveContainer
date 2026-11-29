# FCEUmm NES core

- Upstream: https://github.com/libretro/libretro-fceumm
- Commit: `fb919fb6fa881aaa6279b765d480220579e5c606`
- Tarball: https://github.com/libretro/libretro-fceumm/archive/fb919fb6fa881aaa6279b765d480220579e5c606.tar.gz
- Supplied tarball SHA-256: `2e4c1dd61f20d5686d1dc6f7484ff7bad1e8140c5b17254b59c846e908f689a2`
- Version: no release/version string is defined in this source snapshot. The core reports `(SVN)`; `FCEU_VERSION_NUMERIC=9900` is its save-state compatibility number.
- License: GPL-2.0; verbatim upstream `Copying` is at `ios-emu/CrowCoreNES/LICENSE`. GPL-2.0 obligations apply when distributing this core.

## Vendored source

The C source set follows `Makefile.common`: `cart.c`, `cheat.c`, `crc32.c`, `fceu-endian.c`, `fceu-memory.c`, `fceu.c`, `fds.c`, `fds_apu.c`, `file.c`, `filter.c`, `general.c`, `input.c`, `md5.c`, `nsf.c`, `palette.c`, `ppu.c`, `sound.c`, `state.c`, `video.c`, `vsuni.c`, `ines.c`, `unif.c`, and `x6502.c`; every `boards/*.c` and `input/*.c`; `drivers/libretro/libretro.c` and `libretro_dipswitch.c`; and the default NTSC filter (`ntsc/*.c`). Required FCEUmm headers and include fragments are retained in the same directory layout. The 13 portable libretro-common support C units from the non-static build are included: `compat_posix_string.c`, `compat_snprintf.c`, `compat_strcasestr.c`, `compat_strl.c`, `fopen_utf8.c`, `encoding_utf.c`, `file_path.c`, `file_path_io.c`, `file_stream.c`, `file_stream_transforms.c`, `stdstring.c`, `rtime.c`, and `vfs_implementation.c`, with their required headers.

HD pack support and its PNG, DDS, WebP, Vorbis, WAV, and DEFLATE codec sources are excluded because the optional feature is disabled. Zip/unzip and platform-specific frontends/drivers are excluded. `vfs_implementation.c` and the related path/stream units are retained because the core uses libretro VFS for content and save file access; these are the unavoidable filesystem support pieces in the selected libretro build.

## Symbols and build

`crow_prefix.h` renames all 25 libretro API entry points listed in CrowRetroAPI's `libretro.h` to `nes_retro_*`. It also maps every other detected global function/data identifier to `nes_<name>` (the individual mappings are in `Sources/CrowCoreNES/crow_prefix.h`). The two globals that overlap local macro names are renamed in source as `nes_PAL` and `nes_RefreshAddr`. `CrowRetroCore` exposes every field in its ABI; the ABI has no fields for cheat callbacks, `retro_load_game_special`, or `retro_get_region`.

The package uses C11 and the libretro/iOS defines `__LIBRETRO__`, `PATH_MAX=1024`, `FCEU_VERSION_NUMERIC=9900`, `FRONTEND_SUPPORTS_RGB888`, `HAVE_NTSC_FILTER`, `IOS`, and `NDEBUG`. `HAVE_STRDUP` and `_POSIX_C_SOURCE=200809L` expose the POSIX string declarations needed by the selected support units under strict C11. Include paths cover FCEUmm root, boards, input, libretro driver, FIR/NTSC, libretro-common, and CrowRetroAPI. No unsafe Swift compiler flags are used.

## Verification limits

All included C files were compiled and checked with host clang, including the public header and core table. No Swift/Xcode toolchain or iOS SDK was used; this package has not been built for iOS.
