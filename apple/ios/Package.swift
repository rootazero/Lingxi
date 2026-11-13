// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "LingxiIOS",
    platforms: [
        .iOS("26.0"),
        .macOS("26.0")
    ],
    products: [
        .library(name: "LingxiIOSShared", targets: ["LingxiIOSShared"]),
        .library(name: "LingxiIOSRustBridge", type: .static, targets: ["LingxiIOSRustBridge"]),
        .library(name: "LingxiIOSLayout", targets: ["LingxiIOSLayout"]),
        .library(name: "LingxiIOSAI", type: .static, targets: ["LingxiIOSAI"]),
        .library(name: "LingxiIOSVoice", type: .static, targets: ["LingxiIOSVoice"])
    ],
    dependencies: [
        .package(path: "../shared")
    ],
    targets: [
        .target(name: "LingxiIOSShared", dependencies: [.product(name: "LingxiAIShared", package: "shared"), .product(name: "LingxiDictionaryDistribution", package: "shared")]),
        .target(
            name: "CLingxiTrackA",
            path: "Sources/CLingxiTrackA",
            publicHeadersPath: "include"
        ),
        .target(name: "CLingxiVoice", publicHeadersPath: "include"),
        .target(
            name: "LingxiIOSRustBridge",
            dependencies: ["LingxiIOSShared", "CLingxiTrackA", "CLingxiVoice",
                           .product(name: "LingxiAIShared", package: "shared"),
                           .product(name: "LingxiVoiceContracts", package: "shared"),
                            .product(name: "LingxiDictionaryDistribution", package: "shared")]
        ),
        .target(
            name: "LingxiIOSLayout",
            dependencies: ["LingxiIOSShared"]
        ),
        .target(
            name: "LingxiIOSAI",
            dependencies: ["LingxiIOSShared", "LingxiIOSRustBridge", .product(name: "LingxiAIShared", package: "shared")]
        ),
        .target(
            name: "LingxiIOSVoice",
            dependencies: ["LingxiIOSShared", "LingxiIOSRustBridge", "LingxiIOSAI",
                           .product(name: "LingxiVoiceContracts", package: "shared")]
        ),
        .testTarget(name: "LingxiIOSVoiceTests", dependencies: ["LingxiIOSVoice", "LingxiIOSAI"]),
        .testTarget(
            name: "LingxiIOSAITests",
            dependencies: ["LingxiIOSAI", "LingxiIOSShared", "LingxiIOSRustBridge", "LingxiIOSLayout", .product(name: "LingxiAIShared", package: "shared")]
        ),
        .testTarget(
            name: "LingxiIOSSharedTests",
            dependencies: ["LingxiIOSShared", .product(name: "LingxiDictionaryDistribution", package: "shared")]
        ),
        .testTarget(
            name: "LingxiIOSRustBridgeTests",
            dependencies: [
                "LingxiIOSRustBridge", "LingxiIOSShared", "CLingxiTrackA", "CLingxiVoice",
                .product(name: "LingxiAIShared", package: "shared"),
                .product(name: "LingxiVoiceContracts", package: "shared")
            ]
        ),
        .testTarget(
            name: "LingxiIOSLayoutTests",
            dependencies: ["LingxiIOSLayout"]
        )
    ],
    swiftLanguageModes: [.v6]
)
