// swift-tools-version:5.9
// mGBA 0.10.5 (MPL-2.0, vendored subset in Sources/CrowMGBA/mgba) behind a small C API, for Crow's built-in emulator.
// The define list is what mGBA's own CMake picks for Apple platforms with LIBMGBA_ONLY and no optional dependencies.
import PackageDescription

let package = Package(
    name: "CrowMGBA",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "CrowMGBA", targets: ["CrowMGBA"]),
    ],
    targets: [
        .target(
            name: "CrowMGBA",
            exclude: [
                "mgba/LICENSE",
                "mgba/src/third-party/blip_buf/license.txt",
                "mgba/src/third-party/inih/LICENSE.txt",
            ],
            cSettings: [
                .headerSearchPath("mgba/include"),
                .headerSearchPath("mgba/src"),
                .define("M_CORE_GBA"),
                .define("M_CORE_GB"),
                .define("BUILD_STATIC"),
                .define("USE_PTHREADS"),
                .define("_DARWIN_C_SOURCE"),
                .define("HAVE_STRDUP"),
                .define("HAVE_STRLCPY"),
                .define("HAVE_STRNDUP"),
                .define("HAVE_VASPRINTF"),
                .define("HAVE_FREELOCALE"),
                .define("HAVE_NEWLOCALE"),
                .define("HAVE_SETLOCALE"),
                .define("HAVE_SNPRINTF_L"),
                .define("HAVE_USELOCALE"),
                .define("HAVE_STRTOF_L"),
                .define("HAVE_LOCALE"),
                .define("HAVE_XLOCALE"),
                .define("HAVE_FUTIMENS"),
                .define("HAVE_FUTIMES"),
                .define("HAVE_LOCALTIME_R"),
                .define("HAVE_PTHREAD_CREATE"),
                .define("HAVE_PTHREAD_SETNAME_NP"),
                .define("NDEBUG"),
            ]
        ),
    ],
    cLanguageStandard: .c11
)
