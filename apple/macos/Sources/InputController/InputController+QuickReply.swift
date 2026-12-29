// InputController+QuickReply.swift
//
// L4 主动剪贴板快捷回复的菜单入口、协调器与生命周期。
//
// 设计约束（plan: L4 quick reply）：
// 1. 菜单项被真实点击时才读取一次 `NSPasteboard.general.string(forType: .string)`；
//    没有 timer、没有轮询、没有后台读取。
// 2. 点击本身不触网；只有窗口里的「生成回复」按钮（第二次明确点击）才发请求。
// 3. 插入只在「插入」按钮上发生一次 `client.insertText`，不做全局键鼠模拟。
// 4. 生成前后都校验 client identity / secure / composition；变化即明确拒绝，
//    不自动替换编辑过的预览文本，也不发送。
// 5. 剪贴板内容只作为数据字段进入请求；L4 的会话背景只来自用户在手填框里
//    主动粘贴/输入并勾选授权的内容，绝不读取聊天历史，也不注入 L2。

import AppKit
import CloudAI
import Foundation
import HostSupport
import InputMethodKit

// MARK: - 目标与候选状态

/// 一次快速回复绑定的客户端身份：bundle id + 控制器维护的 opaque token。
struct QuickReplyTarget: Equatable, Sendable {
    let bundleIdentifier: String?
    let clientToken: UInt64
}

/// 云端是否可用（cloud master / provider / key）。
enum QuickReplyReadiness: Equatable, Sendable {
    case ready
    case aiMasterDisabled
    case localMode
    case cloudNotConfigured

    var rejectionMessage: String? {
        switch self {
        case .ready: return nil
        case .aiMasterDisabled: return "AI 总开关未开启，快捷回复不可用。"
        case .localMode: return "当前是本地模式，快捷回复仅走云端；已拒绝发送。"
        case .cloudNotConfigured: return "未配置云端 API key，已拒绝发送。"
        }
    }
}

/// 预览 / 生成阶段的呈现缝（生产为 `QuickReplyWindowController`，测试用 fake）。
@MainActor
protocol QuickReplyPresenting: AnyObject {
    func showClipboard(_ clipboard: String, destination: String)
    func setGenerating(_ generating: Bool)
    func showReply(_ reply: String)
    func showFailure(_ message: String)
    func closePanel()
    /// 上下文 / 授权变化后作废旧预览：清空预览框、隐藏「插入」，但**不关闭面板**、
    /// 也不改剪贴板快照，用户可在同一面板重新生成。
    func invalidatePreview()
}

extension QuickReplyPresenting {
    /// 默认实现：没有可失效的预览时什么也不做。
    func invalidatePreview() {}
}

extension QuickReplyWindowController: QuickReplyPresenting {}

// MARK: - 隐私判定

/// 把「配置读取结果 + 当前焦点 / 安全状态」映射为是否允许 AI（纯函数，可 headless 测试）。
///
/// 配置文件**不存在**时 `LingxiConfigurationStore.load()` 自身返回默认配置，属于合法路径；
/// 读取 / 解码失败（IO、权限、损坏 JSON）必须 fail-closed 返回 false，
/// 绝不像 `(try? load()) ?? .default` 那样回落到「默认配置全允许」。
enum QuickReplyPrivacyAssessment {
    /// `configuration == nil` 表示读取 / 解码失败（fail-closed）。
    /// 文件缺失时 `LingxiConfigurationStore.load()` 自己返回默认配置，不会走到 nil。
    static func allows(configuration: LingxiConfiguration?,
                       isSecure: Bool,
                       bundleIdentifier: String?) -> Bool {
        guard let configuration else { return false }
        return InputPrivacyPolicy.evaluate(bundleID: bundleIdentifier,
                                           isSecure: isSecure,
                                           context: nil,
                                           configuration: configuration).aiAllowed
    }
}

// MARK: - 协调器

