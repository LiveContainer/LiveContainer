// swift-tools-version:5.9
// Crow save sync core (docs/SYNC.md): UI-free, used by the Crow app target and tested with `swift test`.
import PackageDescription

let package = Package(
    name: "CrowSyncCore",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "CrowSyncCore", targets: ["CrowSyncCore"]),
    ],
    targets: [
        .target(name: "CrowSyncCore"),
        .testTarget(name: "CrowSyncCoreTests", dependencies: ["CrowSyncCore"]),
    ]
)
