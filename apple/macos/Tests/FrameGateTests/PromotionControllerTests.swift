import AppKit
import Foundation
import InputMethodKit
import XCTest
import Testing
@testable import AIHostBridge
@testable import LingxiAIShared
@testable import CandidatePanelController
@testable import HostSupport
@testable import InputController
@testable import RustHostBridge

/// L2 promotion 统一投影在宿主控制器里的消费路径。
///
/// 这些用例只验证**已验证的投影契约**（readiness → apply → snapshot → select），
/// 不代表真实模型校准可用；生产默认仍无校准（gate 恒 pending）。
@MainActor
final class PromotionControllerTests: XCTestCase {

    // MARK: - 夹具

    private final class ProjectionBackend: HostBackend {
        var generation: UInt64 = 10
        var preedit = ""
        var candidates: [String] = ["你", "拟", "尼", "泥"]
        var highlight: UInt32 = 0
        var commit: String?

        var readiness: L2PromotionReadiness?
        var installed: L2PromotionSnapshot?
        var selectFailure: BridgeError?

        var applyCalls: [(displayRevision: UInt64, stableID: UInt64)] = []
        var selectTargetCalls: [(displayRevision: UInt64, stableID: UInt64)] = []
        var processSelectIndices: [UInt32] = []
        var rowReports: [CandidateLayoutReport] = []
        var supplementTokens: [UInt64] = []
        var spaceCount = 0
        var enterCount = 0
        var clearCalls = 0

        func frame() -> FrameSnapshot {
            FrameSnapshot(generation: generation, sessionId: 1,
                          preedit: preedit.isEmpty ? [] : [PreeditSegment(text: preedit, kind: .pending)],
                          candidates: candidates.map {
                              CandidateItem(text: $0, keySpan: 1, kind: .word, source: .static)
                          },
                          commit: commit, hasMore: false, truncated: false,
                          persistHint: 0, error: nil, promotionSnapshot: installed)
        }

        func process(_ event: SemanticEvent) throws -> FrameSnapshot {
            switch event {
            case let .char(byte, _):
                preedit.unicodeScalars.append(UnicodeScalar(byte))
            case let .select(index, _):
                processSelectIndices.append(index)
                commit = candidates.indices.contains(Int(index)) ? candidates[Int(index)] : nil
                preedit = ""
            case .space:
                spaceCount += 1
            case .enter:
                enterCount += 1
                commit = nil
                preedit = ""
            default:
                break
            }
            self.generation &+= 1
            self.installed = nil
            return frame()
        }

