// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlyxInputEngine",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PlyxInputEngine", targets: ["PlyxInputEngine"])
    ],
    targets: [
        .target(name: "PlyxInputEngine"),
        .testTarget(
            name: "PlyxInputEngineTests",
            dependencies: ["PlyxInputEngine"]
        )
    ]
)
