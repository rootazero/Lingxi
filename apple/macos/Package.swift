// swift-tools-version: 6.0
// Lingxi macOS Track A 宿主（Swift 6 严格并发）。
//
// 依赖方向（Rust 侧永远不出现 Apple 类型；本包不依赖 core/）：
//   MacInputMethodApp → InputMethodServer → InputController
//   InputController  → KeyEventNormalizer / ClientSession / RustHostBridge / RustHostBridgeFFI
//                      / CandidatePanelController / HostSupport
//   KeyEventNormalizer → HostSupport（纯值类型）
//   RustHostBridgeFFI → RustHostBridge + CLingxiTrackA（Rust staticlib 的 C ABI）
//
// 「纯」目标（HostSupport / KeyEventNormalizer / ClientSession / RustHostBridge）
// 不引用任何 C 符号；只有 RustHostBridgeFFI 依赖 `lingxi_track_a.h` 并链接
// `core/target/release/libffi.a`。因此 BridgeTests 等纯逻辑测试不需要预构建 Rust 静态库。
//
// 执行上下文决策：见 docs/superpowers/specs 与 Sources/HostSupport/HostExecutionContext.swift。
import Foundation
import PackageDescription

// Rust `ffi` crate 的 staticlib 产物（crate-type = ["lib", "staticlib"]）。
// 直接以 archive 全路径链接，避免 `-lffi` 与系统 libffi 同名冲突。
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rustStaticLibrary = packageDirectory
    .appendingPathComponent("../../core/target/release/libffi.a")
    .standardizedFileURL.path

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

        // Rust 引擎门面与帧值类型（纯 Swift：协议 + 值解码契约，不含 C 符号）。
        .target(name: "RustHostBridge", dependencies: ["HostSupport"]),

        // Rust staticlib 的 C ABI 模块（`core/crates/ffi/include/lingxi_track_a.h`，只读公开头）。
        // 该目标仅提供 module map，不编译任何实现（头文件即 ABI 契约）。
        .target(
            name: "CLingxiTrackA",
            path: "Sources/CLingxiTrackA",
            publicHeadersPath: "include"
        ),

        // 真实 FFI 后端：编码事件、深拷贝帧、管理句柄生命周期。链接 Rust staticlib。
        .target(
            name: "RustHostBridgeFFI",
            dependencies: ["RustHostBridge", "CLingxiTrackA", "HostSupport"],
            linkerSettings: [.unsafeFlags([rustStaticLibrary])]
        ),

        // 候选主题与纯值几何/选择映射（不依赖 AppKit 的部分可纯测试）。
        .target(name: "CandidatePanelController", dependencies: ["RustHostBridge", "HostSupport"]),

        // 云端 AI 协议、配置与 Keychain 封装；不含 AppKit，不联网测试。
        .target(name: "CloudAI"),

        // IMK 输入控制器：归一化 → 消费判定 → 状态机（§5/§6.3）。
        .target(
            name: "InputController",
            dependencies: [
                "HostSupport",
                "KeyEventNormalizer",
                "ClientSession",
                "RustHostBridge",
                "RustHostBridgeFFI",
                "CandidatePanelController",
                "CloudAI"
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
            exclude: ["Info.plist", "Localization"]
        ),

        .testTarget(name: "CloudAITests", dependencies: ["CloudAI"]),

        // 纯 Swift 测试：归一化全矩阵、生命周期决策、安全输入与执行上下文。
        .testTarget(name: "KeyEventNormalizerTests", dependencies: ["KeyEventNormalizer", "HostSupport"]),
        .testTarget(name: "ClientSessionTests", dependencies: ["ClientSession"]),
        .testTarget(name: "HostSupportTests", dependencies: ["HostSupport"]),

        // Task 4：桥接解码/深拷贝/错误/时序（注入 fake backend，不需要 C 符号）。
        .testTarget(name: "BridgeTests", dependencies: ["RustHostBridge", "HostSupport"]),
        .testTarget(name: "FFIBridgeTests", dependencies: ["RustHostBridgeFFI", "RustHostBridge", "CLingxiTrackA", "HostSupport"]),

        // Task 4：候选面板纯值几何、主题与点击→选择映射（Reduce Motion / 浅深色）。
        .testTarget(name: "PanelGeometryTests", dependencies: ["CandidatePanelController", "HostSupport"]),

        // Task 8：候选导航协调器纯值测试（payload 身份、可见过滤、revision 递增、
        // 横排不做 45 对齐、stale 抛错等）；真实 IMK 客户端注入由 T9 补齐。
        .testTarget(
            name: "NavigationTests",
            dependencies: [
                "HostSupport",
                "RustHostBridge",
                "CandidatePanelController",
                "InputController",
                "ClientSession",
                "KeyEventNormalizer"
            ]
        ),

        // Task 1：候选导航性能 baseline 探针（真实 FFI 帧 + 纯 Swift 布局压力）。
        // 测量测试默认跳过（`LINGXI_NAV_PERF_MEASURE=1` 才执行，等价 Rust 侧 `--ignored` 门）；
        // `baseline.json` 是测量记录而非资源，生成后在 exclude 中显式排除。
        .testTarget(
            name: "NavigationPerformanceTests",
            dependencies: ["CandidatePanelController", "RustHostBridge", "RustHostBridgeFFI", "HostSupport"],
            exclude: ["baseline.json"]
        )
    ],
    swiftLanguageModes: [.v6]
)