        func persist() throws {}
        func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
        func querySlice(expectedGeneration: UInt64, start: UInt32,
                        limit: UInt32) throws -> CandidateSliceSnapshot {
            let items = candidates.map { CandidateItem(text: $0, keySpan: 1, kind: .word, source: .static) }
            let end = min(items.count, Int(start) + Int(max(limit, 1)))
            let slice = Int(start) < end ? Array(items[Int(start)..<end]) : []
            return CandidateSliceSnapshot(generation: generation, sessionId: 1,
                                          total: UInt32(items.count), actualStart: start,
                                          items: slice, hasMore: end < items.count)
        }
        func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
            throw BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi, detail: "unused")
        }
        func setLearningEnabled(_ enabled: Bool) {}
        func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool {
            rowReports.append(.init(generation: generation, firstRowCount: firstRowCount))
            return generation == self.generation && Int(firstRowCount) <= candidates.count
        }
        func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
            guard selectionIntent == .explicit, generation == self.generation, tokenID == 73, candidates.isEmpty else {
                throw BridgeError(status: BridgeStatus.staleResult, stage: BridgeStage.event, detail: "stale")
            }
            supplementTokens.append(tokenID)
            self.generation += 1
            preedit = ""
            commit = "倪"
            return frame()
        }
        func destroy() {}

        func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness? { readiness }

        func applyL2Promotion(generation: UInt64, displayRevision: UInt64,
                              stableID: UInt64) throws -> FrameSnapshot {
            applyCalls.append((displayRevision, stableID))
            guard installed != nil else {
                throw BridgeError(status: BridgeStatus.staleResult, stage: BridgeStage.event, detail: "no pending")
            }
            return frame()
        }

        var selectionIntents: [SelectionIntent] = []
        func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64,
                                     stableID: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
            selectionIntents.append(selectionIntent)
            return try selectL2PromotionTarget(generation: generation, displayRevision: displayRevision, stableID: stableID)
        }

        func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64,
                                     stableID: UInt64) throws -> FrameSnapshot {
            selectTargetCalls.append((displayRevision, stableID))
            if let selectFailure { throw selectFailure }
            commit = candidates.first
            preedit = ""
            self.generation &+= 1
            self.installed = nil
            return frame()
        }

        func clearLearningStatistics() throws -> FrameSnapshot {
            clearCalls += 1
            if !preedit.isEmpty {
                throw BridgeError(status: BridgeStatus.invalidArgument, stage: BridgeStage.event,
                                  detail: "composition active")
            }
            return frame()
        }
    }

    private final class Client: NSObject, IMKTextInput {
        var insertions: [String] = []
        func insertText(_ string: Any!, replacementRange: NSRange) {
            if let text = string as? String { insertions.append(text) }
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
        func bundleIdentifier() -> String! { "com.lingxi.test.promotion" }
        func windowLevel() -> CGWindowLevel { 0 }
        func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
        func uniqueClientIdentifierString() -> String! { "promotion-test" }
        func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
        func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
    }

    private struct Harness {
        let controller: InputController
        let backend: ProjectionBackend
        let client: Client
        let panel: CandidatePanelController
    }

    private func makeHarness() throws -> Harness {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-promotion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
        let backend = ProjectionBackend()
        let client = Client()
        // 真实生产「竖排」路径：首帧即可展示并产出 visibleSnapshot（横排还需 navigation 测量）。
        // 真实生产「竖排」路径：首帧即可展示并产出 visibleSnapshot（横排还需 navigation 测量）。
        // 组合开始会经 `readPreferences` 重读配置，因此两处都要给竖排。
        let vertical = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: vertical, readPreferences: { vertical },
            presentation: .offscreen
        )
        let bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45,
                              scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue, backend: backend)
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store)
        controller.replaceL2SettingsStore(L2SettingsStore(configStore: store))
        controller.currentClientToken = 3
        controller.lastPrivacyDecision = InputPrivacyPolicy.evaluate(bundleID: client.bundleIdentifier(),
            isSecure: false, context: nil, configuration: LingxiConfiguration())
        controller.currentL2Config = L2ConfigV2(configRevision: 1, capabilityRevision: 1, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled,
            consentRevision: 0, cloudReady: false, localModelIdentity: nil)
        return Harness(controller: controller, backend: backend, client: client, panel: panel)
    }

    private func keyEvent(_ characters: String, keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false,
                         keyCode: keyCode)!
    }

    private func makeReadiness(displayRevision: UInt64, stableID: UInt64,
                               prediction: L2PromotionTarget) -> L2PromotionReadiness {
        L2PromotionReadiness(flags: [.gateConfigured, .pending], rejection: 0, dimension: 0,
                             frameGeneration: 10, displayRevision: displayRevision,
                             stableID: stableID, target: prediction)
    }

    /// promoted 槽 + 完整 L1 稳定顺序（与 Rust `plan_slots` 一致）。
    private func makeSnapshot(displayRevision: UInt64) -> L2PromotionSnapshot {
        let stamp = L2PromotionStamp(generation: 10, compositionRevision: 1, l1Revision: 1,
                                     contextRevision: 1, remainingKeySpanStart: 0,
                                     remainingKeySpanEnd: 0, l1CandidateDigest: [1, 2, 3])
        let slots = [
            L2PromotionSlot(stableID: 9001, target: .l2Token(id: 77), aiPromoted: true),
            L2PromotionSlot(stableID: 9002, target: .l1Base(index: 0), aiPromoted: false),
            L2PromotionSlot(stableID: 9003, target: .l1Base(index: 1), aiPromoted: false),
            L2PromotionSlot(stableID: 9004, target: .l1Base(index: 2), aiPromoted: false),
            L2PromotionSlot(stableID: 9005, target: .l1Base(index: 3), aiPromoted: false),
        ]
        return L2PromotionSnapshot(frameGeneration: 10, displayRevision: displayRevision,
                                   promotedStableID: 9001, stamp: stamp, slots: slots)
    }

    @Suite @MainActor struct LocalContextPromotionTests {
        @Test func readinessRejectsUnknownAndSensitiveHostWithoutTouchingL1() throws {
            let support = PromotionControllerTests()
            for restriction in ["unknown", "sensitive", "target", "config", "disabled", "secure", "fault"] {
                let h = try support.makeHarness()
                h.backend.readiness = support.makeReadiness(displayRevision: 5, stableID: 9001,
                    prediction: .l1Base(index: 1))
                h.controller.seedDisplayForTesting(h.backend.frame())
                h.backend.installed = support.makeSnapshot(displayRevision: 5)
                switch restriction {
                case "unknown": h.controller.lastPrivacyDecision = nil
                case "sensitive": h.controller.lastPrivacyDecision = InputPrivacyPolicy.evaluate(
                    bundleID: h.client.bundleIdentifier(), isSecure: false, context: "验证码 123456",
                    configuration: LingxiConfiguration())
                case "target": h.controller.currentClientToken = 0
                case "config": h.controller.currentL2Config = nil
                case "disabled": h.controller.currentL2Config = L2ConfigV2(configRevision: 2,
                    capabilityRevision: 1, aiEnabled: false, mode: .local, continuationEnabled: false,
                    tailSlots: 2, cloudPolicy: .disabled, consentRevision: 0, cloudReady: false,
                    localModelIdentity: nil)
                case "secure": h.controller.lastSecureForTrackB = true
                default:
                    #expect(throws: CocoaError.self) {
                        try h.controller.configStore.withCloudWrite { throw CocoaError(.fileWriteNoPermission) }
                    }
                }
                let applied = h.controller.applyPendingL2Promotion(generation: 10) != nil
                let allowed = restriction == "fault"
                #expect(applied == allowed)
                #expect(h.backend.applyCalls.count == (allowed ? 1 : 0))
                #expect(h.panel.visibleSnapshot?.isPromotionProjection == allowed)
            }
        }

        private func overlayStamp() -> AIL2RequestStamp {
            let d = [UInt8](repeating: 1, count: 32)
            return AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
                generation: 2, config_revision: 1, privacy_revision: 1, composition_revision: 1,
                raw_key_digest: d, normalized_key_digest: d, remaining_key_span: .init(start: 0, end: 2),
                selected_prefix_digest: d, l1_revision: 1, l1_candidate_digest: d, engine_instance: 1,
                dictionary_epoch: 1, scheme: "quanpin", association_mode: .disabledWithoutContext,
                context_revision: 0, context_digest: d)
        }

        @Test(arguments: ["click", "space"])
        func emptyL1ReportsZeroAndKeepsSupplementExplicit(action: String) throws {
            let support = PromotionControllerTests()
            let h = try support.makeHarness()
            defer {
                h.panel.hide()
                try? FileManager.default.removeItem(at: h.controller.configStore.configurationDirectoryURL)
            }
            let coordinator = TrackBCoordinator(
                bridge: RustAIHostBridge(host: try #require(h.controller.bridge), handleEpoch: 5),
                handleEpoch: 5, provider: RecordingProvider().port, timers: ManualTimers(), clock: { 100 })
            h.controller.attachTrackBForTesting(coordinator, clientToken: 3)
            h.backend.candidates = []
            h.controller.seedDisplayForTesting(h.backend.frame())
            #expect(h.backend.rowReports.isEmpty)
            h.backend.preedit = "ni"
            h.controller.seedDisplayForTesting(h.backend.frame())
            #expect(h.backend.rowReports == [.init(generation: 10, firstRowCount: 0)])
            let candidate = AIL2WireResultCandidate(text: "倪", typed_syllables: ["ni"], normalized_syllables: ["ni"],
                continuation_syllables: [], key_span: .init(start: 0, end: 0), proof_digest: [UInt8](repeating: 0, count: 32),
                source: .l1, proof_kind: .exact, model_confidence_bps: 9000)
            let overlay = AIL2ValidatedOverlay(stamp: overlayStamp(), candidates: [candidate], tokenIDs: [73],
                l1Prefix: [], displacedL1: [], appendIndex: 0, frameGeneration: 10, associations: [])
            #expect(coordinator.publisher?.publishL2Overlay(overlay) == .displayed)
            let payload = try #require(h.panel.l2SelectionPayload(at: 0))
            #expect(h.backend.rowReports.count == 1)
            if action == "click" {
                #expect(h.controller.selectCandidate(payload: payload))
                #expect(h.controller.selectCandidate(payload: payload))
                #expect(h.backend.supplementTokens == [73])
                #expect(h.client.insertions == ["倪"])
            } else {
                _ = h.controller.handle(support.keyEvent(" ", keyCode: 49), client: h.client)
                #expect(h.backend.spaceCount == 1)
                #expect(h.backend.supplementTokens.isEmpty)
                #expect(h.client.insertions.isEmpty)
            }
        }

        @Test(arguments: [true, false])
        func emptyNotificationAppliesOnlyReadyPromotionAndClearsOrdinaryOverlay(pending: Bool) throws {
            let support = PromotionControllerTests()
            let h = try support.makeHarness()
            h.backend.preedit = "ni"
            h.controller.seedDisplayForTesting(h.backend.frame())
            let coordinator = TrackBCoordinator(
                bridge: RustAIHostBridge(host: try #require(h.controller.bridge), handleEpoch: 5),
                handleEpoch: 5, provider: RecordingProvider().port, timers: ManualTimers(), clock: { 100 })
            h.controller.attachTrackBForTesting(coordinator, clientToken: 3)
            if pending {
                h.backend.readiness = support.makeReadiness(displayRevision: 5, stableID: 9001,
                    prediction: .l1Base(index: 1))
                h.backend.installed = support.makeSnapshot(displayRevision: 5)
            }
            let stamp = overlayStamp()
            h.panel.setL2Supplements([.init(text: "旧补充", tokenID: 1, generation: 10,
                stamp: .init(requestID: 9, compositionRevision: 1, configRevision: 1, privacyRevision: 1))])
            let overlay = AIL2ValidatedOverlay(stamp: stamp, candidates: [], tokenIDs: [],
                l1Prefix: [0, 1, 2, 3], displacedL1: [], appendIndex: 4, frameGeneration: 10, associations: [])
            #expect(coordinator.publisher?.publishL2Overlay(overlay) == (pending ? .displayed : .unchanged))
            #expect(h.backend.applyCalls.count == (pending ? 1 : 0))
            #expect(h.panel.l2Supplements.isEmpty)
            #expect(h.panel.visibleSnapshot?.isPromotionProjection == pending)
        }

        @Test func productionConfigRegistersOnlyPinnedLocalIdentity() {
            var settings = L2Settings()
            settings.aiMasterEnabled = true
            settings.l2Enabled = true
            settings.provider = .local
            let config = InputController.makeL2ConfigV2(settings: settings, configRevision: 1,
                capabilityRevision: 1)
            #expect(config.localModelIdentity?.providerRevision == "onnxruntime-1.24.2-cpu-3ba85bd")
            #expect(config.localModelIdentity?.modelRevision == "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f")
            #expect(config.localModelIdentity?.promptRevision == "local-context-v1")
            settings.provider = .cloud
            #expect(InputController.makeL2ConfigV2(settings: settings, configRevision: 2,
                capabilityRevision: 2).localModelIdentity == nil)
        }
    }

    // MARK: - 用例

    func testApplyUsesReadinessAndSurfacesPromotedSlot() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)

        // 先建立一个已应用的 L1 帧（applyPendingL2Promotion 要求 generation 一致）。
        // 真实 apply(frame:) 建立 L1 帧（与生产打字后的显示帧等价）。
        h.controller.seedDisplayForTesting(h.backend.frame())

        let frame = h.controller.applyPendingL2Promotion(generation: 10)
        // apply 成功时会在内部 apply(frame:) 里推进 lastAppliedGeneration。
        XCTAssertNotNil(frame)
        XCTAssertEqual(h.backend.applyCalls.count, 1)
        XCTAssertEqual(h.backend.applyCalls.first?.stableID, 9001)
        XCTAssertEqual(h.backend.applyCalls.first?.displayRevision, 5)

        let visible = h.panel.visibleSnapshot
        XCTAssertEqual(visible?.isPromotionProjection, true)
        XCTAssertEqual(visible?.aiPromotedIndices, [0])
        XCTAssertEqual(visible?.stableID(forAbsolute: 0), 9001)
        XCTAssertEqual(visible?.stableID(forAbsolute: 1), 9002)
        // 投影载荷是独立域，绝不回落 legacy L1。
        let payload = visible?.payload(forAbsolute: 1)
        XCTAssertEqual(payload?.isPromotion, true)
        XCTAssertEqual(payload?.promotionIdentity?.stableID, 9002)
    }

    func testReadinessWithoutGateDoesNotApply() throws {
        let h = try makeHarness()
        h.backend.readiness = nil
        XCTAssertTrue(h.controller.handle(keyEvent("n", keyCode: 45), client: h.client))
        let before = h.panel.visibleSnapshot

        XCTAssertNil(h.controller.applyPendingL2Promotion(generation: h.backend.generation - 1))
        XCTAssertEqual(h.backend.applyCalls.count, 0)
        // L1 展示不变。
        XCTAssertEqual(h.panel.visibleSnapshot?.generation, before?.generation)
        XCTAssertEqual(h.panel.visibleSnapshot?.isPromotionProjection, false)
    }

    func testSpaceAndSlotShareSamePromotionStableID() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)
        // 生产上 L2.B 置换投影必然骑在活的组合上（没有组合就没有 L1 候选列表），
        // 而空格 / 回车在「无组合」时属于客户端编辑。fixture 必须给出活组合，
        // 否则空格会被交还客户端，测不到 AI 浮层的空格语义。
        h.backend.preedit = "ni"
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertNotNil(h.controller.applyPendingL2Promotion(generation: 10))

        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let highlighted = try XCTUnwrap(visible.payload(forHighlight: visible.highlight))

        // 数字 / 鼠标槽位与 Space 高亮共用同一可见身份。
        let slotPayload = try XCTUnwrap(visible.payload(forAbsolute: visible.highlight))
        XCTAssertEqual(slotPayload.promotionIdentity?.stableID,
                       highlighted.promotionIdentity?.stableID)

        XCTAssertTrue(h.controller.handle(keyEvent(" ", keyCode: 49), client: h.client))
        XCTAssertEqual(h.backend.selectTargetCalls.count, 1)
        XCTAssertEqual(h.backend.selectTargetCalls.first?.stableID,
                       highlighted.promotionIdentity?.stableID)
        XCTAssertEqual(h.backend.selectionIntents, [.passive], "Direct Space must stay passive through projection routing")
        // 绝不产生 L1 Select。
        XCTAssertTrue(h.backend.processSelectIndices.isEmpty)
    }

    func testNumberAndMouseSlotRouteThroughPromotionTarget() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertNotNil(h.controller.applyPendingL2Promotion(generation: 10))

        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        let payload = try XCTUnwrap(visible.payload(forAbsolute: 2))
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.backend.selectTargetCalls.count, 1)
        // 显示绝对下标 2 = 投影槽 [promoted, l1(0), l1(1), …] 的第 3 项。
        XCTAssertEqual(h.backend.selectTargetCalls.first?.stableID, 9003)
        XCTAssertEqual(h.backend.selectionIntents, [.explicit])
        XCTAssertTrue(h.backend.processSelectIndices.isEmpty)
    }

    func testInstalledProjectionSurvivesFirstRowCountChange() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertNotNil(h.controller.applyPendingL2Promotion(generation: 10))

        // 真实布局回调：promoted 长词改变首行宽度 ⇒ 首行 L1 条数变化。
        h.controller.panelDidApplyLayout(CandidateLayoutReport(generation: 10, firstRowCount: 4))
        h.controller.panelDidApplyLayout(CandidateLayoutReport(generation: 10, firstRowCount: 2))

        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        XCTAssertTrue(visible.isPromotionProjection)
        XCTAssertEqual(visible.stableID(forAbsolute: 0), 9001)
        XCTAssertEqual(visible.aiPromotedIndices, [0])
        // 主词未被跳、身份仍可选：按下 promoted 槽 → 仍走 selectL2PromotionTarget。
        let payload = try XCTUnwrap(visible.payload(forAbsolute: 0))
        XCTAssertTrue(payload.isPromotion)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.backend.selectTargetCalls.first?.stableID, 9001)
    }

    func testExpiredPromotionTargetConsumesWithoutL1Select() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertNotNil(h.controller.applyPendingL2Promotion(generation: 10))

        let visible = try XCTUnwrap(h.panel.visibleSnapshot)
        h.backend.selectFailure = BridgeError(status: BridgeStatus.staleResult,
                                              stage: BridgeStage.event, detail: "expired")
        let payload = try XCTUnwrap(visible.payload(forAbsolute: 0))

        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.backend.selectTargetCalls.count, 1)
        // 过期消费：没有 L1 Select、没有提交。
        XCTAssertTrue(h.backend.processSelectIndices.isEmpty)
        XCTAssertNil(h.backend.commit)
    }

    func testEnterStaysRawWithProjectionInstalled() throws {
        let h = try makeHarness()
        h.backend.readiness = makeReadiness(displayRevision: 5, stableID: 9001,
                                            prediction: .l2Token(id: 77))
        h.backend.installed = makeSnapshot(displayRevision: 5)
        // 同上：置换投影生产上必然骑在活组合上，回车才归 IME（提交原始编码）。
        h.backend.preedit = "ni"
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertNotNil(h.controller.applyPendingL2Promotion(generation: 10))
        XCTAssertEqual(h.panel.visibleSnapshot?.isPromotionProjection, true)

        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: 0, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false,
                                     keyCode: 36)!
        _ = h.controller.handle(enter, client: h.client)
        XCTAssertEqual(h.backend.enterCount, 1)
        XCTAssertTrue(h.backend.selectTargetCalls.isEmpty)
    }

    func testClearLearningStatisticsRejectsActiveComposition() throws {
        let h = try makeHarness()
        h.backend.preedit = "n"
        h.controller.seedDisplayForTesting(h.backend.frame())
        XCTAssertThrowsError(try h.controller.clearLearningStatistics())
        XCTAssertEqual(h.backend.clearCalls, 0)
    }

    func testClearLearningStatisticsAppliesReturnedFrame() throws {
        let h = try makeHarness()
        let frame = try h.controller.clearLearningStatistics()
        XCTAssertEqual(h.backend.clearCalls, 1)
        XCTAssertEqual(frame.generation, h.backend.generation)
        XCTAssertEqual(frame.persistHint, 0)
    }

    func testSupplementFilterDropsPromotedTokenAndText() {
        let stamp = L2SelectionStamp(requestID: 1, compositionRevision: 1,
                                     configRevision: 1, privacyRevision: 1)
        let all = [
            L2SupplementCandidate(text: "你", tokenID: 77, generation: 10, stamp: stamp),
            L2SupplementCandidate(text: "拟", tokenID: 78, generation: 10, stamp: stamp),
            L2SupplementCandidate(text: "尼", tokenID: 79, generation: 10, stamp: stamp),
        ]
        XCTAssertEqual(InputController.filterL2Supplements(all, excludingPromotedToken: 77,
                                                           promotedText: nil).map(\.tokenID), [78, 79])
        XCTAssertEqual(InputController.filterL2Supplements(all, excludingPromotedToken: nil,
                                                           promotedText: "尼").map(\.tokenID), [77, 78])
    }
}
