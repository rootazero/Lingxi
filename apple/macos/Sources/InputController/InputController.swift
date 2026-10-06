import AppKit
import CandidatePanelController
import ClientSession
import Dispatch
import HostSupport
import InputMethodKit
import KeyEventNormalizer
import RustHostBridge
import RustHostBridgeFFI

/// Track A 输入控制器：把 IMK 回调接到「归一化 → 消费判定 → 会话状态机 → 文档写入 / 面板」。
///
/// ## 执行上下文（决策 D1）
/// - 宿主状态（``ClientSession``、``RustHostBridge``）只在
///   ``HostSupport/HostExecutionContext`` 的专用串行队列上访问；
/// - AppKit 面板操作在主线程（IMK 回调本身就在主线程）完成；
/// - 本类型非 `Sendable`，所有对宿主状态的跨界访问都经 `hostContext.sync`
///   的同步闭包，因此无需 `@unchecked Sendable`。
///
/// ## 消费判定（§6.3）
/// 只有以下条件同时成立才消费按键：
/// 1. `bridge.process` 返回了有效帧（入口 status OK）；
/// 2. 帧内无错误（`frame.error == nil`）；
/// 3. 帧**实际改变了引擎状态**（`generation` 相对上一已处理帧发生变化）。
///
/// 边界 no-op（Select 越界、MoveSelection/MovePage 到头、无组合的数字）不会推进
/// `generation`，因此按键被交还应用。
public final class InputController: IMKInputController {
    /// 词库不可用提示（spec §9.4）。
    private static let dictionaryUnavailableMessage = "词库不可用"

    private let hostContext = HostExecutionContext.shared
    private let panel: CandidatePanelController
    private let bridge: RustHostBridge?
    private let bridgeError: BridgeError?

    private var session: ClientSession?
    /// 单调递增的会话序号（只在本控制器生命周期内有效）。
    private var sessionCounter: UInt64 = 0
    /// 消费闸门：只有引擎状态实际改变（generation 推进、无帧级错误）才消费（§6.3）。
    private var frameGate = FrameGate()
    /// 词库不可用提示是否已在本会话展示（避免每键重复弹出）。
    private var dictionaryUnavailableNotified = false

    public override init!(server: IMKServer!, delegate: Any!, client: Any!) {
        // IMK 在主线程构造控制器；面板因此可以在主线程创建。
        self.panel = MainActor.assumeIsolated { CandidatePanelController() }

        // 创建失败**不得**吞掉：保留结构化错误，稍后向用户显示「词库不可用」。
        var bridge: RustHostBridge?
        var bridgeError: BridgeError?
        do {
            bridge = try RustHostBridge(config: HostConfig.applicationSupport())
        } catch let error as BridgeError {
            bridgeError = error
        } catch {
            bridgeError = BridgeError(
                status: BridgeStatus.internalError,
                stage: BridgeStage.none,
                detail: "桥接初始化失败"
            )
        }
        self.bridge = bridge
        self.bridgeError = bridgeError

        super.init(server: server, delegate: delegate, client: client)
    }

    public override func activateServer(_ sender: Any!) {
        let nowMs = Self.monotonicMilliseconds()
        guard let client = sender as? any IMKTextInput else { return }
        dictionaryUnavailableNotified = false
        hostContext.sync {
            // 新会话开始前复位 Rust 侧状态。
            _ = bridge?.process(.reset(nowMs: nowMs))
            frameGate.reset()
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
            frameGate.reset()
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

        // 5) 持久化学习状态（安全输入下后端会跳过写盘，§7.3）。
        hostContext.sync { try? bridge?.persist() }
    }

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }

        // 词库不可用：不消费、不写 marked text，仅显示一次提示（§9.4）。
        guard let bridge else {
            notifyDictionaryUnavailable(client: sender as? any IMKTextInput)
            return false
        }

        let nowMs = Self.monotonicMilliseconds()
        let hasComposition = hostContext.sync { session?.hasComposition ?? false }
        let semantic = KeyEventNormalizer.normalize(
            event,
            hasComposition: hasComposition,
            nowMs: nowMs
        )

        // 交还应用：不发 Rust、不消费。
        guard semantic != .passthrough else { return false }

