// CloudL2TestSupport.swift
//
// 云端 L2 Task 3 集成夹具：真实 InputController + 真实 TrackBCoordinator + 真实 Rust AI 桥接
// + 生产 `makePredictionStack`（真实 gate / transport / CloudProvider）。网络只经 URLProtocol 桩，
// 凭据存储只是内存替身；不读取、不打印真实 key，不联网。

import AIHostBridge
import AIProvider
import AppKit
import CandidatePanelController
import CloudAI
import Foundation
@testable import HostSupport
@testable import InputController
import InputMethodKit
import RustHostBridge
@testable import RustHostBridgeFFI
import XCTest

/// 进程内 URLProtocol 桩：记录每个物理请求、`stopLoading` 次数；不出设备。
final class cloudHostStubProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded {
        var url: String
        var authorization: String?
        var timeout: TimeInterval
    }

    enum Behavior {
        case respond(status: Int, body: Data = Data("{}".utf8))
        case hang
        case sentence(terminal: Bool, staleAnchor: Bool = false)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var behaviorStorage: Behavior = .respond(status: 500)
    nonisolated(unsafe) private static var recordedStorage: [Recorded] = []
    nonisolated(unsafe) private static var stoppedStorage = 0

    static var recorded: [Recorded] { lock.withLock { recordedStorage } }
    static var stoppedCount: Int { lock.withLock { stoppedStorage } }

    static func reset(_ behavior: Behavior) {
        lock.withLock {
            recordedStorage = []
            stoppedStorage = 0
            behaviorStorage = behavior
        }
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let behavior = Self.lock.withLock { () -> Behavior in
            Self.recordedStorage.append(Recorded(url: request.url?.absoluteString ?? "",
                                                 authorization: request.value(forHTTPHeaderField: "Authorization"),
                                                 timeout: request.timeoutInterval))
            return Self.behaviorStorage
        }
        switch behavior {
        case .respond(let status, let body):
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: [:]) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .hang:
            break
        case let .sentence(terminal, staleAnchor):
            let body: Data? = request.httpBody ?? {
                guard let stream = request.httpBodyStream else { return nil }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    data.append(buffer, count: count)
                }
                return data
            }()
            guard let body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let messages = json["messages"] as? [[String: Any]],
                  let content = messages.last?["content"] as? String,
                  let data = content.data(using: .utf8),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var anchor = payload["context_anchor"] as? [String: Any] else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                return
            }
            if staleAnchor { anchor["revision"] = UInt64.max }
            let candidate: [String: Any] = ["text": "她发的信息",
                "typed_syllables": ["ta", "fa", "de"],
                "normalized_syllables": ["ta", "fa", "de", "xin", "xi"],
                "source_span": ["start": 0, "end": 9], "completion_span": ["start": 9, "end": 15],
                "context_anchor": anchor, "terminal": terminal]
            let inner: [String: Any] = ["schema_version": 1, "words": [], "associations": [], "sentence_candidate": candidate]
            guard let encoded = try? JSONSerialization.data(withJSONObject: inner),
                  let content = String(data: encoded, encoding: .utf8),
                  let responseBody = try? JSONSerialization.data(withJSONObject: ["choices": [[
                    "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": content]
                  ]]]),
                  let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: responseBody)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        Self.lock.withLock { Self.stoppedStorage += 1 }
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [cloudHostStubProtocol.self]
        return configuration
    }
}

/// 内存偏好替身：`CloudSettingsPersisting` 的测试实现。可注入各类写失败。
/// 共享底层 `CloudAISettingsStore` 以保证 provider 读到最新值。
final class MemoryCloudPersistence: CloudSettingsPersisting, @unchecked Sendable {
    private let store: CloudAISettingsStore
    var failSettingsWrite = false
    private(set) var settingsWrites = 0

    init(store: CloudAISettingsStore) { self.store = store }

    var settings: CloudAISettings { store.load() }

