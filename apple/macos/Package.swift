// swift-tools-version: 6.0
// Lingxi macOS Track A 宿主（Swift 6 严格并发）。
//
// 依赖方向（Rust 侧永远不出现 Apple 类型；本包不依赖 core/）：
//   MacInputMethodApp → InputMethodServer → InputController
//   InputController  → KeyEventNormalizer / ClientSession / RustHostBridge / CandidatePanelController / HostSupport
//   KeyEventNormalizer → HostSupport（纯值类型）
//
// 执行上下文决策：见 docs/superpowers/specs 与 Sources/HostSupport/HostExecutionContext.swift。
import PackageDescription

let package = Package(
    name: "LingxiHost",
    platforms: [
        // Track A 目标平台为 macOS 26+（spec §2）。
        .macOS("26.0")
    ],
    products: [
        .executable(name: "LingxiHost", targets: ["MacInputMethodApp"])
    ],
    targets: [
        // 平台无关的宿主基础设施：专用串行执行上下文、语义事件值类型、安全输入策略。
        .target(name: "HostSupport"),

        // 键盘事件归一化：纯值决策核心 + AppKit 适配（§6.1/§6.2）。
        .target(name: "KeyEventNormalizer", dependencies: ["HostSupport"]),

        // client/session 生命周期状态机（§5）。
        .target(name: "ClientSession"),

        // Rust 引擎门面存根与帧值类型（Task 3 只建立契约，Task 4 接入 FFI，§14）。
        .target(name: "RustHostBridge", dependencies: ["HostSupport"]),

        // 候选面板控制器存根（Task 4 完成定位与渲染，§7.4/§8）。
        .target(name: "CandidatePanelController", dependencies: ["RustHostBridge"]),

        // IMK 输入控制器：归一化 → 消费判定 → 状态机（§5/§6.3）。
        .target(
            name: "InputController",
            dependencies: [
                "HostSupport",
                "KeyEventNormalizer",
                "ClientSession",
                "RustHostBridge",
                "CandidatePanelController"
            ]
        ),

        // IMKServer 生命周期。
        .target(name: "InputMethodServer", dependencies: ["InputController"]),

        // 输入法可执行文件入口。
        // `Info.plist` 由 Xcode 工程经 `INFOPLIST_FILE` 使用，不是 SwiftPM 资源，
        // 显式排除以避免「unhandled file」构建警告。
        .executableTarget(
            name: "MacInputMethodApp",
            dependencies: ["InputMethodServer"],
            exclude: ["Info.plist"]
        ),

        // 纯 Swift 测试：归一化全矩阵、生命周期决策、安全输入与执行上下文。
        .testTarget(name: "KeyEventNormalizerTests", dependencies: ["KeyEventNormalizer", "HostSupport"]),
        .testTarget(name: "ClientSessionTests", dependencies: ["ClientSession"]),
        .testTarget(name: "HostSupportTests", dependencies: ["HostSupport"])
    ],
    swiftLanguageModes: [.v6]
)
