// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "LingxiAIShared",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "LingxiAIShared", targets: ["LingxiAIShared"]),
        .library(name: "LingxiVoiceContracts", targets: ["LingxiVoiceContracts"])
    ],
    targets: [
        .target(name: "LingxiAIShared"),
        .target(name: "LingxiVoiceContracts"),
        .testTarget(name: "LingxiVoiceContractsTests", dependencies: ["LingxiVoiceContracts"]),
        .testTarget(name: "LingxiAISharedTests", dependencies: ["LingxiAIShared"])
    ],
    swiftLanguageModes: [.v6]
)