    func loadSettings() -> CloudAISettings { store.load() }
    func saveSettings(_ settings: CloudAISettings) throws {
        if failSettingsWrite { throw CloudAIConfigurationError.invalidEndpoint }
        try store.save(settings)
        settingsWrites += 1
    }
}

/// 转发到真实 Rust 桥接并记录 `process` 事件（用于计数 ConfigChangedV2）。
final class RecordingRealBridge: AIHostBridgeProtocol {
    let inner: RustAIHostBridge
    private(set) var events: [AIEvent] = []
    private(set) var batches: [OwnedAIBatch] = []
    var onConfigChanged: (() throws -> Void)?
    var failDeliveryCopy = false
    var manualIdentity: AIIdentity?
    private(set) var manualActions: [UInt32] = []
    private(set) var l2Deliveries = 0
    private(set) var l2ValidationNanoseconds: [UInt64] = []
    private(set) var l2DeliveryErrors: [String] = []

    init(_ inner: RustAIHostBridge) { self.inner = inner }

    var configChangedV2Count: Int {
        events.filter { if case .configChangedV2 = $0 { return true } else { return false } }.count
    }
    var lastConfigV2: L2ConfigV2? {
        events.reversed().lazy.compactMap { event -> L2ConfigV2? in
            if case let .configChangedV2(_, config) = event { return config }
            return nil
        }.first
    }

    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        events.append(event)
        if case .configChangedV2 = event { try onConfigChanged?() }
        let batch = try inner.process(event, now_ms: now_ms)
        batches.append(batch)
        return batch
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        try inner.deliver(result, now_ms: now_ms)
    }
    func l2Timer(owner: AIRequestStamp, generation: UInt64, deadline: UInt64, now_ms: UInt64) throws -> OwnedAIBatch {
        let batch = try inner.l2Timer(owner: owner, generation: generation, deadline: deadline, now_ms: now_ms)
        batches.append(batch)
        return batch
    }
    func manualL2(_ identity: AIIdentity, now_ms: UInt64) throws -> (action: UInt32, batch: OwnedAIBatch) {
        let result = try inner.manualL2(identity, now_ms: now_ms)
        manualIdentity = identity
        manualActions.append(result.action)
        batches.append(result.batch)
        return result
    }

    func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch {
        l2Deliveries += 1
        do {
            let start = DispatchTime.now().uptimeNanoseconds
            let batch = try inner.deliverL2(result, now_ms: now_ms)
            if failDeliveryCopy { _ = try RustFFIBackend.copyDeliveryBatch(status: 0, nil) }
            l2ValidationNanoseconds.append(DispatchTime.now().uptimeNanoseconds - start)
            batches.append(batch)
            return batch
        } catch {
            l2DeliveryErrors.append(String(describing: error))
            throw error
        }
    }
    func snapshot() throws -> OwnedAIBatch { try inner.snapshot() }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult { try inner.install(prepared) }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        try inner.acceptContinuation(ready, stamp: stamp)
    }
    func previewDisplay(_ prepared: OwnedPreparedOrderV2, firstPageCount: UInt32, geometryRevision: UInt64,
                        includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        try inner.previewDisplay(prepared, firstPageCount: firstPageCount, geometryRevision: geometryRevision,
                                 includeCorrections: includeCorrections)
    }
    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        try inner.finalizeDisplay(preview)
    }
    func navigateDisplay(stamp: AIRequestStamp, start: UInt32, highlight: UInt32, stableID: UInt64,
                         kind: AINavKind) throws -> OwnedDisplayNavigationV2 {
        try inner.navigateDisplay(stamp: stamp, start: start, highlight: highlight, stableID: stableID, kind: kind)
    }
    @discardableResult
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64, geometryRevision: UInt64,
                                stableID: UInt64) throws -> FrameSnapshot {
        try inner.selectDisplayCandidate(stamp: stamp, displayRevision: displayRevision,
                                         geometryRevision: geometryRevision, stableID: stableID)
    }
}