/// L4 状态机：读取一次剪贴板 → 窗口预览 → 明确生成 → 可取消 → 校验身份后一次插入。
/// 全部依赖注入，测试不需要真实 pasteboard / IMK client / 网络。
@MainActor
final class QuickReplyCoordinator {
    private let service: CloudQuickReplyService
    // 依赖闭包都只在 MainActor 上调用；显式标注避免测试注入时跨隔离域发送。
    private let clipboardProvider: @MainActor () -> String?
    private let targetProvider: @MainActor () -> QuickReplyTarget?
    private let secureProvider: @MainActor () -> Bool
    /// 当前输入的隐私判定（`InputPrivacyPolicy`）是否允许 AI；注入以便测试。
    /// 未识别 bundle / 失焦 / 安全输入 / 策略禁用均必须返回 false。
    private let privacyAllowed: @MainActor () -> Bool
    private let composingProvider: @MainActor () -> Bool
    private let readiness: @MainActor () -> QuickReplyReadiness
    private let inserter: @MainActor (String) -> Bool
    private let presenter: any QuickReplyPresenting

    private(set) var isGenerating = false
    /// 每次点击 / 取消都 +1；只有最新一代的回包可以展示或插入。
    private var generation: UInt64 = 0
    private var pinnedTarget: QuickReplyTarget?
    private var clipboardSnapshot: String?
    private var confirmedTarget: String?
    private var task: Task<Void, Never>?
    /// 当前屏幕上「有效预览」所属的 generation；nil 表示没有可确认的预览。
    /// 生成开始、生成失败、上下文 / 授权变化、取消都会把它置 nil，
    /// 这样旧的 `confirm` 即使被直接调用也无法插入上次的文本。
    private var previewGeneration: UInt64?

    init(service: CloudQuickReplyService,
         clipboardProvider: @escaping @MainActor () -> String?,
         targetProvider: @escaping @MainActor () -> QuickReplyTarget?,
         secureProvider: @escaping @MainActor () -> Bool,
         privacyAllowed: @escaping @MainActor () -> Bool,
         composingProvider: @escaping @MainActor () -> Bool,
         readiness: @escaping @MainActor () -> QuickReplyReadiness,
         inserter: @escaping @MainActor (String) -> Bool,
         presenter: any QuickReplyPresenting) {
        self.service = service
        self.clipboardProvider = clipboardProvider
        self.targetProvider = targetProvider
        self.secureProvider = secureProvider
        self.privacyAllowed = privacyAllowed
        self.composingProvider = composingProvider
        self.readiness = readiness
        self.inserter = inserter
        self.presenter = presenter
    }

    /// 菜单点击：唯一一次剪贴板读取。此处不发任何网络请求。
    func begin() {
        guard !isGenerating else { return }
        // 新一轮点击先作废上一轮的一切：预览、剪贴板快照、固定目标、在途请求。
        // 必须发生在 readiness / secure / privacy / target / 剪贴板任何 gate 之前——
        // 这样后续任一 gate 失败时，旧快照与旧预览都不可能被 generate / confirm 复用。
        generation &+= 1
        // 只有确实存在上一轮状态时才让 presenter 作废预览（无宿状态时是空操作）。
        let hadStaleState = clipboardSnapshot != nil || previewGeneration != nil
        previewGeneration = nil
        clipboardSnapshot = nil
        confirmedTarget = nil
        pinnedTarget = nil
        task?.cancel()
        task = nil
        isGenerating = false
        if hadStaleState { presenter.invalidatePreview() }
        if let message = readiness().rejectionMessage {
            presenter.showFailure(message)
            return
        }
        guard !secureProvider() else {
            presenter.showFailure("安全输入场景禁止使用快捷回复。")
            return
        }
        // 隐私判定在任何剪贴板读取之前：未知 bundle / 失焦 / 隐私模式 /
        // 禁用列表一律不读剪贴板，也不产生请求。
        guard privacyAllowed() else {
            presenter.showFailure("当前应用或隐私策略禁止 AI，已拒绝快捷回复。")
            return
        }
        guard let target = targetProvider() else {
            presenter.showFailure("没有可用的输入会话，已拒绝。")
            return
        }
        let raw: String?
        do {
            raw = try CloudQuickReplyPolicy.validatedClipboard(clipboardProvider())
        } catch {
            presenter.showFailure(Self.message(for: error))
            return
        }
        guard let raw else { return }
        // generation 已在入口处推进（本轮唯一一次），这里不再重复 advance。
        guard let destination = service.destination else {
            presenter.showFailure("云端地址无效，请重新设置。")
            return
        }
        confirmedTarget = destination
        pinnedTarget = target
        clipboardSnapshot = raw
        presenter.showClipboard(raw, destination: destination)
    }

