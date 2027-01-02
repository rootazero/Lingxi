import Foundation
import LingxiAIShared
import LingxiIOSAI
import LingxiIOSLayout
@testable import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import Synchronization
import UIKit

private final class ConfigurationReads: Sendable {
    private let reads = Mutex(0)
    var count: Int { reads.withLock { $0 } }
    func read(_ file: FileHandle) throws -> Data {
        reads.withLock { $0 += 1 }
        return try file.readToEnd() ?? Data()
    }
}

@MainActor private final class OfflineLocal: IOSAILocalBackend {
    var availability: IOSAIAvailability = .available
    var response = #"{"schema_version":1,"words":[{"text":"浩浩浩浩","pinyin":"hao hao hao hao","type":"exact","confidence":0.01}]}"#
    var calls = 0
    var suspended = false
    var continuations: [CheckedContinuation<String, any Error>] = []
    func respond(instructions: String, prompt: String, maximumResponseTokens: Int) async throws(IOSAIProviderError) -> String {
        calls += 1
        if suspended {
            do { return try await withCheckedThrowingContinuation { continuations.append($0) } }
            catch { throw .localFailure }
        }
        return response
    }
    func release() { let pending = continuations; continuations = []; for item in pending { item.resume(returning: response) } }
}

private let reviewedPromotionResponse = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.01}],"decision":{"action":"promote","target":"好好好好","pinyin":"hao hao hao hao","context_quote":"","model_confidence":0.01}}"#

@MainActor private final class OfflineCloudOperation: IOSAICloudOperation {
    let response: Data
    var starts = 0
    var suspended = false
    var pending: CheckedContinuation<Data, Never>?
    private let cancellationCount = Mutex(0)
    var cancellations: Int { cancellationCount.withLock { $0 } }
    init(response: Data) { self.response = response }
    func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError) { starts += 1 }
    func value() async throws(IOSAIProviderError) -> Data {
        if suspended { return await withCheckedContinuation { pending = $0 } }
        return response
    }
    func release() { let continuation = pending; pending = nil; continuation?.resume(returning: response) }
    nonisolated func cancel() { cancellationCount.withLock { $0 += 1 } }
}

@MainActor private final class NeverCloud: IOSAICloudTransport {
    var prepares = 0
    var response: String?
    var operations: [OfflineCloudOperation] = []
    var suspendPreparation = false
    var suspendResponse = false
    var preparation: CheckedContinuation<Void, Never>?
    var starts: Int { operations.reduce(0) { $0 + $1.starts } }
    func releasePreparation() { let continuation = preparation; preparation = nil; continuation?.resume() }
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        prepares += 1
        if suspendPreparation { await withCheckedContinuation { preparation = $0 } }
        guard let response else { throw .transportFailure }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": response]]]])
            let operation = OfflineCloudOperation(response: data)
            operation.suspended = suspendResponse
            operations.append(operation)
            return operation
        } catch { throw .invalidResponse }
    }
}

/// Optionally fail restoration; every request, projection, frame and selection is real native work.
@MainActor private final class RecordingEngine: IOSRustPromotionEngine {
    let native: RustFFIEngine
    var events: [IOSInputEvent] = []
    var sentTimes: [UInt64] = []
    var restores = 0
    var spaceIntent: IOSSelectionIntent?
    var confirmationFailure: IOSHostError?
    var restored: IOSFrame?
    let failRestoration: Bool
    init(_ native: RustFFIEngine, failRestoration: Bool) {
        self.native = native
        self.failRestoration = failRestoration
    }
    func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError) {
        if let confirmationFailure { throw confirmationFailure }
        try native.finishSelection(token: token, accepted: accepted)
    }
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        events.append(event)
        if case .space = event { spaceIntent = selectionIntent }
        let frame = try native.process(event, selectionIntent: selectionIntent)
        sentTimes.append(native.lastEventMs)
        return frame
    }
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame { try native.setScheme(scheme) }
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? { try native.maintain(nowMs: nowMs) }
    func persist() throws(IOSHostError) { try native.persist() }
    func destroy() { native.destroy() }
    func manualL2(_ identity: IOSAIIdentity, nowMs: UInt64) throws(IOSHostError) -> (action: UInt32, batch: IOSAIBatch) {
        try native.manualL2(identity, nowMs: nowMs)
    }
    func processAI(_ event: IOSAIEvent) throws(IOSHostError) -> IOSAIBatch { try native.processAI(event) }
    func deliverAI(_ result: IOSAIResult, nowMs: UInt64) throws(IOSHostError) -> IOSAIBatch { try native.deliverAI(result, nowMs: nowMs) }
    func aiSnapshot() throws(IOSHostError) -> IOSAIBatch { try native.aiSnapshot() }
    func setFirstRowCount(_ count: UInt32, generation: UInt64) throws(IOSHostError) { try native.setFirstRowCount(count, generation: generation) }
    func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        try native.selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: selectionIntent)
    }
    func promotionReadiness(generation: UInt64) throws(IOSHostError) -> L2PromotionReadiness { try native.promotionReadiness(generation: generation) }
    func promotionSnapshot(generation: UInt64) throws(IOSHostError) -> L2PromotionSnapshot { try native.promotionSnapshot(generation: generation) }
    func applyPromotion(generation: UInt64, displayRevision: UInt64, stableID: UInt64) throws(IOSHostError) -> IOSFrame {
        try native.applyPromotion(generation: generation, displayRevision: displayRevision, stableID: stableID)
    }
    func selectPromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                               selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        try native.selectPromotionTarget(generation: generation, displayRevision: displayRevision, stableID: stableID, selectionIntent: selectionIntent)
    }
    func restoreL1View(generation: UInt64, nowMs: UInt64) throws(IOSHostError) -> IOSFrame {
        restores += 1
        if failRestoration { throw .invalidFrame("injected restoration failure") }
        let frame = try native.restoreL1View(generation: generation, nowMs: nowMs)
        sentTimes.append(native.lastEventMs)
        restored = frame
        return frame
    }
}

@MainActor private final class AIKeyboardController: LingxiKeyboardViewController {
    let host = UIKitProxyHost()
    var access = false
    override var textDocumentProxy: any UITextDocumentProxy { host }
    override var hasFullAccess: Bool { access }
    var fixtureTraits = keyboardTraits()
    // Hostless tests inject the same supported viewport on synchronous AND async refreshes.
    override func renderKeyboard(traits: KeyboardTraits) { super.renderKeyboard(traits: fixtureTraits) }
}

