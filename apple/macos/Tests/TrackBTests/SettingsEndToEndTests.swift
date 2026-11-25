// SettingsEndToEndTests.swift
//
// Task 10：设置 UI 的端到端验收。
//
// 覆盖两件事，且全部在隔离存储上完成：
// 1. 默认 `config.json` → `InputController.applySettings(scheme: "xiaohe", jianpin: false)`：
//    磁盘字段、FFI setter 顺序/值（先落盘后下发）、运行镜像（setter 期间仍是旧值、返回后才发布）、
//    下一次 HostConfig 初始化/激活读取路径。
// 2. `CandidateLayoutPreferences.showPinyinInPanel` 的旧 UserDefaults → config.json 迁移，
//    以及写入后只从注入的临时 store 读取（不读 `.standard`、不碰生产 config.json）。
//
// 硬约束：不读写生产 `config.json` / 生产凭据存储 / 生产 UserDefaults。面板的
// `readPreferences` 也显式注入隔离来源，避免 `CandidatePanelController(presentation: .offscreen)` 默认构造
// 触发生产配置读取或迁移写入。

import AIHostBridge
import AppKit
@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
import XCTest

@MainActor
final class SettingsEndToEndTests: XCTestCase {

    // XCTest 的 `setUpWithError()` / `tearDown()` 是 nonisolated 的，而本类是 `@MainActor`；
    // 夹具状态显式退出 actor 隔离，才能在 setup/teardown 里安全读写。
    nonisolated(unsafe) private var defaultsSuiteName: String!
    nonisolated(unsafe) private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaultsSuiteName = "SettingsEndToEndTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
    }

    override func tearDown() {
        if let defaultsSuiteName {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        defaults = nil
        defaultsSuiteName = nil
        super.tearDown()
    }

    // MARK: - 默认配置 → 应用小鹤 + 关简拼

    func testDefaultConfigApplySettingsEndToEnd() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-settings-e2e")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        // 明确把默认配置写到临时文件：E2E 的起点是「磁盘上的默认配置」，不是内存默认值。
        try store.save(.default)
        XCTAssertEqual(try store.load(), .default)

        let backend = EndToEndBackend(store: store)
        let (controller, client) = makeController(store: store, backend: backend)

        XCTAssertEqual(controller.config.inputScheme, "quanpin")
        XCTAssertTrue(controller.config.jianpinEnabled)

        try controller.applySettings(scheme: "xiaohe", jianpin: false)

        // 1) 磁盘字段：只有方案/简拼变化，其它非敏感字段原样保留。
        let disk = try store.load()
        XCTAssertEqual(disk.inputScheme, "xiaohe")
        XCTAssertFalse(disk.jianpinEnabled)
        XCTAssertEqual(disk.version, LingxiConfiguration.default.version)
        XCTAssertEqual(disk.inputModeSwitchKey, LingxiConfiguration.default.inputModeSwitchKey)
        XCTAssertEqual(disk.chinesePunctuationMode, LingxiConfiguration.default.chinesePunctuationMode)
        XCTAssertEqual(disk.englishPunctuationMode, LingxiConfiguration.default.englishPunctuationMode)
        XCTAssertEqual(disk.cloudEndpoint, LingxiConfiguration.default.cloudEndpoint)
        XCTAssertEqual(disk.showPinyinInCandidates, LingxiConfiguration.default.showPinyinInCandidates)

        // 2) FFI setter 顺序与值：scheme 先、jianpin 后；且第一个 setter 被调用时磁盘已是新值。
        XCTAssertEqual(backend.calls, [.scheme(HostConfig.schemeXiaohe), .jianpin(false)])
        XCTAssertEqual(backend.configAtFirstSetter?.inputScheme, "xiaohe")
        XCTAssertEqual(backend.configAtFirstSetter?.jianpinEnabled, false)

        // 3) 运行镜像的发布时机：第一个 setter 被调用时仍是旧值（quanpin/true），
        //    证明 `applySettings` 在校验与两个 setter 都成功之后才发布 `config`。
        //    只断言返回后的新值无法证伪「提前发布」，因此这里必须取 setter 期间的快照。
        let mirrorAtFirstSetter = try XCTUnwrap(backend.runtimeMirrorAtFirstSetter,
                                                "runtime mirror observer 未被注入或未被调用")
        XCTAssertEqual(mirrorAtFirstSetter.inputScheme, "quanpin")
        XCTAssertTrue(mirrorAtFirstSetter.jianpinEnabled)

        // 4) 运行镜像（`applySettings` 返回后同一 controller 读到新值）。
        XCTAssertEqual(controller.config.inputScheme, "xiaohe")
        XCTAssertFalse(controller.config.jianpinEnabled)
        XCTAssertEqual(controller.l2ConfigRevision, 1)

        // 5) 下一次 HostConfig 初始化/激活读取路径从磁盘解析（不是本次 controller 的运行镜像）。
        let nextHostConfig = InputController.initialHostConfig(store: store)
        XCTAssertEqual(nextHostConfig.scheme, HostConfig.schemeXiaohe)
        XCTAssertFalse(nextHostConfig.jianpinEnabled)

        // 6) 设置应用不写文档：没有客户端文本插入。
        XCTAssertTrue(client.insertedTexts.isEmpty)
    }

    func testFirstControllerGenerationCatchUpNotifiesPreferencesOnce() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-dictionary-catch-up")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let backend = EndToEndBackend(store: store)
        let (controller, _) = makeController(store: store, backend: backend)
        let previous = InputController.active
        defer { InputController.active = previous }
        InputController.active = nil
        // Model an updater generation published while there was no active controller.
        controller.appliedDictionaryGeneration = .max
        let notification = expectation(forNotification: InputController.dictionaryHostDidAdopt, object: controller)
        notification.assertForOverFulfill = true
        controller.activateServer(nil)
        controller.activateServer(nil)
        wait(for: [notification], timeout: 0.5)
        XCTAssertEqual(backend.reloadConfigs.count, 1)
    }

    func testFirstControllerWithoutGenerationCatchUpNotifiesPreferencesOnce() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-dictionary-first-controller")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let backend = EndToEndBackend(store: store)
        let (controller, _) = makeController(store: store, backend: backend)
        let previous = InputController.active
        defer { InputController.active = previous }
        InputController.active = nil
        controller.appliedDictionaryGeneration = DictionaryUpdateCoordinator.shared.generation
        let notification = expectation(forNotification: InputController.dictionaryHostDidAdopt, object: controller)
        notification.assertForOverFulfill = true
        controller.activateServer(nil)
        controller.activateServer(nil)
        wait(for: [notification], timeout: 0.5)
        XCTAssertTrue(backend.reloadConfigs.isEmpty)
    }

    func testCandidateSettingsSaveReloadResetAndStayIndependent() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-settings-e2e-candidates")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        try store.save(.default)

        let backend = EndToEndBackend(store: store)
        let (controller, _) = makeController(store: store, backend: backend)

        var englishDisabled = try store.load()
        englishDisabled.englishCandidatesEnabled = false
        englishDisabled.inputScheme = "xiaohe"
        englishDisabled.cloudApiKey = "sk-preserve"
        try store.save(englishDisabled)
        try controller.reloadDictionaries()
        let afterEnglish = try XCTUnwrap(backend.reloadConfigs.last)
        XCTAssertFalse(afterEnglish.englishCandidatesEnabled)
        XCTAssertTrue(afterEnglish.emojiCandidatesEnabled)
        XCTAssertEqual(try store.load().inputScheme, "xiaohe")
        XCTAssertEqual(try store.load().cloudApiKey, "sk-preserve")

        var emojiDisabled = try store.load()
        emojiDisabled.emojiCandidatesEnabled = false
        try store.save(emojiDisabled)
        try controller.reloadDictionaries()
        let afterEmoji = try XCTUnwrap(backend.reloadConfigs.last)
        XCTAssertFalse(afterEmoji.englishCandidatesEnabled)
        XCTAssertFalse(afterEmoji.emojiCandidatesEnabled)

        try store.save(.default)
        try controller.reloadDictionaries()
        let afterReset = try XCTUnwrap(backend.reloadConfigs.last)
        XCTAssertTrue(afterReset.englishCandidatesEnabled)
        XCTAssertTrue(afterReset.emojiCandidatesEnabled)
    }

    // MARK: - 候选窗拼音行的迁移与读写隔离

    func testCandidateLayoutPinyinUsesTemporaryConfigStore() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-settings-e2e-pinyin")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        // 迁移前提：config 存在但从未落过 `showPinyinInCandidates` 字段
        // （完整 `save` 会写出该键，无法模拟旧版本留下的文件）。
        try Data(#"{"version":1}"#.utf8)
            .write(to: ConfigTestSupport.configURL(in: directory), options: .atomic)
        XCTAssertFalse(store.hasStoredValue(forKey: CandidateLayoutPreferences.showPinyinConfigKey))

        // 旧键只存在于隔离 suite：迁移必须读它，而不是生产 `.standard`。
        defaults.set(true, forKey: CandidateLayoutPreferences.showPinyinKey)

        let migrated = CandidateLayoutPreferences(defaults: defaults, configStore: store)
        XCTAssertTrue(migrated.showPinyinInPanel)
        XCTAssertTrue(try store.load().showPinyinInCandidates)
        XCTAssertNil(defaults.object(forKey: CandidateLayoutPreferences.showPinyinKey),
                     "迁移成功后必须删除旧键")

        // 写入走注入 store，且不改动同一文件里的其它设置。
        CandidateLayoutPreferences.setShowPinyinInPanel(false, configStore: store)
        XCTAssertFalse(try store.load().showPinyinInCandidates)

        // 读路径以 config.json 为准：换一个空 suite 也读到 false。
        let emptySuiteName = "SettingsEndToEndTests.empty.\(UUID().uuidString)"
        let emptyDefaults = try XCTUnwrap(UserDefaults(suiteName: emptySuiteName))
        defer { emptyDefaults.removePersistentDomain(forName: emptySuiteName) }
        XCTAssertFalse(CandidateLayoutPreferences(defaults: emptyDefaults, configStore: store).showPinyinInPanel)

        // 再次写入 true 后，方案/简拼等既有字段保持不被覆盖。
        var applied = try store.load()
        applied.inputScheme = "xiaohe"
        applied.jianpinEnabled = false
        try store.save(applied)

        CandidateLayoutPreferences.setShowPinyinInPanel(true, configStore: store)
        let final = try store.load()
        XCTAssertTrue(final.showPinyinInCandidates)
        XCTAssertEqual(final.inputScheme, "xiaohe")
        XCTAssertFalse(final.jianpinEnabled)
        XCTAssertTrue(CandidateLayoutPreferences(defaults: emptyDefaults, configStore: store).showPinyinInPanel)
    }

    // MARK: - Harness

    private func makeController(
        store: LingxiConfigurationStore,
        backend: EndToEndBackend
    ) -> (InputController, EndToEndClient) {
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                               scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let client = EndToEndClient()
        let isolatedDefaults = defaults!
        let panel = CandidatePanelController(
            preferences: CandidateLayoutPreferences(defaults: isolatedDefaults, configStore: store),
            readPreferences: { CandidateLayoutPreferences(defaults: isolatedDefaults, configStore: store) },
            presentation: .offscreen
        )
        let controller = InputController(
            bridge: bridge,
            panel: panel,
            client: client,
            configStore: store
        )
        // 仅测试用：第一个设置 setter 被调用时反读 controller 的运行镜像（`config`）。
        // `weak` 捕获避免 backend↔controller 相互持有；backend 由本用例独占，不进生产代码。
        // 调用点位于 `applySettings`（`@MainActor`）内的同步 setter，故沿用本仓库既有的
        // `MainActor.assumeIsolated` idiom 读取主 actor 隔离的 `config`。
        backend.runtimeMirrorObserver = { [weak controller] in
            MainActor.assumeIsolated { controller?.config }
        }
        return (controller, client)
    }
}