    /// 「生成回复」：第二次明确点击才发送；背景只在勾选授权后进入请求。
    func generate(memory: String, memoryAuthorized: Bool) {
        guard !isGenerating, let clipboard = clipboardSnapshot, let confirmedTarget else { return }
        // 一开始就作废上一次的预览：本次失败绝不允许再确认旧文本。
        previewGeneration = nil
        if let message = readiness().rejectionMessage {
            presenter.showFailure(message)
            return
        }
        guard targetProvider() == pinnedTarget else {
            presenter.showFailure("输入客户端已切换，未发送；请重新打开快捷回复。")
            return
        }
        // 实际发送前的二次校验：面板打开后 secure / 隐私状态变化也必须拒绝，
        // 不允许已生成的预览绕过当前策略。
        guard !secureProvider() else {
            presenter.showFailure("安全输入已开启，已拒绝发送。")
            return
        }
        guard privacyAllowed() else {
            presenter.showFailure("当前应用或隐私策略禁止 AI，已拒绝发送。")
            return
        }
        let authorizedMemory: String?
        do {
            // 严格模式：超上限直接拒绝并提示，绝不静默截断后上传。
            authorizedMemory = try CloudQuickReplyPolicy.validatedMemory(memory,
                                                                        authorized: memoryAuthorized)
        } catch {
            presenter.showFailure((error as? LocalizedError)?.errorDescription
                                    ?? "本次记忆不符合上传要求，已拒绝发送。")
            return
        }
        let input = CloudQuickReplyInput(clipboardMessage: clipboard,
                                         userAuthorizedMemory: authorizedMemory)
        generation &+= 1
        let current = generation
        isGenerating = true
        presenter.setGenerating(true)
        task?.cancel()
        let service = self.service
        task = Task { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await service.generate(input: input, confirmedTarget: confirmedTarget) { [weak self] in
                    guard let self else { return false }
                    return self.readiness() == .ready && !self.secureProvider() && self.privacyAllowed()
                        && self.pinnedTarget == self.targetProvider()
                })
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.finish(current, result: result)
        }
    }

    private func finish(_ generation: UInt64, result: Result<String, Error>) {
        guard generation == self.generation else { return }
        task = nil
        isGenerating = false
        switch result {
        case .success(let reply):
            previewGeneration = generation
            presenter.setGenerating(false)
            presenter.showReply(reply)
        case .failure(let error):
            previewGeneration = nil
            presenter.setGenerating(false)
            if case CloudQuickReplyError.cancelled = error { return }
            presenter.showFailure(Self.message(for: error))
        }
    }

    /// 上下文变化（联系人 / 风格 / 背景 / 历史 / 发送授权）：作废旧预览。
    /// generation +1 让在途回包与旧确认失效；保留剪贴板快照与固定目标，
    /// 用户可以原面板重新生成；不关闭面板、不插入、不发送。
    func invalidatePreview() {
        let wasGenerating = isGenerating
        generation &+= 1
        previewGeneration = nil
        task?.cancel()
        task = nil
        isGenerating = false
        if wasGenerating { presenter.setGenerating(false) }
        presenter.invalidatePreview()
    }

    /// 取消：失效当前 generation，迟到结果不会展示；窗口关闭、不写入任何文本。
    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        isGenerating = false
        clipboardSnapshot = nil
        confirmedTarget = nil
        pinnedTarget = nil
        previewGeneration = nil
        presenter.closePanel()
    }

    /// 「插入」：确认按钮唯一写路径。身份 / 焦点 / composition / secure 任一变化都拒绝，
    /// 不做自动替换、不重发。
    @discardableResult
    func confirm(_ text: String) -> Bool {
        guard !isGenerating else {
            presenter.showFailure("仍在生成中，不能插入。")
            return false
        }
        // 只有本代生成成功展示的预览才能确认；上下文 / 授权变化或生成失败后
        // 旧预览已作废，直接调用 confirm 也必须拒绝。
        guard previewGeneration != nil else {
            presenter.showFailure("没有有效的回复预览（尚未生成或上下文已变化），已拒绝插入。")
            return false
        }
        guard let pinned = pinnedTarget, let current = targetProvider(), current == pinned else {
            presenter.showFailure("输入客户端已切换，已拒绝插入；预览未被修改。")
            return false
        }
        guard !secureProvider() else {
            presenter.showFailure("安全输入已开启，已拒绝插入；预览未被修改。")
            return false
        }
        // 隐私撤权 / 配置读取失败后的确认一律拒绝（无插入）。
        guard privacyAllowed() else {
            presenter.showFailure("当前应用或隐私策略禁止 AI，已拒绝插入。")
            return false
        }
        guard !composingProvider() else {
            presenter.showFailure("当前仍有未完成的输入组合，已拒绝插入。")
            return false
        }
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty,
              reply.count <= CloudQuickReplyPolicy.maxReplyCharacters else {
            presenter.showFailure("回复为空或过长，已拒绝插入。")
            return false
        }
        guard inserter(reply) else {
            presenter.showFailure("插入失败：目标输入框不可用。")
            return false
        }
        clipboardSnapshot = nil
        confirmedTarget = nil
        pinnedTarget = nil
        previewGeneration = nil
        presenter.closePanel()
        return true
    }

    private static func message(for error: Error) -> String {
        if let localizable = error as? LocalizedError, let description = localizable.errorDescription {
            return description
        }
        return "快捷回复失败：\(String(describing: error))"
    }
}

