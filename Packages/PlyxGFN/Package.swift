// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlyxGFN",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PlyxGFN", targets: ["PlyxGFN"])
    ],
    dependencies: [
        .package(path: "../PlyxInputEngine")
    ],
    targets: [
        .target(
            name: "PlyxGFN",
            dependencies: ["PlyxInputEngine"]
        ),
        .testTarget(
            name: "PlyxGFNTests",
            dependencies: ["PlyxGFN", "PlyxInputEngine"]
        )
    ]
)