        // 只有 status OK 且帧级无错误才可能消费（§6.3）。可恢复错误先复位，
        // 然后按「未消费」处理，把按键交还应用。
        let frame = hostContext.sync { () -> FrameSnapshot? in
            guard let frame = bridge.process(semantic) else { return nil }
            if frame.error != nil {
                // 非 OK 帧一律不消费；损坏的引擎状态按其既有语义复位后继续。
                _ = bridge.process(.reset(nowMs: nowMs))
                frameGate.reset()
                return nil
            }
            return frame
        }
        guard let frame else { return false }

        // 边界 no-op：generation 未推进 ⇒ 引擎状态未变 ⇒ 不消费。
        let changed = hostContext.sync { frameGate.shouldConsume(frame) }
        guard changed else { return false }

        apply(frame: frame, client: sender as? any IMKTextInput)
        return true
    }

    /// 应用一个有效帧（§7.1：先 commit，再把 Pending/Raw 写为 marked text）。
    ///
    /// 顺序固定：commit → marked text → 面板 → persist_hint。安全输入下抑制面板与
    /// 组成文本（§7.3）。
    private func apply(frame: FrameSnapshot, client: (any IMKTextInput)?) {
        let policy = SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure())
        bridge?.setLearningEnabled(policy.learningEnabled)

        guard let client else { return }

        // 1) 提交是**唯一**写文档通道（§7.1）。Committed 预编辑段绝不走 setMarkedText。
        if let commit = frame.commit, !commit.isEmpty {
            client.insertText(commit, replacementRange: NSRange(location: NSNotFound, length: 0))
            hostContext.sync {
                session?.updateMarkedRange(NSRange(location: 0, length: 0))
            }
        }

        // 2) marked text 只允许 Pending / Raw。
        let marked = frame.markedText
        let markedLength = (marked as NSString).length
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: markedLength, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        hostContext.sync {
            session?.updateMarkedRange(
                marked.isEmpty
                    ? NSRange(location: 0, length: 0)
                    : NSRange(location: 0, length: markedLength)
            )
        }

        // 3) 候选面板。
        //    `NSScreen` 非 `Sendable`，只在主线程闭包内解析（AppKit 展示 API 本就在主线程）。
        let cursor = cursorRect(for: client, markedLength: markedLength)
        let panel = self.panel
        let showsComposition = policy.panelShowsCompositionText
        MainActor.assumeIsolated {
            guard showsComposition, !(frame.preedit.isEmpty && frame.candidates.isEmpty) else {
                panel.hide()
                return
            }
            panel.show(
                frame: frame,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor)
            )
        }

        // 4) 落盘提示（异步/空闲语义由 Rust 侧决定；此处只在提示时落一次）。
        if frame.persistHint != 0 {
            hostContext.sync { try? bridge?.persist() }
        }
    }

    /// 光标锚点：优先用 `attributes(forCharacterIndex:lineHeightRectangle:)` 的行矩形，
    /// 退化到 `firstRect(forCharacterRange:actualRange:)`。
    private func cursorRect(for client: any IMKTextInput, markedLength: Int) -> NSRect {
        var lineRect = NSRect.zero
        let index = max(markedLength - 1, 0)
        _ = client.attributes(forCharacterIndex: index, lineHeightRectangle: &lineRect)
        if !lineRect.isEmpty {
            return lineRect
        }
        var actual = NSRange()
        return client.firstRect(
            forCharacterRange: NSRange(location: max(markedLength, 0), length: 0),
            actualRange: &actual
        )
    }

    /// 解析包含光标矩形的屏幕。`NSScreen` 非 `Sendable`，调用点必须位于主线程隔离域。
    private static func screen(containing rect: NSRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
    }

    /// 显示「词库不可用」提示（不消费按键、不写 marked text）。
    private func notifyDictionaryUnavailable(client: (any IMKTextInput)?) {
        guard !dictionaryUnavailableNotified else { return }
        dictionaryUnavailableNotified = true
        guard let client else { return }
        let cursor = cursorRect(for: client, markedLength: 0)
        let panel = self.panel
        MainActor.assumeIsolated {
            panel.showMessage(
                Self.dictionaryUnavailableMessage,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor)
            )
        }
    }

    /// 单调时钟毫秒（Rust 层不取时钟，时间由宿主注入）。
    private static func monotonicMilliseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}