// MARK: - InputController 入口

extension InputController {
    /// 菜单 selector（由 InputController.swift 的 `menu()` 挂接）：`#selector(quickReplyFromClipboard(_:))`。
    @objc func quickReplyFromClipboard(_ sender: Any?) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            QuickReplyRuntime.coordinator(for: controller).begin()
        }
    }

    /// 生命周期入口：停用 / 会话结束 / 窗口关闭时由 controller 调用，取消在途请求并关闭窗口。
    @MainActor
    func cancelQuickReply() {
        QuickReplyRuntime.cancelIfBound(to: self)
    }

    /// 生成时读取云端就绪状态：AI 总开关、provider、config.json 中的 key。
    func quickReplyReadiness() -> QuickReplyReadiness {
        let settings = l2SettingsStoreInternal.load()
        guard settings.aiMasterEnabled else { return .aiMasterDisabled }
        guard !cloudSettingsFault, settings.provider == .cloud else { return .localMode }
        let apiKey = cloudSettingsPersistence.loadSettings().apiKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return apiKey.isEmpty ? .cloudNotConfigured : .ready
    }

    /// 一次插入：复用会话 client 与 secure 检查；不做任何全局键鼠模拟。
    @MainActor
    func insertQuickReplyText(_ text: String) -> Bool {
        guard !secureInputProvider() else { return false }
        guard let client = hostContext.sync({ () -> (any IMKTextInput)? in
            guard let session, session.isActive else { return nil }
            return session.client
        }) else { return false }
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        return true
    }
}

// MARK: - 进程内单例接线

