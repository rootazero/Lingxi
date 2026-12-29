// InputControllerApplySettingsTests.swift
//
// Task 8：输入方案 / 简拼的单一应用入口。
// 覆盖：协议名 → FFI 编码、未知方案拒绝、save-before-publish 顺序、
// FFI setter 失败时 gate 保持关闭且运行镜像不伪造切换、revision 溢出先于落盘拒绝。
//
// 硬约束：不写生产 config / 凭据存储；全部使用 ConfigTestSupport 的临时 store。

import AIHostBridge
import AppKit
@testable import CandidatePanelController
import Foundation
@testable import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class InputControllerApplySettingsTests: XCTestCase {

    // MARK: - Mapping

    func testSchemeCodeMappingAndUnknownRejection() {
        XCTAssertEqual(InputController.schemeCode(for: "quanpin"), HostConfig.schemeQuanpin)
        XCTAssertEqual(InputController.schemeCode(for: "xiaohe"), HostConfig.schemeXiaohe)
        // 冻结 ABI：0 全拼 / 1 小鹤 / 2 自然码 / 3 微软 / 4 搜狗 / 5 智能 ABC / 6 加加 / 7 紫光。
        XCTAssertEqual(InputController.schemeCode(for: "ziranma"), 2)
        XCTAssertEqual(InputController.schemeCode(for: "microsoft"), 3)
        XCTAssertEqual(InputController.schemeCode(for: "sogou"), 4)
        XCTAssertEqual(InputController.schemeCode(for: "abc"), 5)
        XCTAssertEqual(InputController.schemeCode(for: "jiajia"), 6)
        XCTAssertEqual(InputController.schemeCode(for: "ziguang"), 7)
        XCTAssertNil(InputController.schemeCode(for: "unknown"))

        XCTAssertThrowsError(try InputController.schemeCodeThrowing(for: "unknown")) { error in
            XCTAssertEqual(error as? CloudSettingsApplyError, .invalidConfiguration)
        }
        XCTAssertEqual(try InputController.schemeCodeThrowing(for: "xiaohe"), HostConfig.schemeXiaohe)
        XCTAssertEqual(try InputController.schemeCodeThrowing(for: "ziguang"), 7)
    }

    // MARK: - Initial host config

    /// 首次建 bridge 时的读路径：`config.json` 的 xiaohe / jianpin=false 必须落到 HostConfig。
    func testInitialHostConfigMapsXiaoheWithJianpinOff() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-initial-host-config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var config = try store.load()
        config.inputScheme = "xiaohe"
        config.jianpinEnabled = false
        try store.save(config)

        let hostConfig = InputController.initialHostConfig(store: store)
        XCTAssertEqual(hostConfig.scheme, HostConfig.schemeXiaohe)
        XCTAssertFalse(hostConfig.jianpinEnabled)
    }

    /// 首次建宿主与词库热替换共用 `initialHostConfig`：两个本地候选开关默认开、各自独立落到 HostConfig。
    func testInitialHostConfigMapsLocalCandidateToggles() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-initial-local-candidates")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let defaults = InputController.initialHostConfig(store: store)
        XCTAssertTrue(defaults.englishCandidatesEnabled)
        XCTAssertTrue(defaults.emojiCandidatesEnabled)

        for (english, emoji) in [(false, true), (true, false), (false, false)] {
            var config = try store.load()
            config.englishCandidatesEnabled = english
            config.emojiCandidatesEnabled = emoji
            try store.save(config)
            let hostConfig = InputController.initialHostConfig(store: store)
            XCTAssertEqual(hostConfig.englishCandidatesEnabled, english)
            XCTAssertEqual(hostConfig.emojiCandidatesEnabled, emoji)
        }
    }

    // MARK: - Activation sync (multi-controller)

    /// 其他 controller 实例在下一次 `activateServer` 时必须把磁盘上的最新设置推给本实例 bridge。
    func testActivationPushesPersistedSettingsToBridge() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-activation-sync")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var config = try store.load()
        config.inputScheme = "xiaohe"
        config.jianpinEnabled = false
        try store.save(config)

        let backend = ApplySettingsBackend()
        let (controller, _) = makeController(store: store, backend: backend)
        controller.activateServer(ApplySettingsClient())

        XCTAssertEqual(Array(backend.calls.prefix(2)),
                       [.scheme(HostConfig.schemeXiaohe), .jianpin(false)],
                       "激活前必须按持久化值下发 scheme/jianpin")
    }

    // MARK: - Save before publish

    func testSchemeAndJianpinSaveDoesNotPublishAIWhileSettingsFaultIsLatched() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-scheme-during-ai-fault")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let backend = ApplySettingsBackend()
        let (controller, _) = makeController(store: store, backend: backend)
        let recording = RecordingBridgeForL2()
        let coordinator = TrackBCoordinator(bridge: recording, handleEpoch: 1,
            provider: RecordingProvider().port, timers: ManualTimers(), clock: { 1 })
        controller.attachTrackBCoordinatorForTests(coordinator)
        controller.activatePrediction(session: 1, activation: 1, clientToken: 1, secure: false)
        let accepted = try XCTUnwrap(controller.currentL2Configuration)
        let events = recording.events.count
        let rejectedStore = LingxiConfigurationStore(fileURL: store.configurationFileURL, beforeWrite: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: rejectedStore))
        var rejected = controller.loadL2Settings().settings
        rejected.l2ReplacementSlots = accepted.tailSlots == 1 ? 2 : 1
        XCTAssertThrowsError(try controller.applyL2Settings(rejected, consent: nil))

        try controller.applySettings(scheme: "xiaohe", jianpin: false)
        XCTAssertEqual(try store.load().inputScheme, "xiaohe")
        XCTAssertFalse(try store.load().jianpinEnabled)
        XCTAssertEqual(backend.calls.suffix(2), [.scheme(HostConfig.schemeXiaohe), .jianpin(false)])
        XCTAssertTrue(controller.cloudSettingsFault)
        XCTAssertEqual(controller.currentL2Configuration, accepted)
        XCTAssertEqual(controller.l2ConfigRevision, accepted.configRevision)
        XCTAssertEqual(controller.l2CapabilityRevision, accepted.capabilityRevision)
        XCTAssertFalse(recording.events.dropFirst(events).contains {
            switch $0.event {
            case .configChanged, .configChangedV2: return true
            default: return false
            }
        })
    }

    func testApplySettingsSavesBeforeCallingBridgeSetters() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-apply-settings")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var initial = try store.load()
        initial.inputScheme = "quanpin"
        initial.jianpinEnabled = true
        try store.save(initial)

        let backend = ApplySettingsBackend()
        backend.store = store
        let (controller, _) = makeController(store: store, backend: backend)

        try controller.applySettings(scheme: "xiaohe", jianpin: false)

        // 1) 先落盘：第一个 setter 被调用时，磁盘上已经是新值。
        let observed = try XCTUnwrap(backend.observedAtFirstSetter)
        XCTAssertEqual(observed.inputScheme, "xiaohe")
        XCTAssertEqual(observed.jianpinEnabled, false)

        // 2) 下发顺序：scheme 再 jianpin，值为映射后的编码。
        XCTAssertEqual(backend.calls, [.scheme(HostConfig.schemeXiaohe), .jianpin(false)])

        // 3) 运行镜像同步更新。
        XCTAssertEqual(controller.config.inputScheme, "xiaohe")
        XCTAssertEqual(controller.config.jianpinEnabled, false)
    }

    func testPreferencesJianpinOnlyApplyPreservesImportedSchemeUntilExplicitSelection() throws {
        let previousActive = InputController.active
        defer { InputController.active = previousActive }
        for isActive in [false, true] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-portable-preferences")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = ConfigTestSupport.makeStore(in: directory)
            var initial = try store.load()
            initial.inputScheme = "future-scheme"
            initial.jianpinEnabled = true
            try store.save(initial)
            let (controller, _) = makeController(store: store, backend: ApplySettingsBackend())
            InputController.active = isActive ? controller : nil
            let preferences = PreferencesWindowController(
                configStore: store, presentation: .headless,
                voiceSettingsStore: .init(fileURL: directory.appendingPathComponent("voice.json")))
            defer { preferences.close() }
            preferences.select(category: .chineseInput)
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(descendants)
            }
            let views = descendants(try XCTUnwrap(preferences.window?.contentView))
            let scheme = try XCTUnwrap(views.first {
                $0.accessibilityIdentifier() == "Preferences.inputMethod"
            } as? NSPopUpButton)
            let jianpin = try XCTUnwrap(views.first {
                $0.accessibilityIdentifier() == "Preferences.scheme.jianpin"
            } as? NSButton)
            let apply = try XCTUnwrap(views.first {
                $0.accessibilityIdentifier() == "Preferences.scheme.apply"
            } as? NSButton)
            XCTAssertEqual(scheme.selectedItem?.representedObject as? String, "quanpin")
            jianpin.performClick(nil)
            apply.performClick(nil)
            let unchanged = try JSONSerialization.jsonObject(
                with: Data(contentsOf: store.configurationFileURL)) as? [String: Any]
            XCTAssertEqual(unchanged?["inputScheme"] as? String, "future-scheme")
            XCTAssertFalse(try store.load().jianpinEnabled)

            // Selecting the displayed fallback explicitly must still replace the raw value.
            scheme.selectItem(at: 0)
            NSApplication.shared.sendAction(try XCTUnwrap(scheme.action), to: scheme.target, from: scheme)
            apply.performClick(nil)
            let replaced = try JSONSerialization.jsonObject(
                with: Data(contentsOf: store.configurationFileURL)) as? [String: Any]
            XCTAssertEqual(replaced?["inputScheme"] as? String, "quanpin")
        }
    }

    /// Turning auxiliary codes off needs no table, so an unreadable table folder is not worth reporting.
    func testTurningAuxiliaryCodesOffIgnoresAnUnreadableTableFolder() throws {
        let previousActive = InputController.active
        defer { InputController.active = previousActive }
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-auxiliary-off")
        let tables = directory.appendingPathComponent("dict/auxiliary/imported/tables")
        try FileManager.default.createDirectory(at: tables, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tables.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = ConfigTestSupport.makeStore(in: directory)
        var initial = try store.load()
        initial.auxiliary = AuxiliaryCodeSettings(selectedTable: .init(origin: .imported, id: "imported-mine"))
        initial.auxiliary.enabled = true
        initial.auxiliary.showAnnotations = false
        try store.save(initial)
        let backend = ApplySettingsBackend()
        let (controller, _) = makeController(store: store, backend: backend)
        InputController.active = controller
        let preferences = PreferencesWindowController(
            configStore: store, presentation: .headless,
            voiceSettingsStore: .init(fileURL: directory.appendingPathComponent("voice.json")))
        defer { preferences.close() }
        preferences.select(category: .chineseInput)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(preferences.window?.contentView))
        let enabled = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "启用辅助码" })
        XCTAssertEqual(enabled.state, .on)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: tables.path)
        backend.auxiliaryConfigs = []

        enabled.performClick(nil)

        XCTAssertFalse(try store.load().auxiliary.enabled)
        XCTAssertEqual(backend.auxiliaryConfigs.last?.enabled, false)
        let texts = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(texts.contains("辅助码设置已应用。"), "\(texts.filter { $0.contains("辅助码") })")

        // An engine that refuses the change is still reported.
        enabled.performClick(nil)
        backend.failOnAuxiliary = true
        enabled.performClick(nil)
        XCTAssertFalse(try store.load().auxiliary.enabled)
        let refused = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(refused.contains { $0.contains("setAuxiliaryConfig failed") },
                      "\(refused.filter { $0.contains("辅助码") })")
    }

    // MARK: - Failure gates

    func testBridgeSetterFailureKeepsGateClosedAndDoesNotPublishRuntimeMirror() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-apply-settings-failure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var initial = try store.load()
        initial.inputScheme = "quanpin"
        initial.jianpinEnabled = true
        try store.save(initial)

        let backend = ApplySettingsBackend()
        backend.failOnScheme = true
        let (controller, coordinator) = makeController(store: store, backend: backend)

        // 先放一个可信策略，证明失败路径确实把 gate 关掉了（而不是本来就没开）。
        coordinator.updateCloudPolicy(openPolicy())
        XCTAssertNotNil(coordinator.cloudPolicy)

        let revisionBefore = controller.l2ConfigRevision
        XCTAssertThrowsError(try controller.applySettings(scheme: "xiaohe", jianpin: false)) { error in
            XCTAssertEqual(error as? BridgeError, BridgeError(
                status: BridgeStatus.internalError, stage: BridgeStage.abi, detail: "setScheme failed"))
        }

        // gate 关闭；失败后不刷新镜像，也不推进 revision。
        XCTAssertNil(coordinator.cloudPolicy, "FFI 失败后 gate 必须保持关闭")
        XCTAssertEqual(controller.l2ConfigRevision, revisionBefore)
        XCTAssertEqual(controller.config.inputScheme, "quanpin", "运行镜像不得伪称已切换")
        XCTAssertEqual(controller.config.jianpinEnabled, true)

        // 落盘已发生且不回滚（下次宿主激活生效），这是显式记录的非原子行为。
        let reloaded = try store.load()
        XCTAssertEqual(reloaded.inputScheme, "xiaohe")
        XCTAssertEqual(reloaded.jianpinEnabled, false)
    }

    func testRevisionOverflowIsRejectedBeforeSaving() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-apply-settings-overflow")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var initial = try store.load()
        initial.inputScheme = "quanpin"
        initial.jianpinEnabled = true
        try store.save(initial)

        let backend = ApplySettingsBackend()
        let (controller, coordinator) = makeController(store: store, backend: backend)
        coordinator.updateCloudPolicy(openPolicy())
        controller.l2ConfigRevision = .max

        XCTAssertThrowsError(try controller.applySettings(scheme: "xiaohe", jianpin: false)) { error in
            XCTAssertEqual(error as? CloudSettingsApplyError, .revisionOverflow)
        }

        // 溢出在 closeCloud / save / FFI 之前拒绝：gate 仍开、磁盘未写、setter 未调。
        XCTAssertNotNil(coordinator.cloudPolicy)
        XCTAssertTrue(backend.calls.isEmpty)
        let reloaded = try store.load()
        XCTAssertEqual(reloaded.inputScheme, "quanpin")
        XCTAssertEqual(reloaded.jianpinEnabled, true)
    }

    /// setScheme 成功、setJianpin 失败：partial publish。gate 关闭、revision 与运行镜像不变，
    /// 已落盘配置保留（下次激活生效）。
    func testJianpinFailureAfterSchemeKeepsGateClosedAndDoesNotPublish() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-apply-settings-jianpin-failure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        var initial = try store.load()
        initial.inputScheme = "quanpin"
        initial.jianpinEnabled = true
        try store.save(initial)

        let backend = ApplySettingsBackend()
        backend.failOnJianpin = true
        let (controller, coordinator) = makeController(store: store, backend: backend)
        coordinator.updateCloudPolicy(openPolicy())
        XCTAssertNotNil(coordinator.cloudPolicy)

        let configRevisionBefore = controller.l2ConfigRevision
        let capabilityRevisionBefore = controller.l2CapabilityRevision
        XCTAssertThrowsError(try controller.applySettings(scheme: "xiaohe", jianpin: false)) { error in
            XCTAssertEqual(error as? BridgeError, BridgeError(
                status: BridgeStatus.internalError, stage: BridgeStage.abi, detail: "setJianpin failed"))
        }

        XCTAssertEqual(backend.calls, [.scheme(HostConfig.schemeXiaohe)],
                       "scheme 已下发、jianpin 失败：不得补发或重试")
        XCTAssertNil(coordinator.cloudPolicy, "partial publish 后 gate 必须保持关闭")
        XCTAssertEqual(controller.l2ConfigRevision, configRevisionBefore)
        XCTAssertEqual(controller.l2CapabilityRevision, capabilityRevisionBefore)
        XCTAssertEqual(controller.config.inputScheme, "quanpin", "运行镜像不得伪称已切换")
        XCTAssertEqual(controller.config.jianpinEnabled, true)

        // 落盘不回滚（下次宿主激活生效）。
        let reloaded = try store.load()
        XCTAssertEqual(reloaded.inputScheme, "xiaohe")
        XCTAssertEqual(reloaded.jianpinEnabled, false)
    }

    // MARK: - Harness

    private func makeController(
        store: LingxiConfigurationStore,
        backend: ApplySettingsBackend
    ) -> (InputController, TrackBCoordinator) {
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let controller = InputController(
            bridge: bridge,
            panel: CandidatePanelController(presentation: .offscreen),
            client: ApplySettingsClient(),
            configStore: store
        )
        // 硬约束：L2 store 必须指向同一个临时 config.json，禁止读真实用户配置。
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        let coordinator = TrackBCoordinator(
            bridge: RecordingBridgeForL2(), handleEpoch: 1,
            provider: RecordingProvider().port,
            timers: ManualTimers(), clock: { 1 }
        )
        coordinator.activate(session: 1, activation: 1, client: 1, config: .disabled, secure: false)
        controller.attachTrackBCoordinatorForTests(coordinator)
        return (controller, coordinator)
    }

    private func openPolicy() -> CloudPolicy {
        CloudPolicy(
            targetConfigured: true, secureInputActive: false, aiEnabled: true, mode: .cloud,
            consentRevision: 1, origin: "https://api.deepseek.com", fieldScope: "test", consentGranted: true,
            configuration: nil
        )
    }
}

