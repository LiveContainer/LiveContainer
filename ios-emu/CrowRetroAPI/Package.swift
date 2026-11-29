// swift-tools-version:5.9
// The shared libretro ABI (libretro.h, MIT) plus the function-table struct every Crow core exposes.
import PackageDescription

let package = Package(
    name: "CrowRetroAPI",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "CrowRetroAPI", targets: ["CrowRetroAPI"])],
    targets: [.target(name: "CrowRetroAPI")]
)
