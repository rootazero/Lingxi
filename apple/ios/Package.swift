// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "LingxiIOS",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .library(name: "LingxiIOSShared", targets: ["LingxiIOSShared"]),
        .library(name: "LingxiIOSRustBridge", targets: ["LingxiIOSRustBridge"]),
        .library(name: "LingxiIOSLayout", targets: ["LingxiIOSLayout"])
    ],
    targets: [
        .target(name: "LingxiIOSShared"),
        .target(
            name: "CLingxiTrackA",
            path: "Sources/CLingxiTrackA",
            publicHeadersPath: "include"
        ),
        .target(
            name: "LingxiIOSRustBridge",
            dependencies: ["LingxiIOSShared", "CLingxiTrackA"]
        ),
        .target(
            name: "LingxiIOSLayout",
            dependencies: ["LingxiIOSShared"]
        ),
        .testTarget(
            name: "LingxiIOSSharedTests",
            dependencies: ["LingxiIOSShared"]
        ),
        .testTarget(
            name: "LingxiIOSRustBridgeTests",
            dependencies: ["LingxiIOSRustBridge", "LingxiIOSShared", "CLingxiTrackA"]
        ),
        .testTarget(
            name: "LingxiIOSLayoutTests",
            dependencies: ["LingxiIOSLayout"]
        )
    ],
    swiftLanguageModes: [.v6]
)
