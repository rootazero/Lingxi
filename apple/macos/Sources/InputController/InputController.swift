import AppKit
import CandidatePanelController
import ClientSession
import Dispatch
import HostSupport
import InputMethodKit
import KeyEventNormalizer
import RustHostBridge

/// Track A 输入控制器：把 IMK 回调接到「归一化 → 消费判定 → 会话状态机」。
///
/// ## 执行上下文（决策 D1）
/// - 宿主状态（``ClientSession``、``RustHostBridge``）只在
///   ``HostSupport/HostExecutionContext`` 的专用串行队列上访问；
/// - AppKit 面板操作在主线程（IMK 回调本身就在主线程）完成；
/// - 本类型非 `Sendable`，所有对宿主状态的跨界访问都经 `hostContext.sync`
///   的同步闭包，因此无需 `@unchecked Sendable`。
///
/// ## Task 3 范围
/// 归一化、消费判定（仅 status OK 且帧有效才消费，§6.3）、
/// client/session 生命周期与固定顺序的 deactivate（§5）已实现；
/// 帧的文档写入（commit / marked text）与候选渲染属于 Task 4。
public final class InputController: IMKInputController {
    private let hostContext = HostExecutionContext.shared
    private let panel: CandidatePanelController
    private let bridge: RustHostBridge?
    private var session: ClientSession?
    /// 单调递增的会话序号（只在本控制器生命周期内有效）。
    private var sessionCounter: UInt64 = 0

    public override init!(server: IMKServer!, delegate: Any!, client: Any!) {
        // IMK 在主线程构造控制器；面板因此可以在主线程创建。
        self.panel = MainActor.assumeIsolated { CandidatePanelController() }
        self.bridge = try? RustHostBridge(config: HostConfig.applicationSupport())
        super.init(server: server, delegate: delegate, client: client)
    }

    public override func activateServer(_ sender: Any!) {
        let nowMs = Self.monotonicMilliseconds()
        guard let client = sender as? any IMKTextInput else { return }
        hostContext.sync {
            // 新会话开始前复位 Rust 侧状态。
            _ = bridge?.process(.reset(nowMs: nowMs))
            if let session {
                session.activate(client: client)
            } else {
                sessionCounter &+= 1
                let created = ClientSession(client: client, sessionId: sessionCounter)
                created.activate(client: client)
                session = created
            }
        }
    }

    /// 固定顺序（§5）：发 Reset → 忽略返回帧 → 清 marked text → 隐藏面板 → 持久化。
    /// 全程**不做隐式提交**。
    public override func deactivateServer(_ sender: Any!) {
        let nowMs = Self.monotonicMilliseconds()

        let client = hostContext.sync { () -> (any IMKTextInput)? in
            // 1) 发 Reset，忽略返回帧；2) 失效宿主侧状态镜像。
            _ = bridge?.process(.reset(nowMs: nowMs))
            session?.deactivate()
            return session?.client
        }

        // 3) 清 marked text（不 substitute 为提交）。
        if let client {
            client.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }

        // 4) 隐藏候选面板。
        //    先把 @MainActor 的 panel 取出为局部量，避免闭包捕获非 Sendable 的 self
        //    （全局 actor 隔离类型隐式 Sendable，提取后闭包不再引用 self）。
        let panel = self.panel
        MainActor.assumeIsolated { panel.hide() }

        // 5) 持久化学习状态。
        hostContext.sync { try? bridge?.persist() }
    }

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }

        let nowMs = Self.monotonicMilliseconds()
        let hasComposition = hostContext.sync { session?.hasComposition ?? false }
        let semantic = KeyEventNormalizer.normalize(
            event,
            hasComposition: hasComposition,
            nowMs: nowMs
        )

        // 交还应用：不发 Rust、不消费。
        guard semantic != .passthrough else { return false }

        // 只有 status OK 且帧有效才消费（§6.3）。可恢复错误先复位，
        // 然后按「未消费」处理，把按键交还应用。
        let frame = hostContext.sync { () -> FrameSnapshot? in
            guard let bridge, let frame = bridge.process(semantic) else { return nil }
            if let error = frame.error {
                if error.recoverable {
                    _ = bridge.process(.reset(nowMs: nowMs))
                }
                return nil
            }
            return frame
        }
        guard let frame else { return false }

        apply(frame: frame, client: sender as? any IMKTextInput)
        return true
    }

    /// 应用一个有效帧。
    ///
    /// Task 3 骨架只更新候选面板占位；文档写入（先 commit、再把 Pending/Raw
    /// 写为 marked text，§7.1）在 Task 4 补齐。安全输入下抑制候选文本（§7.3）。
    private func apply(frame: FrameSnapshot, client: (any IMKTextInput)?) {
        _ = client
        let policy = SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure())
        // 同上：提取 panel 局部量，闭包不捕获 self。
        let panel = self.panel
        MainActor.assumeIsolated {
            if policy.panelShowsCompositionText {
                panel.update(frame: frame)
            } else {
                panel.hide()
            }
        }
    }

    /// 单调时钟毫秒（Rust 层不取时钟，时间由宿主注入）。
    private static func monotonicMilliseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}