// MARK: - Backend

private final class ApplySettingsBackend: HostBackend {
    enum Call: Equatable {
        case scheme(UInt32)
        case jianpin(Bool)
    }

    var calls: [Call] = []
    var auxiliaryConfigs: [AuxiliaryConfig] = []
    var failOnScheme = false
    var failOnJianpin = false
    var failOnAuxiliary = false
    /// 第一个 setter 被调用时读取的配置快照；用于证明「先落盘、后下发」。
    var store: LingxiConfigurationStore?
    private(set) var observedAtFirstSetter: LingxiConfiguration?

    private func observe() {
        guard observedAtFirstSetter == nil, let store else { return }
        observedAtFirstSetter = try? store.load()
    }

    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        observe()
        if failOnScheme {
            throw BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi,
                              detail: "setScheme failed")
        }
        calls.append(.scheme(scheme))
        return frame()
    }

    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        observe()
        if failOnJianpin {
            throw BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi,
                              detail: "setJianpin failed")
        }
        calls.append(.jianpin(enabled))
        return frame()
    }

    func frame() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: nil, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }

    func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot? {
        if failOnAuxiliary {
            throw BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi,
                              detail: "setAuxiliaryConfig failed")
        }
        auxiliaryConfigs.append(config)
        return nil
    }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32,
                    limit: UInt32) throws -> CandidateSliceSnapshot {
        throw BridgeError(status: BridgeStatus.staleResult, stage: BridgeStage.abi, detail: "no slice")
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        frame()
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

// MARK: - Client

private final class ApplySettingsClient: NSObject, IMKTextInput {
    func insertText(_ string: Any!, replacementRange: NSRange) {}
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 0, y: 0, width: 1, height: 1)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.apply-settings" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "apply-settings-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
