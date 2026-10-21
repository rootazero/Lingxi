// swift-tools-version: 6.4.0
// Lingxi macOS Track A 宿主（Swift 6.4.0 严格并发）。
//
// 依赖方向（Rust 侧永远不出现 Apple 类型；本包不依赖 core/）：
//   MacInputMethodApp → InputMethodServer → InputController
//   InputController  → KeyEventNormalizer / ClientSession / RustHostBridge / RustHostBridgeFFI
//                      / CandidatePanelController / HostSupport
//   KeyEventNormalizer → HostSupport（纯值类型）
//   RustHostBridgeFFI → RustHostBridge + CLingxiTrackA（Rust staticlib 的 C ABI）
//
// 「纯」目标（HostSupport / KeyEventNormalizer / ClientSession / RustHostBridge）
// 不引用任何 C 符号；只有 RustHostBridgeFFI 依赖 `lingxi_track_a.h` / `lingxi_track_b_ai.h`
// 并链接 Rust staticlib：默认 `core/target/release/libffi.a`，设置 `LINGXI_FFI_ARCHIVE`
// （非空绝对路径的既存常规文件）时改链该归档（测试用 debug 归档）。
// 因此 BridgeTests 等纯逻辑测试不需要预构建 Rust 静态库。
//
//   AIHostBridge → RustHostBridge + HostSupport（typed ↔ transport codec，不直接调 C）
//   AIProvider   → AIHostBridge（本地 FM slot / dispatcher；无网络 fallback）
//
// 执行上下文决策：见 docs/superpowers/specs 与 Sources/HostSupport/HostExecutionContext.swift。
import Foundation
import PackageDescription

// Rust `ffi` crate 的 staticlib 产物（crate-type = ["lib", "staticlib"]）。
// 直接以 archive 全路径链接，避免 `-lffi` 与系统 libffi 同名冲突。
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
// Track B/C（契约 §11.4）：`LINGXI_FFI_ARCHIVE` 一旦设置就必须是非空绝对路径且为已存在的
// 普通文件，否则拒绝 manifest，绝不回退；只有未设置该变量的旧 Track A 构建沿用 release 默认。
let rustStaticLibrary: String = {
    guard let override = ProcessInfo.processInfo.environment["LINGXI_FFI_ARCHIVE"] else {
        return packageDirectory
            .appendingPathComponent("../../core/target/release/libffi.a")
            .standardizedFileURL.path
    }
    let type = (try? FileManager.default.attributesOfItem(atPath: override))?[.type] as? FileAttributeType
    guard !override.isEmpty, override.hasPrefix("/"), type == .typeRegular else {
        fatalError("LINGXI_FFI_ARCHIVE 必须是已存在普通文件的绝对路径：\(override)")
    }
    return override
}()

