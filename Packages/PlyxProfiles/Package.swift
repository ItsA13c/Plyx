// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlyxProfiles",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PlyxProfiles", targets: ["PlyxProfiles"])
    ],
    dependencies: [
        .package(path: "../PlyxInputEngine")
    ],
    targets: [
        .target(
            name: "PlyxProfiles",
            dependencies: ["PlyxInputEngine"]
        ),
        .testTarget(
            name: "PlyxProfilesTests",
            dependencies: ["PlyxProfiles", "PlyxInputEngine"]
        )
    ]
)