/// 最小 IMK 客户端：模拟一段文档与插入点，供上屏回读核实（`selectedRange` + `attributedSubstring`）。
/// marked text 不进文档（只记录）；可注入“不报告插入点”“丢弃写入”两类真实应用行为。
final class cloudClient: NSObject, IMKTextInput {
    var insertions: [String] = []
    private(set) var document = ""
    private(set) var caret = 0
    /// false：`selectedRange()` 返回 NSNotFound（应用不支持查询插入点）。
    var reportsSelection = true
    var selectionOverride: NSRange?
    /// true：应用接收 insertText 但文档未变化（写入失败）。
    var dropsInsertions = false
    func insertText(_ string: Any!, replacementRange: NSRange) {
        let text = string as? String ?? ""
        insertions.append(text)
        guard !dropsInsertions else { return }
        let ns = NSMutableString(string: document)
        ns.insert(text, at: caret)
        document = ns as String
        caret += (text as NSString).length
    }
    private(set) var markedText = ""
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
    }
    func selectedRange() -> NSRange {
        guard reportsSelection else { return NSRange(location: NSNotFound, length: 0) }
        return selectionOverride ?? NSRange(location: caret, length: 0)
    }
    var markedRangeOverride: NSRange?
    func markedRange() -> NSRange { markedRangeOverride ?? NSRange(location: NSNotFound, length: 0) }
    func deleteDocumentRange(_ range: NSRange) {
        let text = NSMutableString(string: document)
        text.deleteCharacters(in: range)
        document = text as String
        caret = range.location
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        let ns = document as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return nil }
        return NSAttributedString(string: ns.substring(with: range))
    }
    func length() -> Int { (document as NSString).length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 100, y: 100, width: 1, height: 20); return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.cloud" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "cloud-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

enum CloudL2Fixtures {
    static let key = "sk-cloud-test-fixture"
    static let consent = L2Consent(origin: CloudL2ConsentPolicy.origin, policyRevision: 3,
                                   fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
    /// 旧版（Task 6）granted 记录：origin/scope 均非 cloud。
    static let legacyConsent = L2Consent(origin: "com.lingxi.inputmethod.preferences", policyRevision: 2,
                                         fieldScope: "composition.preedit,composition.candidates", granted: true)
    // Task 5 (plan 2026-10-18)：L2Settings 字段重命名。
    // 旧 `cloud` 语义（cloud with reauth）= 新 `aiMasterEnabled + l2Enabled + provider=.cloud`，
    // 旧 provider 迁移只保留统一 cloud 语义。
    static let cloud = L2Settings(
        aiMasterEnabled: true, l2Enabled: true,
        provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1,
    )
    static let local = L2Settings(
        aiMasterEnabled: true, l2Enabled: true,
        provider: .local, l2AssociationEnabled: false, l2ReplacementSlots: 1
    )
    static let aiOff = L2Settings(
        aiMasterEnabled: false, l2Enabled: false,
        provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1
    )
}

/// 独立 L2 接缝替身，不把新请求转换成旧 Rank/Continuation。
final class cloudLocalL2Spy: AIL2LanguageModelProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AIL2Request] = []
    private var pending: CheckedContinuation<Void, Never>?
    private var promote = false
    func promoteHao() { lock.withLock { promote = true } }
    private var hold = false
    func holdExactCandidate() { lock.withLock { hold = true } }
    var isHoldingCandidate: Bool { lock.withLock { pending != nil } }
    func releaseCandidate() {
        lock.withLock { hold = false; pending?.resume(); pending = nil }
    }
    var requests: [AIL2Request] { lock.withLock { recorded } }
    func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        let delayed = lock.withLock { recorded.append(request); return hold }
        if delayed {
            await withCheckedContinuation { continuation in
                lock.withLock { if hold { pending = continuation } else { continuation.resume() } }
            }
            try Task.checkCancellation()
        }
        if lock.withLock({ promote }) {
            return promotion(for: request)
        }
        if delayed {
            return .init(stamp: request.stamp, words: [.init(text: "施害者", normalized_syllables: ["shi", "hai", "zhe"])], associations: [])
        }
        return .init(stamp: request.stamp, words: [], associations: [])
    }
    func promotion(for request: AIL2Request) -> AIL2ProviderRawResult {
        return .init(stamp: request.stamp, words: [.init(text: "浩浩浩",
            normalized_syllables: ["hao", "hao", "hao"], confidence: 0.01)], associations: [],
            decision: .init(action: .promote, target: "浩浩浩", pinyin: "hao hao hao",
                            contextQuote: "", modelConfidence: 0.01))
    }
    private var cancelled: [UInt64] = []
    var cancelledIDs: [UInt64] { lock.withLock { cancelled } }
    func cancel(request_id: UInt64) async { lock.withLock { cancelled.append(request_id) } }
    func cancelAll() async {}
}