@MainActor private final class AIRig {
    let controller = AIKeyboardController()
    let local = OfflineLocal()
    let cloud = NeverCloud()
    let timer = ManualRepeatScheduler()
    var now: UInt64 = 100
    var clockStep: UInt64 = 0
    var credentials = 0
    var creations = 0
    var native: RustFFIEngine?
    var restorationEngine: RecordingEngine?
    let directory: URL
    let configurationReads = ConfigurationReads()
    init(changes: [String: Any] = [:], failRestoration: Bool = false, record: Bool = false, fallback: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values: [String: Any] = ["schemaVersion": IOSConfiguration.currentSchemaVersion,
                                    "inputMethod": "quanpin", "keyboardLayout": "qwerty26",
                                    "provider": "local", "ai_master_enabled": true, "l2_enabled": true,
                                    "behavior_revision": 19, "page_size": 9]
        values.merge(changes) { _, new in new }
        let config = try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: values))
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(config)
        let reads = configurationReads
        let shared = fallback ? directory.appendingPathComponent("blocked-shared") : directory
        if fallback {
            try FileManager.default.createDirectory(at: shared.appendingPathComponent("config.json"), withIntermediateDirectories: true)
        }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: shared,
            localDirectoryURL: fallback ? directory : nil, readConfigurationData: { try reads.read($0) })
        let path = try testConfiguration().dictionaryPath
        let paths = try IOSResourcePaths(dictionaryPath: path, learningDirectoryPath: directory.path)
        controller.resourcePaths = { paths }
        controller.engineFactory = { [unowned self] config throws(IOSHostError) in
            self.creations += 1
            let engine = try RustFFIEngine(configuration: config)
            self.native = engine
            if failRestoration || record {
                let wrapped = RecordingEngine(engine, failRestoration: failRestoration)
                self.restorationEngine = wrapped
                return wrapped
            }
            return engine
        }
        controller.monotonicMilliseconds = { [unowned self] in
            self.now += self.clockStep
            return self.now
        }
        controller.aiScheduler = { [unowned self] delay, action in self.timer.schedule(delay, action) }
        controller.aiRuntimeFactory = { [unowned self] clock, live in
            IOSAIProviderRuntime(clock: clock, transport: self.cloud, localBackend: self.local, liveContext: live,
                credential: { [unowned self] config in self.credentials += 1; return config.cloudApiKey })
        }
        controller.loadViewIfNeeded()
        #expect(controller.textDocumentProxy.isSecureTextEntry == false)
        #expect(controller.textDocumentProxy.keyboardType == .default)
    }
    func close() {
        local.release(); cloud.releasePreparation(); cloud.operations.forEach { $0.release() }
        controller.viewWillDisappear(false)
        try? FileManager.default.removeItem(at: directory)
    }
    func persistedLearningCounts() throws -> String? {
        let manifest = directory.appendingPathComponent("learning-current")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        let lines = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
        let generation = try #require(lines.first { $0.hasPrefix("generation=") }
            .flatMap { UInt64($0.dropFirst("generation=".count)) })
        return try String(contentsOf: directory.appendingPathComponent("learning-generation-\(generation)/counts.tsv"), encoding: .utf8)
    }
    var session: KeyboardSession { controller.session! }
    var router: KeyboardInteractionRouter { controller.interactionRouter! }
    var root: KeyboardRootView { controller.rootView! }
    func render() { controller.renderKeyboard(traits: keyboardTraits()) }
    func type(_ keys: String = "haohaohaohao") {
        for key in keys { now += 1; router.activate(.key(.input(String(key)))) }
        render()
    }
    func wake() throws {
        now = try #require(session.aiCoordinator?.nextDeadlineMs,
            "owner=\(String(describing: session.aiCoordinator?.lastError)), host=\(String(describing: session.ai?.lastError)), live=\(String(describing: session.aiCoordinator?.providerContext))")
        while timer.entries.first?.cancelled == true { timer.fire() }
        timer.fire()
    }
    func publish() async throws {
        for _ in 0..<4 {
            if session.aiCoordinator?.publication != nil { break }
            if session.aiCoordinator?.nextDeadlineMs != nil { try wake() }
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(session.aiCoordinator?.publication != nil,
            "calls=\(local.calls), owner=\(String(describing: session.aiCoordinator?.lastError)), host=\(String(describing: session.ai?.lastError)), wakes=\(String(describing: session.aiCoordinator?.nextDeadlineMs)), provider=\(String(describing: session.aiCoordinator?.providerContext)), config=\(controller.effectiveConfiguration.aiMasterEnabled)/\(controller.effectiveConfiguration.l2Enabled)")
        render()
    }
    func revokeCloudConfiguration(readFailure: Bool) throws {
        if readFailure { try Data("invalid config".utf8).write(to: directory.appendingPathComponent("config.json")) }
        else {
            let current = try controller.configurationStore.load()
            try controller.configurationStore.save(current.withBehaviorRevision(current.behaviorRevision + 1))
        }
    }
    func changeConfigurationFile(_ change: String) throws {
        let url = directory.appendingPathComponent("config.json")
        switch change {
        case "replaceSameRevision": try Data(contentsOf: url).write(to: url, options: .atomic)
        case "sameSizeInplace":
            let original = try Data(contentsOf: url)
            let replacement = Data(String(decoding: original, as: UTF8.self)
                .replacingOccurrences(of: "dummy-not-secret", with: "other-not-secret").utf8)
            #expect(original.count == replacement.count && original != replacement)
            let writer = try FileHandle(forWritingTo: url)
            try writer.write(contentsOf: replacement); try writer.close()
        case "missing": try FileManager.default.removeItem(at: url)
        case "unreadable": try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        default: try revokeCloudConfiguration(readFailure: change == "readFailure")
        }
    }
    func supplementCell() throws -> CandidateStripLayout.Cell {
        if session.aiCoordinator?.publication?.tokenIDs.isEmpty == false {
            session.aiCoordinator?.manualLookup()
            render()
        }
        // Native order keeps every L1 entry. Scroll rather than hiding originals.
        router.scroll(by: 10000); render()
        return try #require(root.keyboardLayout?.candidateStrip.cells.first {
            if case .l2 = $0.candidate.target { return $0.hitFrame.width > 0 }
            return false
        })
    }
}

@MainActor struct KeyboardAIIntegrationTests {
    @Test(arguments: [320, 390])
    func schemeMenuShowsFullNames(_ width: Int) throws {
        let (menu, elements) = try renderSchemeMenu(width, category: .large, name: "scheme")
        let label = IOSInputScheme.abc.displayName
        let abc = try #require(elements.first { $0.accessibilityLabel == label })
        let available = abc.accessibilityFrameInContainerSpace.width - 4
        let font = menu.optionFont(for: label, width: available, height: abc.accessibilityFrameInContainerSpace.height)
        #expect((label as NSString).size(withAttributes: [.font: font]).width <= available)
        if width == 390 { #expect(font.pointSize == 15) }
    }

    @Test(arguments: [320, 390])
    func schemeMenuFitsLargestAccessibilitySize(_ width: Int) throws {
        let (menu, elements) = try renderSchemeMenu(width, category: .accessibilityExtraExtraExtraLarge, name: "scheme-ax")
        for element in elements {
            let label = try #require(element.accessibilityLabel)
            let frame = element.accessibilityFrameInContainerSpace
            let available = frame.width - 4
            let font = menu.optionFont(for: label, width: available, height: frame.height)
            let size = (label as NSString).size(withAttributes: [.font: font])
            #expect(size.width <= available, "\(label)")
            #expect(size.height <= frame.height, "\(label)")
            #expect(font.lineHeight <= frame.height, "\(label)")
        }
    }

    private func renderSchemeMenu(_ width: Int, category: UIContentSizeCategory, name: String) throws
        -> (KeyboardSchemeMenu, [UIAccessibilityElement]) {
        let menu = KeyboardSchemeMenu(frame: CGRect(x: 0, y: 0, width: width, height: 300)) { _ in true }
        menu.traitOverrides.userInterfaceStyle = .light
        menu.traitOverrides.preferredContentSizeCategory = category
        menu.updateTraitsIfNeeded()
        #expect(menu.traitCollection.preferredContentSizeCategory == category)
        menu.setNeedsLayout()
        menu.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: menu.bounds.size).image { context in
            menu.layer.displayIfNeeded()
            menu.layer.render(in: context.cgContext)
        }
        Attachment.record(try #require(image.pngData()), named: "\(name)-\(width).png")
        let elements = try #require(menu.accessibilityElements as? [UIAccessibilityElement])
        #expect(elements.map(\.accessibilityLabel) == menu.labels)
        return (menu, elements)
    }

    @Test func lookupFitsNarrowKeyboard() throws {
        let rig = try AIRig()
        defer { rig.close() }
        rig.type()
        let root = rig.root
        root.removeFromSuperview()
        root.onTraitsChange = {}
        root.frame = CGRect(x: 0, y: 0, width: 320, height: 300)
        rig.controller.fixtureTraits = keyboardTraits(width: 320, height: 300)
        rig.render()
        let key = try #require(root.keyboardLayout?.keys.first { $0.action == .switchToLatin })
        #expect(root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
        let menu = try #require(rig.controller.schemeChoiceMenu)
        menu.layoutSubviews()
        let options = try #require(menu.accessibilityElements as? [UIAccessibilityElement])
        for option in options.suffix(2) {
            let frame = option.accessibilityFrameInContainerSpace
            let text = try #require(option.accessibilityLabel) as NSString
            #expect(frame.height == options[0].accessibilityFrameInContainerSpace.height)
            #expect(text.size(withAttributes: [.font: UIFont.systemFont(ofSize: 15)]).width <= frame.width - 4)
        }
        #expect(!options[9].accessibilityFrameInContainerSpace.intersects(options[10].accessibilityFrameInContainerSpace))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            root.traitOverrides.userInterfaceStyle = style
            menu.traitOverrides.userInterfaceStyle = style
            root.updateTraitsIfNeeded()
            menu.updateTraitsIfNeeded()
            #expect(root.traitCollection.userInterfaceStyle == style)
            let name = style == .light ? "light" : "dark"
            for (index, message) in [nil, "正在补查", "当前无法补查", "没有新增", "补查失败"].enumerated() {
                menu.isHidden = index != 0
                root.lookupMessage = message
                root.setNeedsDisplay()
                menu.setNeedsDisplay()
                root.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(size: root.bounds.size).image { context in
                    traits.performAsCurrent {
                        UIColor.systemGray4.setFill()
                        context.fill(root.bounds)
                        root.layer.displayIfNeeded()
                        menu.layer.displayIfNeeded()
                        root.layer.render(in: context.cgContext)
                    }
                }
                let data = try #require(image.pngData())
                Attachment.record(data, named: "lookup-\(name)-\(index).png")
            }
        }
    }