// MARK: - Backend

/// 只记录设置 setter 的最小 HostBackend；不支持帧查询（与 Task 8 夹具语义一致）。
private final class EndToEndBackend: HostBackend {
    enum Call: Equatable {
        case scheme(UInt32)
        case jianpin(Bool)
    }

    private(set) var calls: [Call] = []
    private(set) var reloadConfigs: [HostConfig] = []
    /// 第一个设置 setter 被调用时的磁盘快照；用于验证「先落盘、后下发」。
    private(set) var configAtFirstSetter: LingxiConfiguration?
    /// 仅测试用：第一个 setter 时读取 controller 运行镜像（`config`）的观察者；装配方注入。
    var runtimeMirrorObserver: (() -> LingxiConfiguration?)?
    /// 第一个 setter 被调用时的运行镜像快照；`nil` 表示未注入观察者或 controller 已释放。
    private(set) var runtimeMirrorAtFirstSetter: LingxiConfiguration?
    private var hasObservedFirstSetter = false
    private let store: LingxiConfigurationStore

    init(store: LingxiConfigurationStore) {
        self.store = store
    }

    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        observe()
        calls.append(.scheme(scheme))
        return frame()
    }

    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        observe()
        calls.append(.jianpin(enabled))
        return frame()
    }

    private func observe() {
        guard !hasObservedFirstSetter else { return }
        hasObservedFirstSetter = true
        configAtFirstSetter = try? store.load()
        runtimeMirrorAtFirstSetter = runtimeMirrorObserver?()
    }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot {
        reloadConfigs.append(config)
        return frame()
    }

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

    private func frame() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [],
                      windowStart: 0, highlight: 0, commit: nil, hasMore: false,
                      truncated: false, persistHint: 0, error: nil)
    }
}

// MARK: - Client

private final class EndToEndClient: NSObject, IMKTextInput {
    private(set) var insertedTexts: [String] = []

    func insertText(_ string: Any!, replacementRange: NSRange) {
        if let text = string as? String { insertedTexts.append(text) }
    }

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
    func bundleIdentifier() -> String! { "com.lingxi.test.settings-e2e" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "settings-e2e-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
