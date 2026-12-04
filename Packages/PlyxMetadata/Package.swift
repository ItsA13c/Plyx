// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlyxMetadata",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PlyxMetadata", targets: ["PlyxMetadata"])
    ],
    targets: [
        .target(name: "PlyxMetadata"),
        .testTarget(
            name: "PlyxMetadataTests",
            dependencies: ["PlyxMetadata"]
        )
    ]
)