    @Test(arguments: [true, false])
    func lookupMenuRechecksAdmissionBeforeDismissal(_ renderFirst: Bool) throws {
        let rig = try AIRig()
        defer { rig.close() }
        rig.type()
        let key = try #require(rig.root.keyboardLayout?.keys.first { $0.action == .switchToLatin })
        #expect(rig.root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
        let menu = try #require(rig.controller.schemeChoiceMenu)
        menu.layoutSubviews()
        let option = try #require((menu.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityLabel == "AI 补查" })
        #expect(!option.accessibilityTraits.contains(.notEnabled))
        rig.controller.host.isSecureTextEntry = true
        if renderFirst {
            rig.render()
            #expect(option.accessibilityTraits.contains(.notEnabled))
        }
        #expect(!option.accessibilityActivate())
        #expect(option.accessibilityTraits.contains(.notEnabled))
        #expect(rig.controller.schemeChoiceMenu === menu)
        #expect(rig.local.calls == 0 && rig.credentials == 0)
    }

    @Test func lookupMenuTracksContextResetAndNewOwner() throws {
        let rig = try AIRig()
        defer { rig.close() }
        rig.type()
        let first = try #require(rig.session.aiCoordinator)
        let key = try #require(rig.root.keyboardLayout?.keys.first { $0.action == .switchToLatin })
        #expect(rig.root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
        let menu = try #require(rig.controller.schemeChoiceMenu)
        menu.layoutSubviews()
        let option = try #require((menu.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityLabel == "AI 补查" })
        rig.controller.host.replaceDocument("elsewhere")
        rig.controller.textDidChange(nil)
        let second = try #require(rig.session.aiCoordinator)
        #expect(second !== first)
        #expect(option.accessibilityTraits.contains(.notEnabled))
        #expect(!option.accessibilityActivate())
        #expect(rig.controller.schemeChoiceMenu === menu)
        rig.type()
        #expect(!option.accessibilityTraits.contains(.notEnabled))
        #expect(option.accessibilityActivate())
        #expect(first.lookupMessage == nil)
        #expect(second.lookupMessage == "正在补查")
        #expect(rig.controller.schemeChoiceMenu == nil)
    }

