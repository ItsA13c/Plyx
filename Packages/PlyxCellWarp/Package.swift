// swift-tools-version: 5.10
import PackageDescription

// CellWarp backend: Rust core (QUIC transport, pairing, FEC, congestion
// control) shipped as CellWarpFFI.xcframework, wrapped in Swift with
// VideoToolbox decode + AVAudioEngine Opus playback.
// Rebuild the framework with ./update-ffi.sh (needs ~/Documents/CellWarp).
let package = Package(
    name: "PlyxCellWarp",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(name: "PlyxCellWarp", targets: ["PlyxCellWarp"])
    ],
    dependencies: [
        .package(path: "../PlyxInputEngine")
    ],
    targets: [
        .binaryTarget(
            name: "CellWarpFFI",
            path: "Frameworks/CellWarpFFI.xcframework"
        ),
        .target(
            name: "PlyxCellWarp",
            dependencies: ["PlyxInputEngine", "CellWarpFFI"],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Security"),
                .linkedFramework("Network")
            ]
        ),
        .testTarget(
            name: "PlyxCellWarpTests",
            dependencies: ["PlyxCellWarp", "PlyxInputEngine"]
        )
    ]
)
