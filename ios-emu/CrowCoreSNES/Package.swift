// swift-tools-version:5.9
// Snes9x 1.63 (non-commercial license, vendored libretro subset) behind CrowRetroAPI.
import PackageDescription

let package = Package(
    name: "CrowCoreSNES",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "CrowCoreSNES", targets: ["CrowCoreSNES"]),
    ],
    dependencies: [
        .package(path: "../CrowRetroAPI"),
    ],
    targets: [
        .target(
            name: "CrowCoreSNES",
            dependencies: [.product(name: "CrowRetroAPI", package: "CrowRetroAPI")],
            exclude: [
                "LICENSE-snes9x.txt",
                "LICENSE-libretro-common.txt",
                "LICENSE-LGPL-2.1.txt",
                "filter/snes_ntsc-license.txt",
                "apu/bapu/dsp/SPC_DSP.cpp",
                "apu/bapu/smp/algorithms.cpp",
                "apu/bapu/smp/core.cpp",
                "apu/bapu/smp/debugger/disassembler.cpp",
                "apu/bapu/smp/iplrom.cpp",
                "apu/bapu/smp/memory.cpp",
                "apu/bapu/smp/timing.cpp",
                "apu/bapu/smp/core/oppseudo_misc.cpp",
                "apu/bapu/smp/core/oppseudo_mov.cpp",
                "apu/bapu/smp/core/oppseudo_pc.cpp",
                "apu/bapu/smp/core/oppseudo_read.cpp",
                "apu/bapu/smp/core/oppseudo_rmw.cpp",
            ],
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("libretro"),
                .headerSearchPath("apu"),
                .headerSearchPath("apu/bapu"),
                .headerSearchPath("libretro-common/include"),
                .define("__LIBRETRO__"),
                .define("ALLOW_CPU_OVERCLOCK"),
                .define("SKIP_STDIO_REDEFINES"),
                .define("HAVE_STRINGS_H"),
                .define("IOS"),
                .define("ARM"),
                .define("NDEBUG"),
                .define("_POSIX_C_SOURCE", to: "200809L"),
            ],
            cxxSettings: [
                .headerSearchPath("."),
                .headerSearchPath("libretro"),
                .headerSearchPath("apu"),
                .headerSearchPath("apu/bapu"),
                .headerSearchPath("libretro-common/include"),
                .define("__LIBRETRO__"),
                .define("ALLOW_CPU_OVERCLOCK"),
                .define("SKIP_STDIO_REDEFINES"),
                .define("HAVE_STRINGS_H"),
                .define("IOS"),
                .define("ARM"),
                .define("NDEBUG"),
                .define("_POSIX_C_SOURCE", to: "200809L"),
            ]
        ),
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx17
)