    @Test func lookupMessageRedisplaysAndClearsOnShiftAndTrackpad() throws {
        let rig = try AIRig()
        defer { rig.close() }
        rig.type()
        let owner = try #require(rig.session.aiCoordinator)
        owner.manualLookup()
        rig.render()
        let label = try #require(rig.root.subviews.compactMap { $0 as? UILabel }.first { $0.text == "正在补查" })
        label.isHidden = true
        rig.render()
        #expect(label.isHidden)
        owner.manualLookup()
        rig.render()
        #expect(!label.isHidden)
        #expect(rig.router.activate(.key(.shift)))
        #expect(rig.root.lookupMessage == nil)
        owner.manualLookup()
        let clock = ManualRepeatScheduler()
        let root = KeyboardRootView(router: rig.router, scheduleDeleteRepeat: clock.schedule)
        let layout = try #require(rig.root.keyboardLayout)
        root.render(layout: layout, frame: try #require(rig.session.frame), tokens: rig.session.candidateTokens)
        root.lookupMessage = owner.lookupMessage
        #expect(root.lookupMessage == "正在补查")
        let space = try #require(layout.keys.first { $0.action == .space }).hitFrame.cgRect
        root.beginTouch(id: 1, at: CGPoint(x: space.midX, y: space.midY))
        clock.fire()
        #expect(root.lookupMessage == nil && owner.lookupMessage == nil)
        root.cancelTouches()
    }

    @Test func lookupMenuPreservesCompositionPageAndHighlight() async throws {
        let rig = try AIRig()
        defer { rig.close() }
        rig.type()
        let controller = rig.controller
        let root = rig.root
        let session = rig.session
        let frame = try #require(session.frame)
        let document = controller.host.textView.text
        func unchanged() {
            #expect(session.frame?.generation == frame.generation)
            #expect(session.frame?.displayPinyin == frame.displayPinyin)
            #expect(session.frame?.windowStart == frame.windowStart)
            #expect(session.frame?.highlight == frame.highlight)
            #expect(session.frame?.candidates == frame.candidates)
            #expect(controller.host.textView.text == document)
        }
        for action in ["取消", "AI 补查"] {
            let key = try #require(root.keyboardLayout?.keys.first { $0.action == .switchToLatin })
            #expect(root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
            unchanged()
            let menu = try #require(controller.schemeChoiceMenu)
            menu.layoutSubviews()
            let options = try #require(menu.accessibilityElements as? [UIAccessibilityElement])
            let option = try #require(options.first { $0.accessibilityLabel == action })
            #expect(option.accessibilityActivate())
            #expect(controller.schemeChoiceMenu == nil)
            unchanged()
        }
        for _ in 0..<100 where rig.local.calls == 0 { await Task.yield() }
        #expect(rig.local.calls == 1)
        #expect(rig.cloud.operations.isEmpty)
        unchanged()
    }

    @Test(arguments: ["cloudAIoff", "cloudActive", "localNoFull"], ["space", "select"])
    func ordinaryPipelineReadsConfigurationOnlyAtActivation(_ mode: String, _ acceptance: String) async throws {
        var changes: [String: Any] = [:]
        if mode != "localNoFull" {
            changes = ["provider": "cloud", "ai_master_enabled": mode != "cloudAIoff",
                "cloudApiKey": "dummy-not-secret",
                "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                              "policyRevision": 7, "granted": true]]
        }
        let rig = try AIRig(changes: changes); defer { rig.close() }
        let activation = rig.configurationReads.count
        #expect(activation == 1)
        rig.controller.access = mode != "localNoFull"
        rig.cloud.response = reviewedPromotionResponse
        rig.type()
        let ordinary = rig.configurationReads.count
        if mode != "cloudAIoff" { try await rig.publish() }
        rig.render(); rig.controller.viewDidLayoutSubviews()
        let rendered = rig.configurationReads.count
        if acceptance == "space" { #expect(rig.router.activate(.key(.space))) }
        else {
            let item = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first?.candidate)
            let action = try #require(KeyboardActivation.bind(item, tokens: rig.session.candidateTokens, epoch: rig.session.engineEpoch))
            #expect(rig.router.activate(action))
        }
        let accepted = rig.configurationReads.count
        print("F10_READ_COUNTS mode=\(mode) action=\(acceptance) activation=\(activation) ordinary=\(ordinary) rendered=\(rendered) accepted=\(accepted)")
        #expect(ordinary == activation)
        #expect(rendered == activation)
        #expect(accepted == activation)
        #expect(rig.controller.host.writes.contains("insert"))
        if mode == "localNoFull" || mode == "cloudAIoff" {
            #expect(rig.credentials == 0 && rig.cloud.prepares == 0 && rig.cloud.starts == 0)
        } else { #expect(rig.cloud.starts == 1) }
    }

    @Test(arguments: ["space", "enter"])
    func acceptanceAfterRevocationKeepsNativeTimeMonotonic(_ action: String) async throws {
        let rig = try AIRig(record: true)
        defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.controller.access = true
        rig.type()
        try await rig.publish()
        try #require(rig.session.aiCoordinator?.promotion != nil)
        let engine = try #require(rig.restorationEngine)
        engine.sentTimes.removeAll()
        rig.clockStep = 1
        let before = rig.now
        rig.controller.host.isSecureTextEntry = true
        if action == "space" { #expect(rig.router.activate(.key(.space))) }
        else { #expect(rig.router.activate(.key(.returnAction(.return)))) }
        #expect(engine.restores == 1)
        #expect(engine.sentTimes.count == 2)
        #expect(try #require(engine.sentTimes.first) > before + 1)
        #expect(engine.sentTimes == engine.sentTimes.sorted())
        let next = rig.now + 20
        _ = try engine.process(.reset(nowMs: next), selectionIntent: .passive)
        #expect(engine.sentTimes.last == next)
        _ = try engine.maintain(nowMs: next + 1)
        _ = try engine.process(.reset(nowMs: next), selectionIntent: .passive)
        #expect(engine.sentTimes.last == next + 1)
    }

    @Test(arguments: ["secure", "sensitive", "cloud", "localNoFull"],
          ["space", "candidateLiteral", "rawLiteral", "enter", "aiTap", "l1Choice"])
    func liveAdmissionPrecedesEveryAcceptanceWithoutRefresh(_ gate: String, _ action: String) async throws {
        let changes: [String: Any] = gate == "cloud" ? ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]] : [:]
        let rig = try AIRig(changes: changes); defer { rig.close() }
        // The marked ordinary word and the new AI token exercise separate admission paths.
        let mixed = #"{"schema_version":1,"words":[{"text":"浩浩浩浩","pinyin":"hao hao hao hao","type":"exact","confidence":0.9},{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.9}]}"#
        rig.local.response = mixed
        rig.cloud.response = mixed
        rig.controller.access = true
        rig.type()
        let original = try #require(rig.session.candidateTokens.first)
        let l1 = try #require(rig.session.frame?.candidates.first?.text)
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        #expect(owner.promotion != nil)
        let marked = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first)
        #expect(marked.candidate.text == l1 && marked.candidate.isAI)
        guard case .promotion = marked.candidate.target else { Issue.record("Expected the original L1 marker"); return }
        let supplement = try rig.supplementCell()
        #expect(supplement.candidate.text == "浩浩浩浩" && supplement.candidate.isAI)
        let target = supplement.candidate.target
        let counters = [rig.credentials, rig.cloud.prepares, rig.cloud.starts, rig.local.calls]
        #expect(Array(counters.prefix(3)) == (gate == "cloud" ? [1, 1, 1] : [0, 0, 0]))
        switch gate {
        case "secure": rig.controller.host.isSecureTextEntry = true
        case "sensitive": rig.controller.host.keyboardType = .emailAddress
        default: rig.controller.access = false
        }
        #expect(owner.promotion != nil) // No textDidChange, layout or render between fact change and action.
        let admitted = gate == "localNoFull"
        switch action {
        case "candidateLiteral": #expect(rig.router.activate(.key(.literal("，", raw: false))))
        case "rawLiteral": #expect(rig.router.activate(.key(.literal("!", raw: true))))
        case "enter": #expect(rig.router.activate(.key(.returnAction(.return))))
        case "aiTap": #expect(rig.router.activate(.aiCandidate(target, epoch: rig.session.engineEpoch)) == admitted)
        case "l1Choice": _ = rig.router.activate(.candidate(original))
        default: #expect(rig.router.activate(.key(.space)))
        }
        let text = rig.controller.host.textView.text ?? ""
        switch action {
        case "rawLiteral": #expect(text == "haohaohaohao!")
        case "enter": #expect(text == "haohaohaohao")
        case "aiTap": #expect(text == (admitted ? "浩浩浩浩" : "haohaohaohao")) // A rejected tap leaves the marked raw composition.
        case "l1Choice": #expect(text == l1 || (!admitted && text == "haohaohaohao"))
        default: #expect(text == l1 + (action == "candidateLiteral" ? "，" : ""))
        }
        #expect([rig.credentials, rig.cloud.prepares, rig.cloud.starts, rig.local.calls] == counters)
        if !admitted {
            #expect(!text.contains("浩浩浩浩"))
            try rig.native?.persist()
            if let rows = try rig.persistedLearningCounts() {
                #expect(!rows.contains("浩浩浩浩"))
            }
        }
    }

    @Test(arguments: ["queued", "preparing", "inflight", "returning"])
    func metadataRevocationProtectsQueuedSendAndInflightResult(_ stage: String) async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]])
        defer { rig.close() }
        rig.controller.access = true; rig.cloud.response = reviewedPromotionResponse
        rig.cloud.suspendPreparation = stage == "preparing"
        rig.cloud.suspendResponse = stage == "inflight" || stage == "returning"
        rig.type()
        if stage == "queued" {
            try rig.changeConfigurationFile("replaceSameRevision")
            rig.render()
            #expect(rig.session.aiCoordinator == nil)
            #expect(rig.cloud.prepares == 0 && rig.cloud.starts == 0 && rig.credentials == 0)
            #expect(rig.configurationReads.count == 1)
            let frame = try #require(rig.session.frame)
            let label = try #require(frame.candidates.first { $0.absoluteIndex == frame.highlight }?.text)
            #expect(rig.router.activate(.key(.space)))
            #expect(rig.controller.host.textView.text == label)
            return
        }
        try rig.wake()
        if stage != "queued" {
            for _ in 0..<100 {
                if rig.cloud.preparation != nil || rig.cloud.operations.first?.pending != nil { break }
                await Task.yield()
            }
            if stage == "preparing" { #expect(rig.cloud.preparation != nil && rig.cloud.starts == 0) }
            else { #expect(rig.cloud.operations.first?.pending != nil && rig.cloud.starts == 1) }
        }
        try rig.changeConfigurationFile("replaceSameRevision")
        if stage == "inflight" {
            rig.render() // A live presentation gate physically cancels before the held transport returns.
            #expect((rig.cloud.operations.first?.cancellations ?? 0) > 0)
        }
        rig.cloud.releasePreparation()
        rig.cloud.operations.forEach { $0.release() }
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.session.aiCoordinator?.publication == nil)
        #expect(rig.session.aiCoordinator?.promotion == nil)
        #expect(rig.cloud.starts == ((stage == "inflight" || stage == "returning") ? 1 : 0))
        #expect(rig.credentials == ((stage == "inflight" || stage == "returning") ? 1 : 0))
        if stage == "queued" { #expect(rig.cloud.prepares == 0) }
        else { #expect((rig.cloud.operations.first?.cancellations ?? 0) > 0) }
        #expect(rig.configurationReads.count == 1)
        rig.render()
        let frame = try #require(rig.session.frame)
        let label = try #require(frame.candidates.first { $0.absoluteIndex == frame.highlight }?.text)
        #expect(rig.router.activate(.key(.space)))
        #expect(rig.controller.host.textView.text == label)
    }

    @Test func fallbackCloudMonitorsItsEffectiveStoreAndReloadsOnNextActivation() async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]], fallback: true)
        defer { rig.close() }
        rig.controller.access = true; rig.cloud.response = reviewedPromotionResponse
        rig.type(); try await rig.publish()
        #expect(rig.configurationReads.count == 1 && rig.cloud.starts == 1)
        try FileManager.default.removeItem(at: rig.directory.appendingPathComponent("blocked-shared"))
        rig.render()
        #expect(rig.session.aiCoordinator?.publication != nil)
        try rig.changeConfigurationFile("replaceSameRevision")
        rig.render()
        #expect(rig.session.aiCoordinator == nil)
        #expect(rig.configurationReads.count == 1)
        rig.controller.viewWillDisappear(false)
        // Restore a genuinely failing shared owner, so the next activation reads the local file again.
        try FileManager.default.createDirectory(at: rig.directory.appendingPathComponent("blocked-shared/config.json"), withIntermediateDirectories: true)
        rig.controller.viewWillAppear(false)
        #expect(rig.configurationReads.count == 2)
        #expect(rig.session.isActive && rig.session.aiCoordinator != nil)
    }

    @Test func sameRevisionConfigurationMutationWithdrawsOldCloudPromotion() async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]])
        defer { rig.close() }
        rig.controller.access = true; rig.cloud.response = reviewedPromotionResponse
        rig.type()
        let canonical = try #require(rig.session.frame)
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        #expect(owner.promotion != nil && rig.cloud.starts == 1)
        let revision = rig.controller.effectiveConfiguration.behaviorRevision
        try rig.changeConfigurationFile("sameSizeInplace")
        #expect(try rig.controller.configurationStore.load().behaviorRevision == revision)
        rig.controller.textDidChange(nil)
        #expect(rig.session.aiCoordinator == nil)
        #expect(rig.cloud.starts == 1)
        #expect(rig.session.frame?.candidates.map(\.text) == canonical.candidates.map(\.text))
        #expect(owner.publication == nil)
    }

    @Test func activeCloudContextInvalidatesAfterSharedRevisionChange() async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]])
        defer { rig.close() }
        rig.controller.access = true
        rig.cloud.response = reviewedPromotionResponse
        rig.type()
        try await rig.publish()
        #expect(rig.session.aiCoordinator?.publication != nil)
        let beforeStarts = rig.cloud.starts
        let current = try rig.controller.configurationStore.load()
        try rig.controller.configurationStore.save(current.withBehaviorRevision(current.behaviorRevision + 1))
        rig.controller.textDidChange(nil)
        #expect(rig.session.aiCoordinator == nil)
        #expect(rig.cloud.starts == beforeStarts)
        #expect(!rig.session.candidateTokens.isEmpty)
    }

    @Test(arguments: ["revision", "readFailure", "replaceSameRevision", "sameSizeInplace", "missing", "unreadable", "close", "timer"], ["touch", "voiceOver", "space"])
    func navigatedCloudRevocationRestoresLabelsAndNativeCommit(_ revocation: String, _ action: String) async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]])
        defer { rig.close() }
        rig.controller.access = true; rig.cloud.response = reviewedPromotionResponse
        rig.type()
        let canonical = try #require(rig.session.frame)
        try await rig.publish()
        let obsoleteWake = try #require(rig.timer.entries.last?.action)
        #expect(rig.router.activate(.key(.tab)))
        let projected = try #require(rig.session.frame)
        #expect(projected.candidates.first?.text == "好好好好", "Navigation must install the actual native projected frame")
        #expect(projected.candidates == rig.session.aiCoordinator?.promotionFrame?.candidates)
        let oldCell = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first)
        let oldElement = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityLabel == "好好好好，AI 建议"
        })
        let oldPoint = CGPoint(x: oldCell.hitFrame.x + 2, y: oldCell.hitFrame.y + 2)
        rig.root.beginTouch(id: 84, at: oldPoint)
        let starts = rig.cloud.starts
        if revocation == "close" { rig.session.ai?.close() }
        else { try rig.changeConfigurationFile(revocation) }
        if revocation == "timer" { obsoleteWake() }
        rig.controller.textDidChange(nil)
        obsoleteWake()
        #expect(rig.session.aiCoordinator == nil)
        #expect(rig.session.frame?.preedit == canonical.preedit)
        // Withdrawal removes the star and retains all original L1 identities.
        #expect(rig.session.frame?.candidates.prefix(canonical.candidates.count).map(\.text) == canonical.candidates.map(\.text))
        #expect(try rig.native?.promotionReadiness(generation: rig.session.frame!.generation).isInstalled == false)
        #expect(!oldElement.accessibilityActivate())
        rig.root.endTouch(id: 84, at: oldPoint)
        #expect(rig.router.lastError == .staleCandidate)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.isEmpty)
        rig.router.scroll(by: -10000); rig.render()
        let cell = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first)
        #expect(cell.candidate.text == canonical.candidates.first?.text && !cell.candidate.isAI)
        let expected: String
        if action == "space" {
            let frame = try #require(rig.session.frame)
            expected = try #require(frame.candidates.first { $0.absoluteIndex == frame.highlight }?.text)
            #expect(rig.root.keyboardLayout?.candidateStrip.cells.contains { $0.candidate.text == expected } == true)
            #expect(rig.router.activate(.key(.space)))
        } else {
            expected = cell.candidate.text
            if action == "voiceOver" {
                let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
                    $0.accessibilityLabel == expected
                })
                #expect(element.accessibilityActivate())
            } else {
                let point = CGPoint(x: cell.hitFrame.x + 2, y: cell.hitFrame.y + 2)
                rig.root.beginTouch(id: 85, at: point); rig.root.endTouch(id: 85, at: point)
            }
        }
        #expect(rig.controller.host.textView.text == expected, "The displayed native L1 label must equal the actual commit")
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        #expect(rig.cloud.starts == starts && rig.creations == 1)
    }

    @Test(arguments: [false, true], ["edit", "reset", "context"])
    func externalRestorationFailureBlocksAllSettlementUntilFreshEdit(_ readFailure: Bool, _ recovery: String) async throws {
        let rig = try AIRig(changes: ["provider": "cloud", "cloudApiKey": "dummy-not-secret",
            "l2Consent": ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                          "policyRevision": 7, "granted": true]], failRestoration: true)
        defer { rig.close() }
        rig.controller.access = true; rig.cloud.response = reviewedPromotionResponse
        rig.type(); try await rig.publish()
        #expect(rig.router.activate(.key(.tab)))
        #expect(rig.session.frame?.candidates.first?.text == "好好好好")
        let target = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first?.candidate.target)
        let recorder = try #require(rig.restorationEngine)
        let events = recorder.events.count
        let before = try #require(rig.native).learningStatistics()
        try rig.revokeCloudConfiguration(readFailure: readFailure)
        // No render/text callback: the live acceptance boundary itself must discover revocation.
        #expect(!rig.router.activate(.key(.space)))
        #expect(!rig.router.activate(.key(.literal("，", raw: false))))
        #expect(!rig.router.activate(.key(.literal("!", raw: true))))
        #expect(!rig.router.activate(.key(.returnAction(.return))))
        #expect(!rig.router.activate(.aiCandidate(target, epoch: rig.session.engineEpoch)))
        #expect(recorder.restores == 1)
        #expect(recorder.events.count == events)
        #expect(rig.session.candidateTokens.isEmpty)
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.isEmpty == true)
        #expect(rig.controller.host.textView.text == "haohaohaohao")
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.isEmpty)
        #expect(try rig.native?.learningStatistics() == before)
        rig.session.ai?.restart()
        #expect(rig.session.aiCoordinator == nil && rig.session.candidateTokens.isEmpty)
        let expected: String
        switch recovery {
        case "reset": try rig.session.handle(.reset(nowMs: rig.now)); expected = "n"
        case "context":
            rig.controller.host.replaceDocument("other"); rig.controller.textDidChange(nil); expected = "othern"
        default: expected = "haohaohaohaon"
        }
        #expect(rig.router.activate(.key(.input("n"))))
        #expect(rig.session.aiCoordinator == nil, "A still-mismatching revision cannot prevent native editing recovery")
        #expect(!rig.session.candidateTokens.isEmpty)
        #expect(rig.session.frame?.candidates.first?.text != "浩浩浩浩")
        #expect(rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.controller.host.textView.text == expected)
        #expect(rig.creations == 1)
    }

    @Test func failedPreAcceptanceRestorationStopsSettlementAndLiteralInsertion() async throws {
        let rig = try AIRig(failRestoration: true); defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.type(); try await rig.publish()
        #expect(rig.session.aiCoordinator?.promotion != nil)
        let recorder = try #require(rig.restorationEngine)
        let eventCount = recorder.events.count
        let before = try #require(rig.native).learningStatistics()
        rig.controller.host.isSecureTextEntry = true
        #expect(!rig.router.activate(.key(.literal("，", raw: false))))
        #expect(!rig.router.activate(.key(.space)))
        #expect(recorder.restores == 1)
        #expect(recorder.events.count == eventCount, "A failed restoration cannot fall through to native acceptance")
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.isEmpty)
        #expect(try rig.native?.learningStatistics() == before)
        #expect(!rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.router.activate(.key(.input("n"))))
        #expect(rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.controller.host.textView.text == "haohaohaohaon")
    }

    @Test func automaticMarkersPreserveHitFramesAtRestAndWhileScrolled() async throws {
        let rig = try AIRig(changes: ["l2_replacement_slots": 2]); defer { rig.close() }
        rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.9},{"text":"浩浩浩浩","pinyin":"hao hao hao hao","type":"exact","confidence":0.9}]}"#
        rig.controller.fixtureTraits = keyboardTraits(width: 320)
        rig.type()
        let original = try #require(rig.root.keyboardLayout?.candidateStrip)
        rig.router.scroll(by: 45); rig.render()
        let scrolled = try #require(rig.root.keyboardLayout?.candidateStrip)
        try #require(scrolled.scrollOffset > 0)
        try await rig.publish()
        for baseline in [scrolled, original] {
            for _ in 0..<2 {
                rig.render()
                let displayed = try #require(rig.root.keyboardLayout?.candidateStrip)
                #expect(displayed.cells.first?.candidate.isAI == true)
                #expect(displayed.cells.map(\.hitFrame) == baseline.cells.map(\.hitFrame))
                #expect(displayed.cells.map(\.accessibilityFrame) == baseline.cells.map(\.accessibilityFrame))
                #expect(displayed.scrollOffset == baseline.scrollOffset)
            }
            rig.router.scroll(by: -10000)
        }
        let first = try rig.supplementCell()
        let repeated = try rig.supplementCell()
        #expect(first == repeated && first.candidate.text == "浩浩浩浩")
    }

    @Test(arguments: ["touch", "voiceOver"])
    func promotedAndRemainingSupplementRenderAndSelectThroughNative(_ selection: String) async throws {
        let rig = try AIRig(changes: ["l2_replacement_slots": 2]); defer { rig.close() }
        rig.controller.fixtureTraits = keyboardTraits(width: 1032, height: 403, idiom: .pad)
        rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.01},{"text":"耗耗耗耗","pinyin":"hao hao hao hao","type":"exact","confidence":0.99}],"decision":{"action":"promote","target":"好好好好","pinyin":"hao hao hao hao","context_quote":"","model_confidence":0.01}}"#
        rig.type(); try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        owner.manualLookup(); rig.render()
        let projection = try #require(owner.promotion)
        let overlay = try #require(owner.publication)
        let remainingIndex = try #require(overlay.candidates.firstIndex { $0.text == "耗耗耗耗" })
        let token = overlay.tokenIDs[remainingIndex]
        #expect(!projection.slots.contains { $0.target == .l2Token(id: token) })
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.first?.candidate.text == "好好好好")
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.filter { $0.candidate.isAI }.count == 2)
        // Expanding retires the projection. Exercise both published targets in the collapsed strip.
        let cells = try #require(rig.root.keyboardLayout?.candidateStrip.cells)
        let promoted = try #require(cells.first { $0.candidate.text == "好好好好" })
        let other = try #require(cells.first { $0.candidate.text == "耗耗耗耗" })
        #expect(promoted.hitFrame.width > 0 && promoted.hitFrame.height > 0)
        #expect(other.hitFrame.width > 0 && other.hitFrame.height > 0)
        #expect(other.candidate.target == .l2(tokenID: token, generation: overlay.frameGeneration))
        #expect(other.candidate.identity == nil && other.candidate.isAI)
        let elements = try #require(rig.root.accessibilityElements as? [UIAccessibilityElement])
        #expect(elements.contains { $0.accessibilityLabel == "好好好好，AI 建议" })
        let element = try #require(elements.first { $0.accessibilityLabel == "耗耗耗耗，AI 建议" })
        let before = try #require(rig.native).learningStatistics()
        if selection == "voiceOver" { #expect(element.accessibilityActivate()) }
        else {
            let point = CGPoint(x: other.hitFrame.x + 2, y: other.hitFrame.y + 2)
            rig.root.beginTouch(id: 88, at: point); rig.root.endTouch(id: 88, at: point)
        }
        #expect(rig.controller.host.textView.text == "耗耗耗耗")
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        let after = try #require(rig.native).learningStatistics()
        #expect(after.tick == before.tick + 1 && after.counts == before.counts + 1 && after.ngrams == before.ngrams + 1)
        #expect(!element.accessibilityActivate())
        #expect(rig.router.lastError == .staleCandidate)
        #expect(try rig.native?.learningStatistics() == after)
        try rig.native?.persist()
        let rows = try #require(try rig.persistedLearningCounts())
        #expect(rows.split(separator: "\n").filter { $0.contains("耗耗耗耗") }.count == 1)
        #expect(!rows.contains("好好好好"))
    }

    @Test(arguments: ["touch", "voiceOver", "digit"])
    func nativeTimerRenderedSelectionAndLearning(_ selection: String) async throws {
        let rig = try AIRig(); defer { rig.close() }
        if selection == "digit" { rig.controller.fixtureTraits = keyboardTraits(width: 1032, height: 403, idiom: .pad) }
        rig.type()
        #expect(rig.local.calls == 0)
        let canonical = try #require(rig.session.frame)
        let baseline = try #require(rig.root.keyboardLayout?.candidateStrip)
        #expect(baseline.cells.filter { $0.hitFrame.width > 0 }.count > 0)
        try await rig.publish()
        #expect(rig.cloud.prepares == 0 && rig.credentials == 0)
        let cell = try rig.supplementCell()
        #expect(cell.candidate.text == "浩浩浩浩")
        #expect(cell.candidate.identity == nil, "L2 never borrows an L1 index")
        #expect(rig.session.frame?.preedit == canonical.preedit)
        let before = try #require(rig.native).learningStatistics()
        let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityLabel == "浩浩浩浩，AI 建议"
        }, "cell=\(cell.hitFrame), scroll=\(rig.router.candidateScrollOffset), mode=\(String(describing: rig.root.keyboardLayout?.mode)), labels=\((rig.root.accessibilityElements as? [UIAccessibilityElement])?.compactMap(\.accessibilityLabel) ?? [])")
        if selection == "voiceOver" { #expect(element.accessibilityActivate()) }
        else {
            let hit: KeyboardRect
            if selection == "digit" {
                let slot = try #require(rig.root.keyboardLayout?.candidateStrip.cells.firstIndex { $0.candidate.target == cell.candidate.target })
                let key = try #require(rig.root.keyboardLayout?.keys.first { $0.action == .candidateSlot(slot) })
                #expect(key.isEnabled)
                hit = key.hitFrame
            } else { hit = cell.hitFrame }
            let point = CGPoint(x: hit.x + 2, y: hit.y + 2)
            rig.root.beginTouch(id: 1, at: point); rig.root.endTouch(id: 1, at: point)
        }
        #expect(rig.controller.host.textView.text == "浩浩浩浩")
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        let after = try #require(rig.native).learningStatistics()
        #expect(after.tick == before.tick + 1 && after.counts == before.counts + 1 && after.ngrams == before.ngrams + 1)
        try rig.native?.persist()
        let counts = try #require(try rig.persistedLearningCounts())
        #expect(counts.split(separator: "\n").filter { $0.contains("浩浩浩浩") }.count == 1)
        #expect(rig.controller.effectiveConfiguration.cloudApiKey == nil && rig.controller.effectiveConfiguration.l2Consent == nil)
        #expect(!element.accessibilityActivate())
        #expect(rig.router.lastError == .staleCandidate)
        #expect(try rig.native?.learningStatistics() == after)
        #expect(rig.creations == 1)
    }

    @Test(arguments: ["disabled", "private", "secure", "unknown", "cloud", "unavailable", "malformed"])
    func rejectedPathsRetainL1(_ mode: String) async throws {
        var changes: [String: Any] = [:]
        if mode == "disabled" { changes["ai_master_enabled"] = false }
        if mode == "private" { changes["privacy_mode"] = true }
        if mode == "cloud" { changes["provider"] = "cloud" }
        let rig = try AIRig(changes: changes); defer { rig.close() }
        if mode == "secure" { rig.controller.host.textView.isSecureTextEntry = true }
        if mode == "unknown" { rig.controller.host.textView.keyboardType = .emailAddress }
        if mode == "unavailable" { rig.local.availability = .unavailable("offline") }
        if mode == "malformed" { rig.local.response = "invalid" }
        rig.type("hao")
        for _ in 0..<3 {
            if rig.session.aiCoordinator?.nextDeadlineMs != nil { try rig.wake() }
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(rig.session.aiCoordinator?.publication == nil)
        #expect(rig.cloud.prepares == 0 && rig.credentials == 0)
        #expect(!rig.session.candidateTokens.isEmpty)
        #expect(rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.controller.host.textView.text == "hao")
    }

    @Test(arguments: ["scheme", "context", "page", "deactivate", "memory", "key", "space", "enter"])
    func slowReturnCannotReviveOldOwner(_ action: String) async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.local.suspended = true
        rig.type()
        for _ in 0..<3 {
            if rig.local.calls == 1 { break }
            try rig.wake()
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(rig.local.calls == 1 && rig.local.continuations.count == 1)
        let owner = try #require(rig.session.aiCoordinator)
        let epoch = rig.session.engineEpoch
        switch action {
        case "scheme": #expect(rig.controller.selectScheme(.xiaohe)); #expect(rig.creations == 1)
        case "context": rig.controller.host.replaceDocument("other"); rig.controller.textDidChange(nil)
        case "page": rig.router.activate(.key(.page(1)))
        case "key": rig.router.activate(.key(.input("n")))
        case "space": rig.router.activate(.key(.space))
        case "enter": rig.router.activate(.key(.returnAction(.return)))
        case "memory": rig.controller.view.removeFromSuperview(); rig.controller.didReceiveMemoryWarning()
        default: rig.controller.viewWillDisappear(false)
        }
        let text = rig.controller.host.textView.text
        rig.local.release()
        for _ in 0..<100 { await Task.yield() }
        #expect(owner.publication == nil)
        #expect(rig.controller.host.textView.text == text)
        if action == "scheme" || action == "context" {
            #expect(rig.session.engineEpoch > epoch)
            #expect(rig.session.aiCoordinator !== owner)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func revokedNavigationRestoresVisibleChoiceAndIntent(_ promoted: Bool, _ nativeOnly: Bool) async throws {
        let rig = try AIRig(record: true); defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.type()
        let baseline = try #require(rig.session.frame)
        let index = promoted ? 0 : 1
        let expected = try #require(baseline.candidates.first { $0.absoluteIndex == UInt32(index) }).text
        try await rig.publish()
        #expect(rig.router.activate(.key(.tab)))
        if promoted { try rig.session.perform(.tab(reverse: true), nowMs: rig.now) }
        rig.render()
        let old = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first(where: { $0.isHighlighted }))
        #expect(old.candidate.text == expected && old.candidate.isAI == promoted)
        let recorder = try #require(rig.restorationEngine)
        if nativeOnly {
            // Native invalidation before the host has republished its navigated frame.
            let generation = try #require(rig.session.frame?.generation)
            let epoch = rig.session.engineEpoch
            let id = IOSAIIdentity(sessionID: epoch, generation: generation + 1, requestID: 0, cohortID: 0,
                clientToken: epoch, activationToken: epoch, inputEpoch: generation + 1,
                compositionRevision: generation, contextRevision: try recorder.aiSnapshot().identity.contextRevision,
                candidateRevision: 0, publicationRevision: 1, anchorRevision: 1, frameGeneration: generation,
                transactionID: 0, applyNonce: 0)
            _ = try recorder.processAI(.init(identity: id, kind: 19, nowMs: rig.now,
                payload: Data([1, 0, 0, 0, 3, 0, 0, 0])))
            #expect(try !recorder.promotionReadiness(generation: generation).isInstalled)
            #expect(rig.router.activate(.key(.space)))
            #expect(rig.session.frame?.generation == generation)
            #expect(!rig.controller.host.writes.contains("insert"))
            #expect(rig.session.frame?.highlight == UInt32(index))
        } else {
            rig.controller.host.isSecureTextEntry = true
            rig.session.ai?.refreshPlatformContext()
            rig.render()
            #expect(recorder.restored?.highlight == UInt32(index))
        }
        let visible = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first(where: { $0.isHighlighted }))
        #expect(visible.candidate.text == expected)
        #expect(!visible.candidate.isAI)
        #expect(rig.router.activate(.key(.space)))
        #expect(recorder.spaceIntent == .explicit)
        #expect(rig.controller.host.textView.text == visible.candidate.text)
        #expect(rig.controller.host.textView.text == expected)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
    }

    @Test func failedSpaceConfirmationClearsInstalledPromotionBeforeNextInput() async throws {
        let rig = try AIRig(record: true)
        defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.type()
        let original = try #require(rig.session.frame?.candidates.first?.text)
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        try #require(owner.promotion != nil && owner.promotionFrame != nil)
        let engine = try #require(rig.restorationEngine)
        let failure = IOSHostError.ffi(.init(stage: 1, code: 4, recoverable: true, userVisible: false, detail: "stale"))
        engine.confirmationFailure = failure
        #expect(!rig.router.activate(.key(.space)))
        #expect(rig.router.lastError == .engine(failure))
        #expect(rig.controller.host.textView.text == original)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        #expect(!rig.session.hasComposition && !rig.session.hasPendingPersistence)
        #expect(owner.promotion == nil)
        #expect(owner.promotionFrame == nil)
        #expect(owner.publication == nil)
        #expect(rig.root.keyboardLayout?.candidateStrip.panelEchoFrame == nil)
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.isEmpty == true)

        engine.confirmationFailure = nil
        rig.type("ni")
        #expect(rig.session.frame?.markedText == "ni")
        #expect(rig.router.activate(.key(.space)))
        #expect(engine.spaceIntent == .passive)
        #expect(rig.controller.host.textView.text == original + "你")
    }

    @Test(arguments: ["touch", "accessibility", "oldL1", "space", "enter", "tab"])
    func nativePromotionUsesStableSlotsAndOriginalChoice(_ action: String) async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.01}],"decision":{"action":"promote","target":"好好好好","pinyin":"hao hao hao hao","context_quote":"","model_confidence":0.01}}"#
        rig.type()
        let canonical = rig.session.frame
        let original = try #require(rig.session.candidateTokens.first)
        let originalText = try #require(rig.session.frame?.candidates.first?.text)
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        let projection = try #require(owner.promotion)
        #expect(rig.session.frame == canonical, "Same-generation native projection is presentation, not replacement of canonical L1")
        #expect(projection.promotedSlot?.aiPromoted == true)
        #expect(projection.promotedSlot?.target == .l1Base(index: original.identity.absoluteIndex))
        #expect(try rig.native?.promotionReadiness(generation: projection.frameGeneration).isInstalled == true)
        #expect(projection.slots.contains { $0.target == .l1Base(index: original.identity.absoluteIndex) })
        let cell = try #require(rig.root.keyboardLayout?.candidateStrip.cells.first)
        #expect(cell.candidate.text == "好好好好" && cell.candidate.isAI)
        let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityLabel == "好好好好，AI 建议"
        })
        switch action {
        case "oldL1": #expect(rig.router.activate(.candidate(original)))
        case "space": #expect(rig.router.activate(.key(.space)))
        case "enter": #expect(rig.router.activate(.key(.returnAction(.return))))
        case "tab":
            #expect(rig.router.activate(.key(.tab)))
            #expect(!element.accessibilityActivate())
            #expect(owner.promotion != nil, "A changed native row measurement does not revoke an installed projection")
            #expect(!rig.router.activate(.candidate(original)), "Navigation cannot keep a pre-navigation L1 contact current")
            #expect(rig.router.activate(.key(.space)))
        case "accessibility": #expect(element.accessibilityActivate())
        default:
            let point = CGPoint(x: cell.hitFrame.x + 2, y: cell.hitFrame.y + 2)
            rig.root.beginTouch(id: 9, at: point); rig.root.endTouch(id: 9, at: point)
        }
        let next = try #require(canonical?.candidates.dropFirst().first?.text)
        let expected = action == "tab" ? next : action == "enter" ? "haohaohaohao" : originalText
        #expect(rig.controller.host.textView.text == expected)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        #expect(!element.accessibilityActivate())
    }

    @Test func followUpWithdrawalRevokesHeldTouchAndOldVoiceOverBeforeSecondBackend() async throws {
        let rig = try AIRig(changes: ["showPinyinInCandidates": true]); defer { rig.close() }
        rig.controller.fixtureTraits = keyboardTraits(width: 320)
        // A three-syllable request keeps the follow-up wake and proves an out-of-list word.
        rig.local.response = #"{"schema_version":1,"words":[{"text":"浩浩浩","pinyin":"hao hao hao","type":"exact","confidence":0.9}]}"#
        rig.type("haohaohao"); try await rig.publish()
        let old = try rig.supplementCell()
        let point = CGPoint(x: old.hitFrame.x + 2, y: old.hitFrame.y + 2)
        let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityLabel == "浩浩浩，AI 建议" })
        rig.root.beginTouch(id: 7, at: point)
        let before = try #require(rig.native).learningStatistics()
        rig.local.suspended = true
        try rig.wake()
        #expect(rig.local.calls == 1)
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.contains { $0.candidate.isAI } == false)
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.local.calls == 2)
        rig.local.release()
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.session.aiCoordinator?.publication != nil)
        #expect(!element.accessibilityActivate())
        rig.root.endTouch(id: 7, at: point)
        #expect(rig.router.lastError == .staleCandidate)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.isEmpty)
        #expect(try rig.native?.learningStatistics() == before)
    }

    @Test func currentSecureFlagAtSendStartAndSettingsNextActivation() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.type()
        rig.controller.host.isSecureTextEntry = true // no intervening text callback
        try rig.wake()
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.local.calls == 0 && rig.cloud.prepares == 0 && rig.credentials == 0)
        rig.controller.host.isSecureTextEntry = false
        let disabled = rig.controller.effectiveConfiguration.withPrivacyMode(true)
        try rig.controller.configurationStore.save(disabled)
        #expect(!rig.controller.effectiveConfiguration.privacyMode)
        rig.controller.viewWillDisappear(false)
        rig.controller.viewWillAppear(false)
        #expect(rig.controller.effectiveConfiguration.privacyMode)
        #expect(rig.creations == 2)
        rig.type()
        #expect(rig.session.aiCoordinator?.publication == nil)
    }

    @Test func timeoutAndNewKeyAfterPublicationKeepRawAndL1() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.type(); try await rig.publish()
        rig.type("h")
        #expect(rig.session.ai?.lastError == nil, "Synchronous withdrawal must not re-enter measurement with the old generation")
        rig.type("ao")
        #expect(rig.session.aiCoordinator?.publication == nil)
        #expect(rig.session.aiCoordinator?.lastError == nil)
        rig.local.suspended = true
        for _ in 0..<3 {
            if rig.local.calls >= 2 { break }
            try rig.wake()
            for _ in 0..<100 { await Task.yield() }
        }
        let deadline = try #require(rig.session.aiCoordinator?.requestDeadlineMs)
        rig.now = deadline
        while rig.timer.entries.first?.cancelled == true { rig.timer.fire() }
        rig.timer.fire()
        #expect(rig.session.aiCoordinator?.lastError == .provider(.deadlineExceeded))
        rig.local.release()
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.session.aiCoordinator?.publication == nil)
        #expect(rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.controller.host.textView.text == "haohaohaohaohao")
    }

    @Test(arguments: [1, 2])
    func nativeSupplementLimitAndPromotionRejectionRemainAuthoritative(_ slots: Int) async throws {
        let rig = try AIRig(changes: ["l2_replacement_slots": slots, "showPinyinInCandidates": true]); defer { rig.close() }
        rig.local.response = #"{"schema_version":1,"words":[{"text":"浩浩浩浩","pinyin":"hao hao hao hao","type":"exact","confidence":0.01},{"text":"耗耗耗耗","pinyin":"hao hao hao hao","type":"exact","confidence":0.99}]}"#
        rig.type()
        let original = rig.session.frame?.candidates
        try await rig.publish()
        #expect(rig.session.aiCoordinator?.publication?.tokenIDs.count == slots)
        #expect(rig.session.frame?.candidates == original)
        #expect(rig.session.ai?.items.compactMap(\.identity) == original?.map(\.identity))

        rig.router.activate(.key(.returnAction(.return)))
        rig.controller.fixtureTraits = keyboardTraits(width: 320)
        rig.local.response = #"{"schema_version":1,"words":[{"text":"浩","pinyin":"hao","type":"exact","confidence":1}],"decision":{"action":"promote","target":"浩","pinyin":"hao","context_quote":"","model_confidence":1}}"#
        rig.type("hao")
        for _ in 0..<3 {
            if rig.session.aiCoordinator?.nextDeadlineMs != nil { try rig.wake() }
            for _ in 0..<100 { await Task.yield() }
        }
        let generation = try #require(rig.session.frame?.generation)
        #expect(try rig.native?.promotionReadiness(generation: generation).canApply == false)
        let mark = try #require(rig.session.aiCoordinator?.promotion?.promotedSlot)
        #expect(mark.aiPromoted && !mark.target.isL2Token)
        #expect(rig.session.aiCoordinator?.publication?.tokenIDs.isEmpty == true)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        #expect(rig.router.activate(.key(.returnAction(.return))))
        #expect(rig.controller.host.textView.text.hasSuffix("hao"))
    }

    @Test(arguments: ["scheme", "context", "page", "reset", "deactivate", "memory"])
    func publishedTargetsCannotWriteAfterOwnerOrGenerationChanges(_ action: String) async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.type(); try await rig.publish()
        #expect(rig.router.activate(.key(.tab)))
        #expect(rig.session.frame?.candidates.first?.text == "好好好好")
        let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityLabel == "好好好好，AI 建议" })
        switch action {
        case "scheme": #expect(rig.controller.selectScheme(.xiaohe))
        case "context": rig.controller.host.replaceDocument("elsewhere"); rig.controller.textDidChange(nil)
        case "page": rig.router.activate(.key(.page(1)))
        case "reset": try rig.session.handle(.reset(nowMs: rig.now))
        case "memory": rig.controller.didReceiveMemoryWarning()
        default: rig.controller.viewWillDisappear(false)
        }
        let document = rig.controller.host.textView.text
        #expect(!element.accessibilityActivate())
        #expect(rig.controller.host.textView.text == document)
        #expect((rig.session.aiCoordinator?.publication != nil) == (action == "page"))
    }

    @Test(arguments: [false, true])
    func secureTransitionWithdrawsPublicationAndRestoresNativeL1AfterNavigation(_ promote: Bool) async throws {
        let rig = try AIRig(); defer { rig.close() }
        if promote {
            rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.01}],"decision":{"action":"promote","target":"好好好好","pinyin":"hao hao hao hao","context_quote":"","model_confidence":0.01}}"#
        }
        rig.type(); try await rig.publish()
        if promote { rig.router.activate(.key(.tab)) }
        rig.controller.host.isSecureTextEntry = true
        rig.controller.textDidChange(nil)
        #expect(rig.session.aiCoordinator?.publication == nil)
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.contains { $0.candidate.isAI } == false)
        #expect(rig.session.frame?.candidates.first?.text == "好好好好")
        #expect(rig.router.activate(.candidate(try #require(rig.session.candidateTokens.first))))
        #expect(rig.controller.host.textView.text == "好好好好")
        #expect(rig.cloud.prepares == 0 && rig.credentials == 0)
    }

    @Test func replacementOwnerRetainsUncancellableLocalSlotUntilOldBackendReturns() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.local.suspended = true
        rig.type()
        for _ in 0..<3 {
            if rig.local.calls == 1 { break }
            try rig.wake()
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(rig.local.calls == 1)
        #expect(rig.controller.selectScheme(.quanpin))
        rig.type()
        for _ in 0..<3 {
            if rig.session.aiCoordinator?.nextDeadlineMs != nil { try rig.wake() }
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(rig.local.calls == 1, "An uncancellable Local inference still owns the reviewed runtime's physical slot")
        rig.local.release()
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.session.aiCoordinator?.publication == nil)
        rig.local.suspended = false
        rig.router.activate(.key(.returnAction(.return)))
        rig.type(); try await rig.publish()
        #expect(rig.local.calls == 2)
        #expect(rig.creations == 1)
    }

    @Test func measurementAtRestSurvivesScrollExpansionAndPublication() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.type()
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        let token = owner.publication?.tokenIDs
        _ = try rig.supplementCell()
        rig.router.activate(.toggle); rig.render()
        rig.router.activate(.toggle); rig.render()
        #expect(owner.publication?.tokenIDs == token)
        #expect(rig.session.frame?.candidates.allSatisfy { candidate in
            rig.root.keyboardLayout?.candidateStrip.cells.contains { $0.candidate.identity == candidate.identity } == true
        } == true)
    }

    @Test func expandedRetiresInstalledPromotionBeforeLocalSelection() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.local.response = reviewedPromotionResponse
        rig.type()
        let local = try #require(rig.session.frame).candidates
        try await rig.publish()
        let owner = try #require(rig.session.aiCoordinator)
        _ = try #require(owner.promotion)
        let calls = rig.local.calls
        #expect(rig.router.activate(.toggle))
        rig.render()
        #expect(owner.promotion == nil && !owner.canLookup)
        let cells = try #require(rig.root.keyboardLayout).candidateStrip.cells
        #expect(cells.map(\.candidate.text) == local.map(\.displayText))
        #expect(!cells.contains { $0.candidate.isAI })
        let first = try #require(cells.first)
        let point = CGPoint(x: first.hitFrame.x + 2, y: first.hitFrame.y + 2)
        rig.root.beginTouch(id: 1, at: point)
        rig.root.endTouch(id: 1, at: point)
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
        #expect(rig.controller.host.textView.text == local.first?.text)
        #expect(rig.local.calls == calls)
    }

    @Test func expandedRoundTripRejectsOldTouchAndVoiceOver() async throws {
        let rig = try AIRig(); defer { rig.close() }
        rig.controller.fixtureTraits = keyboardTraits(width: 1032, height: 403, idiom: .pad)
        rig.type()
        let local = try #require(rig.session.frame).candidates.map(IOSCandidatePresentation.init)
        try await rig.publish()
        let old = try rig.supplementCell()
        let binding = try #require(KeyboardActivation.bind(old.candidate, tokens: rig.session.candidateTokens,
            epoch: rig.router.engineEpoch, revision: rig.router.candidateRevision))
        let point = CGPoint(x: old.hitFrame.x + 2, y: old.hitFrame.y + 2)
        let element = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityLabel == old.candidate.text + "，AI 建议"
        })
        rig.root.beginTouch(id: 7, at: point)
        rig.router.activate(.toggle); rig.render()
        #expect(rig.root.keyboardLayout?.candidateStrip.cells.map(\.candidate) == local)
        rig.router.activate(.toggle); rig.render()
        #expect(try rig.supplementCell().candidate == old.candidate)
        #expect(!rig.router.activate(binding))
        #expect(!element.accessibilityActivate())
        rig.root.endTouch(id: 7, at: point)
        #expect(!rig.controller.host.writes.contains("insert"))
        let current = try #require((rig.root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityLabel == old.candidate.text + "，AI 建议"
        })
        #expect(current.accessibilityActivate())
        #expect(rig.controller.host.writes.filter { $0 == "insert" }.count == 1)
    }
}