/// 生产栈端到端夹具。
@MainActor
final class CloudL2HostHarness {
    let host: RustHostBridge
    let bridge: RecordingRealBridge
    let clock = TestClock()
    let timers = ManualTimers()
    let local = RoutingSpyProvider(kind: .local)
    let localL2 = cloudLocalL2Spy()
    let persistence: MemoryCloudPersistence
    let stack: PredictionStack
    let controller: InputController
    let client = cloudClient()
    let panel: CandidatePanelController
    let store: L2SettingsStore
    let learningDirectory: URL
    var coordinator: TrackBCoordinator { stack.coordinator }
    var gate: CloudGatekeeper { stack.gate }

    init(test: XCTestCase? = nil, settings: L2Settings, consent: L2Consent?, key: String? = CloudL2Fixtures.key,
         secure: Bool = false, behavior: cloudHostStubProtocol.Behavior = .respond(status: 500),
         seed: Bool = true, useProductionScorer: Bool = false, liveSettings: CloudAISettings? = nil, dictionaryPath: String? = nil,
         personalExpressions: String? = nil, sessionConfiguration: URLSessionConfiguration? = nil,
         selectionThreshold: Int = LingxiConfiguration.defaultSelectionThreshold,
         scheme: UInt32 = HostConfig.schemeQuanpin,
         previousScheme: UInt32? = nil,
         existingStore: LingxiConfigurationStore? = nil,
         beforeWrite: (@Sendable (LingxiConfiguration) throws -> Void)? = nil,
         panel: CandidatePanelController = CandidatePanelController(presentation: .offscreen),
         secureInputProvider: @escaping @Sendable () -> Bool = { false }) throws {
        self.panel = panel
        cloudHostStubProtocol.reset(behavior)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-cloud-\(UUID().uuidString)")
        let learn = temp.appendingPathComponent("learn")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        learningDirectory = learn
        if let personalExpressions {
            try personalExpressions.write(to: learn.appendingPathComponent("expressions-v1.tsv"), atomically: true, encoding: .utf8)
        }
        test?.addTeardownBlock { try? FileManager.default.removeItem(at: temp) }
        let config = HostConfig(dictPath: dictionaryPath ?? root.appendingPathComponent("core/assets/sample/sample.tsv").path,
                                learnDir: learn.path, pageSize: 45, scheme: scheme)
        // A dictionary replacement can leave the controller on the previous scheme until the next key.
        var previous = config
        previous.scheme = previousScheme ?? scheme
        host = RustHostBridge(config: previous, queue: HostExecutionContext.shared.queue,
                              backend: try RustFFIBackend(config: config,
                                englishPath: temp.appendingPathComponent("none-en").path,
                                emojiPath: temp.appendingPathComponent("none-emoji").path))
        let configStore = existingStore ?? LingxiConfigurationStore(fileURL: temp.appendingPathComponent("config.json"), beforeWrite: beforeWrite)
        var configuration = LingxiConfiguration.default
        configuration.selectionThreshold = selectionThreshold
        if existingStore == nil { try configStore.save(configuration) }
        // The harness types directly through the host, bypassing controller key admission.
        try host.setSelectionThreshold(UInt32(selectionThreshold))
        controller = InputController(bridge: host, panel: panel, client: client, configStore: configStore,
                                     secureInputProvider: secureInputProvider)
        let epoch = controller.navigation!.handleIdentity
        let clock = self.clock
        bridge = RecordingRealBridge(RustAIHostBridge(host: host, handleEpoch: epoch, clock: { clock.now }))
        // 隔离 config.json + 隔离凭据存储（不读写生产配置 / 生产 credential store）。
        let settingsStore = CloudAISettingsStore(configStore: configStore)
        let initialSettings = liveSettings ?? CloudAISettings(
            endpoint: "https://api.deepseek.com",
            model: "test-model",
            apiKey: key ?? ""
        )
        if existingStore == nil { try settingsStore.save(initialSettings) }
        persistence = MemoryCloudPersistence(store: settingsStore)
        stack = InputController.makePredictionStack(ai: bridge, handleEpoch: epoch, local: local,
            settingsStore: settingsStore,
            sessionConfiguration: sessionConfiguration ?? (liveSettings == nil ? cloudHostStubProtocol.sessionConfiguration() : .ephemeral),
            timers: timers,
            clock: { clock.now }, localL2: useProductionScorer ? nil : localL2)
        store = L2SettingsStore(configStore: configStore)
        if existingStore == nil {
            try store.save(settings)
            if let consent { try store.saveConsent(consent) }
        }
        controller.replaceL2SettingsStore(store)
        controller.replaceCloudSettingsPersistence(persistence)
        controller.attachTrackBForTesting(stack.coordinator, clientToken: 3)
        controller.cloudGate = stack.gate
        activate(secure: secure)
        if seed { try seedOwnContext() }
        baselineInsertions = client.insertions.count
    }

