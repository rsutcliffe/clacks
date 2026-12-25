// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FarsideKit",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "RFB", targets: ["RFB"]),
        .library(name: "Tunnel", targets: ["Tunnel"]),
        .library(name: "FastLink", targets: ["FastLink"]),
        .library(name: "FakeMac", targets: ["FakeMac"]),
        .executable(name: "fakemac", targets: ["fakemac-cli"]),
        .executable(name: "rfbprobe", targets: ["rfbprobe-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.28.1"),
    ],
    targets: [
        .target(name: "RFB", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "Tunnel", dependencies: [
            "RFB", "FastLink",
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
        ]),
        .target(name: "FastLink"),
        .target(name: "FakeMac", dependencies: ["RFB", "FastLink"]),
        .executableTarget(name: "fakemac-cli", dependencies: ["FakeMac"]),
        .executableTarget(name: "rfbprobe-cli", dependencies: ["RFB"]),
        .testTarget(name: "RFBTests", dependencies: ["RFB", "FakeMac"]),
        .testTarget(name: "TunnelTests", dependencies: ["Tunnel", "FakeMac"]),
        .testTarget(name: "FastLinkTests", dependencies: ["FastLink", "FakeMac"]),
    ]
)