/// IMK 控制器可被多次实例化，但窗口与会话级状态只需一份。所有访问都在 MainActor。
@MainActor
enum QuickReplyRuntime {
    private static var coordinatorStorage: QuickReplyCoordinator?
    /// 当前协调器闭包所绑定的那个 controller（weak：绝不延长它的生命周期）。
    /// IMK 进程内可能同时存在多个 `InputController` 实例；闭包只捕获一个 controller，
    /// 所以只有同一个 controller 才能复用缓存的协调器，否则会读到上一个 controller 的
    /// 会话 / client token。owner 释放（weak 变 nil）后同样不复用，直接重建。
    private static weak var boundController: InputController?
    private static let window = QuickReplyWindowController()

    static var shared: QuickReplyCoordinator? { coordinatorStorage }

    static func cancelIfBound(to controller: InputController) {
        if boundController === controller { coordinatorStorage?.cancel() }
    }

    static func coordinator(for controller: InputController) -> QuickReplyCoordinator {
        if let cached = coordinatorStorage, boundController === controller { return cached }
        // controller 变了（或上一个 owner 已释放）：先取消旧协调器的在途请求、作废旧预览，
        // 再重建。旧协调器不关闭任何宿主状态，也不保留对新 controller 的引用。
        if let previous = coordinatorStorage {
            previous.cancel()
            previous.invalidatePreview()
            coordinatorStorage = nil
        }
        boundController = nil
        weak let weakController = controller
        let coordinator = QuickReplyCoordinator(
            service: CloudQuickReplyService(settingsStore: CloudAISettingsStore(configStore: controller.configStore)),
            clipboardProvider: {
                // 仅在此处（菜单点击路径）读取一次；无 timer / 无轮询。
                NSPasteboard.general.string(forType: .string)
            },
            targetProvider: {
                guard let controller = weakController else { return nil }
                return controller.hostContext.sync {
                    guard let session = controller.session, session.isActive,
                          let client = session.client else { return nil }
                    let token = controller.currentClientToken
                    guard token != 0 else { return nil }
                    return QuickReplyTarget(bundleIdentifier: client.bundleIdentifier(),
                                            clientToken: token)
                }
            },
            secureProvider: { weakController?.secureInputProvider() ?? true },
            privacyAllowed: {
                // 只读当前 source bundle + 最新配置做本地判定；不新增宿主读取 /
                // 存储，也不读取输入文本。无活动会话（失焦）按未知处理。
                guard let controller = weakController else { return false }
                return controller.hostContext.sync { () -> Bool in
                    let client = (controller.session?.isActive == true) ? controller.session?.client : nil
                    // P1：配置读取 / 解码失败必须 fail-closed（nil ⇒ 拒绝）；
                    // 缺文件时 load 自身返回默认配置，属于合法路径。
                    let configuration = try? controller.configStore.load()
                    return QuickReplyPrivacyAssessment.allows(
                        configuration: configuration,
                        isSecure: controller.secureInputProvider(),
                        bundleIdentifier: client?.bundleIdentifier())
                }
            },
            composingProvider: {
                guard let controller = weakController else { return true }
                return controller.hostContext.sync { controller.session?.hasComposition ?? false }
            },
            readiness: {
                guard let controller = weakController else { return .cloudNotConfigured }
                return controller.quickReplyReadiness()
            },
            inserter: { text in
                guard let controller = weakController else { return false }
                return controller.insertQuickReplyText(text)
            },
            presenter: window
        )
        // 全部用 weak 捕获，避免 window -> closure -> coordinator -> presenter(window) 循环。
        window.onGenerate = { [weak coordinator] memory, authorized in
            coordinator?.generate(memory: memory, memoryAuthorized: authorized)
        }
        window.onConfirm = { [weak coordinator] text in
            _ = coordinator?.confirm(text)
        }
        window.onCancel = { [weak coordinator] in coordinator?.cancel() }
        window.onContextChanged = { [weak coordinator] in coordinator?.invalidatePreview() }
        coordinatorStorage = coordinator
        boundController = controller
        return coordinator
    }
}