    /// 上屏前已存在的 L1 上屏条数（`seedOwnContext` 产生）。
    private(set) var baselineInsertions = 0

    /// 经真实 L1 提交与回读建立自有上下文；不额外注入伪造 proof。
    func seedOwnContext() throws {
        type("ni ")
        guard bridge.events.contains(where: {
            if case .l1Commit(_, .ownCommit, .success, _, .some) = $0 { return true }
            return false
        }) else {
            throw NSError(domain: "CloudL2HostHarness", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "夹具未能经生产回读建立 own-commit proof；安全输入必须拒绝此 proof。"
            ])
        }
    }

    func activate(secure: Bool = false) {
        let controller = self.controller
        let activation = controller.hostContext.sync { controller.currentActivation }
        controller.activatePrediction(session: 1, activation: max(activation, 1), clientToken: 3, secure: secure)
    }

    /// 经真实 `InputController.handle` 键入（L1 → notifyTrackB → Rust keyInput）。
    func type(_ keys: String) {
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6,
            "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
            "r": 15, "y": 16, "t": 17, "u": 32, "i": 34, "o": 31, "p": 35,
            "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
            " ": 49, "\u{1b}": 53, "\u{f72d}": 121
        ]
        for character in keys {
            clock.now += 1
            let text = String(character)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: codes[character] ?? 0)!
            _ = controller.handle(event, client: client)
        }
    }

    /// 推进到 debounce 到期并触发 wake（同步：Rust 发 request effect → admit → 派发 Task）。
    /// 云端 L2 防抖 150 ms，本地 100 ms。推进量须覆盖两者。
    func wake() {
        clock.now += 350
        timers.fireAll()
    }

    /// 让出 MainActor 直到条件成立（上限约 3s）；只等待桩/派发的异步落地，不依赖真实网络。
    @discardableResult
    func settle(timeout: Int = 300, until condition: () -> Bool) async -> Bool {
        for _ in 0..<timeout where !condition() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    /// 给已派发的 Task 一段固定时间（用于断言“没有发生”）。
    func quiesce() async {
        await settle(timeout: 30) { false }
        await stack.dispatcher.drain()
    }
}
