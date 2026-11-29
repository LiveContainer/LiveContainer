// swift-tools-version:5.9
// libretro-fceumm fb919fb6fa881aaa6279b765d480220579e5c606 (GPL-2.0), vendored subset.
import PackageDescription

let package = Package(
    name: "CrowCoreNES",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "CrowCoreNES", targets: ["CrowCoreNES"])],
    dependencies: [.package(path: "../CrowRetroAPI")],
    targets: [
        .target(
            name: "CrowCoreNES",
            dependencies: [.product(name: "CrowRetroAPI", package: "CrowRetroAPI")],
            exclude: ["LICENSE"],
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("include"),
                .headerSearchPath("fceumm"),
                .headerSearchPath("fceumm/ntsc"),
                .headerSearchPath("fceumm/boards"),
                .headerSearchPath("fceumm/input"),
                .headerSearchPath("fceumm/drivers/libretro"),
                .headerSearchPath("libretro-common/include"),
                .headerSearchPath("libretro-common"),
                .define("__LIBRETRO__"), .define("PATH_MAX", to: "1024"),
                .define("FCEU_VERSION_NUMERIC", to: "9900"),
                .define("FRONTEND_SUPPORTS_RGB888"), .define("HAVE_NTSC_FILTER"),
                .define("HAVE_STRDUP"),
                .define("_POSIX_C_SOURCE", to: "200809L"),
                .define("IOS"), .define("NDEBUG"),
            ]
        ),
    ],
    cLanguageStandard: .c11
)
