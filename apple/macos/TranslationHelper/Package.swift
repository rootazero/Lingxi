// swift-tools-version: 6.4
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let source = ProcessInfo.processInfo.environment["HYMT_LLAMA_SOURCE"] ?? root.appendingPathComponent(".build/llama-source").path
let build = ProcessInfo.processInfo.environment["HYMT_LLAMA_BUILD"] ?? root.appendingPathComponent(".build/llama-build").path
let archives = (FileManager.default.enumerator(atPath: build)?.allObjects as? [String] ?? [])
    .filter { $0.hasSuffix(".a") }.sorted().map { build + "/" + $0 }

let package = Package(name: "LingxiTranslationHelper", platforms: [.macOS(.v26)],
    products: [.executable(name: "LingxiTranslationHelper", targets: ["LingxiTranslationHelper"])],
    targets: [
        .target(name: "HYMTBridge", publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I" + source + "/include", "-I" + source + "/ggml/include"])],
            linkerSettings: [.unsafeFlags(archives), .linkedFramework("Accelerate"), .linkedLibrary("c++")]),
        .executableTarget(name: "LingxiTranslationHelper", dependencies: ["HYMTBridge"])
    ], cxxLanguageStandard: .cxx17)
