// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveCall",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "LiveCall", targets: ["LiveCall", "LiveControl"])],
    dependencies: [
        .package(path: "../StardiveProtocol"),
        .package(path: "../AgentLoop"),
        // The version Skydive for iOS pins.
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "159.0.0"),
    ],
    targets: [
        // Everything that can be tested without a connection.
        .target(name: "LiveControl", dependencies: ["StardiveProtocol", "AgentLoop"]),
        .target(name: "LiveAudio", dependencies: ["WebRTC"]),
        .target(name: "LiveCall", dependencies: ["LiveControl", "LiveAudio", "WebRTC"]),
        .testTarget(name: "LiveControlTests", dependencies: ["LiveControl", "StardiveProtocol"]),
        .testTarget(name: "LiveCallTests", dependencies: ["LiveCall", "LiveControl", "WebRTC"]),
    ],
    swiftLanguageModes: [.v5]
)
