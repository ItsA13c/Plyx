// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PlyxMoonlight",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "PlyxMoonlight", targets: ["PlyxMoonlight"])
    ],
    dependencies: [
        .package(path: "../PlyxInputEngine")
    ],
    targets: [
        .target(
            name: "CENet",
            path: "Vendor/moonlight-common-c/enet",
            sources: [
                "callbacks.c",
                "compress.c",
                "host.c",
                "list.c",
                "packet.c",
                "peer.c",
                "protocol.c",
                "unix.c"
            ],
            publicHeadersPath: "m4",
            cSettings: [
                .headerSearchPath("include"),
                .define("HAS_SOCKLEN_T", to: "1"),
                .define("HAS_FCNTL", to: "1"),
                .define("HAS_POLL", to: "1"),
                .define("HAS_GETADDRINFO", to: "1"),
                .define("HAS_GETNAMEINFO", to: "1"),
                .define("HAS_INET_PTON", to: "1"),
                .define("HAS_INET_NTOP", to: "1"),
                .define("HAS_MSGHDR_FLAGS", to: "1")
            ]
        ),
        .target(
            name: "CNanoRS",
            path: "Vendor/moonlight-common-c/nanors",
            sources: [
                "rs.c",
                "rs16.c",
                "rs16_afft.c",
                "deps/obl/oblas_common.c",
                "deps/obl/oblas_lite.c",
                "deps/obl/oblas16.c",
                "deps/obl/oblas16_afft.c"
            ],
            publicHeadersPath: ".github/workflows",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("deps/obl")
            ]
        ),
        .target(
            name: "CMoonlightCryptoApple",
            path: "Sources/CMoonlightCryptoApple",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "CMoonlightCommon",
            dependencies: ["CENet", "CNanoRS", "CMoonlightCryptoApple"],
            path: "Vendor/moonlight-common-c/src",
            exclude: ["PlatformCrypto.c"],
            publicHeadersPath: "public",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("../enet/include"),
                .headerSearchPath("../nanors"),
                .headerSearchPath("../nanors/deps/obl"),
                .define("NDEBUG")
            ]
        ),
        .target(
            name: "PlyxMoonlight",
            dependencies: ["PlyxInputEngine", "CMoonlightCommon"],
            cSettings: [
                .headerSearchPath("../../Vendor/moonlight-common-c/enet/include")
            ],
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Security"),
                .linkedFramework("Network"),
                .linkedFramework("CryptoKit")
            ]
        ),
        .testTarget(
            name: "PlyxMoonlightTests",
            dependencies: ["PlyxMoonlight", "PlyxInputEngine"],
            cSettings: [
                .headerSearchPath("../../Vendor/moonlight-common-c/enet/include")
            ]
        )
    ]
)