let package = Package(
    name: "LingxiHost",
    platforms: [
        // Track A 目标平台为 macOS 26+（spec §2）。
        .macOS("26.0")
    ],
    products: [
        .executable(name: "LingxiHost", targets: ["MacInputMethodApp"]),
        // 合作 AppKit 宿主的进程内 SDK；不导出 InputController / IMK 目标。
        .library(name: "LingxiHostSupport", targets: ["HostSupport"])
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
        .target(name: "CandidatePanelController", dependencies: ["RustHostBridge", "HostSupport", "AIHostBridge"]),

        // 云端 AI 协议、配置与 Keychain 封装；不含 AppKit，不联网测试。
        // Task 7：依赖 AIHostBridge 以复用 AIRequestStamp / L2ModelIdentity / CloudL2WireLimit
        // 等 Track B/C typed 契约值类型。
        .target(name: "CloudAI", dependencies: ["AIHostBridge", "HostSupport"]),

        // Track B/C（契约 §11.2）：typed AI DTO 与 typed↔transport codec；不直接调用 C。
        .target(
            name: "AIHostBridge",
            dependencies: ["RustHostBridge", "RustHostBridgeFFI", "CLingxiTrackA", "HostSupport"]
        ),

        // 本地 Provider（Apple Foundation Models）与 mock 云端 Provider；只收 owned 请求。
        // Task 8：`L2ProviderMode` 由 `HostSupport` 提供，作为字典 key 用的 AIRequestStamp
        // 由 `AIHostBridge` 暴露；故 AIProvider 直接依赖两者。
        .target(name: "AIProvider", dependencies: ["AIHostBridge", "CloudAI", "HostSupport"]),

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
                "CloudAI",
                "AIHostBridge",
                "AIProvider"
            ]
        ),

        // IMKServer 生命周期。
        .target(name: "InputMethodServer", dependencies: ["InputController"]),

        // 输入法可执行文件入口。
        // `Info.plist` 由 Xcode 工程经 `INFOPLIST_FILE` 使用，不是 SwiftPM 资源；
        // `Resources/`（AppIcon.icns / MenuBarIcon.tiff）由 build-input-method.sh 在组装 .app 时
        // 逐字节拷进 Contents/Resources，也不该成为 SwiftPM 资源包。两者都显式排除，
        // 避免「unhandled file」构建警告。
        .executableTarget(
            name: "MacInputMethodApp",
            dependencies: ["InputMethodServer"],
            exclude: ["Info.plist", "Localization", "Resources"]
        ),

        .testTarget(name: "CloudAITests", dependencies: ["CloudAI", "HostSupport"]),

        // Track B/C（Task 5 一次性注册；后四个 target 在 Task 5 只含 bootstrap smoke）。
        .testTarget(
            name: "AIHostBridgeTests",
            dependencies: ["AIHostBridge", "RustHostBridge", "RustHostBridgeFFI", "CLingxiTrackA", "HostSupport"]
        ),
        .testTarget(
            name: "AIProviderTests",
            dependencies: ["AIProvider", "AIHostBridge", "CloudAI", "HostSupport"]
        ),
        .testTarget(
            name: "TrackBTests",
            dependencies: ["InputController", "AIHostBridge", "AIProvider", "RustHostBridge", "RustHostBridgeFFI",
                           "CandidatePanelController", "HostSupport", "CloudAI"]
        ),
        .testTarget(
            name: "FrameGateTests",
            dependencies: ["InputController", "AIHostBridge", "RustHostBridge", "RustHostBridgeFFI",
                           "CandidatePanelController", "HostSupport"]
        ),
        .testTarget(
            name: "TrackCTests",
            dependencies: ["InputController", "AIHostBridge", "AIProvider", "CloudAI", "HostSupport"]
        ),
        .testTarget(
            name: "CloudAISafetyTests",
            dependencies: ["CloudAI", "AIProvider", "AIHostBridge", "InputController", "HostSupport"]
        ),

        // 纯 Swift 测试：归一化全矩阵、生命周期决策、安全输入与执行上下文。
        .testTarget(name: "KeyEventNormalizerTests", dependencies: ["KeyEventNormalizer", "HostSupport"]),
        .testTarget(name: "ClientSessionTests", dependencies: ["ClientSession"]),
        .testTarget(name: "HostSupportTests", dependencies: ["HostSupport"]),

        // Task 4：桥接解码/深拷贝/错误/时序（注入 fake backend，不需要 C 符号）。
        .testTarget(name: "BridgeTests", dependencies: ["RustHostBridge", "HostSupport"]),
        .testTarget(name: "FFIBridgeTests", dependencies: ["RustHostBridgeFFI", "RustHostBridge", "CLingxiTrackA", "HostSupport"]),

        // Task 4：候选面板纯值几何、主题与点击→选择映射（Reduce Motion / 浅深色）。
        .testTarget(name: "PanelGeometryTests", dependencies: ["CandidatePanelController", "AIHostBridge", "HostSupport"]),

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
