import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

/// 旧 cloud 三字段事实不是新 cloud 同意；实际 URLSession 发送/取消见 CloudL2EnvelopeTests。
@MainActor
final class CloudGatekeeperTests: XCTestCase {
    private func facts() -> CloudFacts {
        CloudFacts(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
            l2AssociationEnabled: true, l2ReplacementSlots: 2,
            l3AutoSentenceCorrection: true, l3AutoConsent: nil, secureInputActive: false)
    }

    func testDefaultStateAndCloudMode() {
        let gate = CloudGatekeeper()
        XCTAssertFalse(gate.isAdmissible())
        gate.update(facts: CloudFacts(aiEnabled: true, secureInputActive: false, mode: .cloud), configuration: nil)
        XCTAssertTrue(gate.isAdmissible(), "统一 cloud 模式由显式的 L2 与安全闸控制")
    }

    func testExplicitNewPolicyAndEveryIndependentGate() {
        let gate = CloudGatekeeper()
        let enabled = facts()
        gate.update(facts: enabled, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud, requireAssociation: true))
        var secure = enabled; secure.secureInputActive = true
        var masterOff = enabled; masterOff.aiMasterEnabled = false
        var l2Off = enabled; l2Off.l2Enabled = false
        var local = enabled; local.provider = .local
        for f in [secure, masterOff, l2Off, local] {
            gate.update(facts: f, configuration: nil)
            XCTAssertFalse(gate.isAdmissible())
        }
    }

    func testProviderAndAssociationGatesDoNotGrantL3() {
        let gate = CloudGatekeeper()
        var f = facts(); f.l2AssociationEnabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(requireAssociation: false))
        XCTAssertFalse(gate.l2Admissible(requireAssociation: true))
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: true))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: false))
    }

    func testL3AdmissibleIndependentOfL2Enabled() {
        let gate = CloudGatekeeper()
        var f = facts()
        f.provider = .cloud
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudGatekeeper.cloudL3Scope, granted: true)
        f.l2Enabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l3Admissible(platformAllowsL3: true), "L2 可关闭但已授权 L3 仍可独立运行")
        XCTAssertFalse(gate.l2Admissible(), "L2 上行仍受 l2Enabled 闸")
    }

    func testLegacyInitNeverEnablesL3EvenWithConsent() {
        let gate = CloudGatekeeper()
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: true), "默认事实不得开启 L3")
        var f = CloudFacts(aiEnabled: true, secureInputActive: false, mode: .cloud)
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudGatekeeper.cloudL3Scope, granted: true)
        gate.update(facts: f, configuration: nil)
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: true),
                       "兼容 init 的 l3AutoSentenceCorrection 默认 false：必须显式开关 + 有效 consent")
        f.l3AutoSentenceCorrection = true
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l3Admissible(platformAllowsL3: true), "显式开关 + consent 才放行")
    }

    /// 生产 L2 语义上下文：`association_mode == .enabled` 只表示「携带 context」，
    /// 有界词组延伸共享当前 L2 候选通道，不创建独立 association UI。
    func testLegacyMacConsentRequiresEquivalentRequestPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let origin = CloudL2Configuration.defaultOrigin
        let sentence = AIL3Request(requestID: 1, deadline: UInt64.max, mode: 1, schemaVersion: 1,
            correctionKind: "sentence", expectedText: "明天开会", expectedUTF8Digest: [UInt8](repeating: 1, count: 32),
            sentenceLengthScalars: 4, providerScope: CloudGatekeeper.cloudL3Scope)
        for suffix in ["", "/", "/v1", "/v1/", "/v1/chat/completions", "/chat/completions", "/v1/chat/completions/"] {
            let equivalent = !suffix.contains("completions")
            var legacy = LingxiConfiguration()
            legacy.aiEnabled = true
            legacy.provider = .cloud
            legacy.l2Enabled = true
            legacy.l3AutoSentenceCorrection = true
            legacy.cloudEndpoint = origin + suffix
            legacy.cloudApiKey = "fixture"
            legacy.l2Consent = L2ConsentRecord(origin: origin, policyRevision: 1,
                fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
            legacy.l3AutoConsent = L3AutoConsent(origin: origin, policyRevision: 2,
                fieldScope: CloudGatekeeper.cloudL3Scope, granted: true)
            try store.save(legacy)
            var saved = try store.load()
            XCTAssertEqual(saved.cloudApiKey, "fixture")
            let requested = try CloudL2Configuration(endpoint: saved.cloudEndpoint, model: saved.cloudModel, epoch: 1)
            let gate = CloudGatekeeper(configStore: store)
            var state = facts()
            state.targetConfigured = true
            state.configRevision = 1
            state.l2Consent = saved.candidateConsent
            state.l3AutoConsent = saved.l3AutoConsent
            gate.update(facts: state, configuration: requested)
            XCTAssertEqual(gate.permitsL2(requested, key: "fixture"), equivalent, suffix)
            XCTAssertEqual(gate.permitsL3(requested, request: sentence, key: "fixture"), equivalent, suffix)
            // Cancel any admitted ticket synchronously on MainActor, including on regression.
            let l2 = try? gate.startCloud(configuration: requested, request: Self.contextRequest(["明天开会"]),
                body: Data([1]), apiKey: "fixture", transport: CloudL2Transport(), clock: { 1 })
            l2?.1.cancel()
            XCTAssertEqual(l2 != nil, equivalent, suffix)
            let l3 = try? gate.startCloud(configuration: requested, request: sentence,
                body: Data([1]), apiKey: "fixture", transport: CloudL2Transport())
            l3?.1.cancel()
            XCTAssertEqual(l3 != nil, equivalent, suffix)
            let rewritten = equivalent ? requested.completionsURL.absoluteString : origin + "/v1"
            try saved.updateCloud(endpoint: rewritten, model: saved.cloudModel, key: .set("replacement"))
            try store.save(saved)
            let reloaded = try store.load()
            XCTAssertEqual(reloaded.l2Consent != nil, equivalent, suffix)
            XCTAssertEqual(reloaded.l3AutoConsent != nil, equivalent, suffix)
            XCTAssertEqual(reloaded.l3AutoCorrectionEffective, equivalent, suffix)
        }
    }

    func testContextOnlyRequestAdmitsWithBoundedAssociationCapability() throws {
        let gate = CloudGatekeeper()
        var f = facts()
        f.l2AssociationEnabled = true
        f.targetConfigured = true
        f.configRevision = 1
        f.l2Consent = L2Consent(origin: "https://api.deepseek.com", policyRevision: 1,
                                fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com/v1",
                                              model: "deepseek-chat", epoch: 1)
        gate.update(facts: f, configuration: config)

        let request = Self.contextRequest(["明天开会"])
        XCTAssertEqual(request.payload.association_mode, .enabled)
        XCTAssertNotNil(request.payload.context, "context-present 请求必须携带已授权上下文")
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud, requireAssociation: false),
                      "生产不再要求 association capability")
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud, requireAssociation: true),
                      "有 bounded continuation 能力的生产事实应允许 context gate")
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).isEmpty,
                      "正常聊天上下文不触发敏感拦截")
    }

    /// 敏感上下文不得进入 L2 传输：gate 在创建 Task 之前拒绝。
    func testSensitiveContextIsRejectedBeforeTransport() throws {
        let gate = CloudGatekeeper()
        var f = facts()
        f.targetConfigured = true
        f.configRevision = 1
        f.l2Consent = L2Consent(origin: "https://api.deepseek.com", policyRevision: 1,
                                fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com/v1",
                                              model: "deepseek-chat", epoch: 1)
        gate.update(facts: f, configuration: config)

        for text in ["Bearer sk-abc123", "密码 hunter2", "4111 1111 1111 1111"] {
            XCTAssertFalse(CloudGatekeeper.sensitiveKinds(in: Self.contextRequest([text])).isEmpty,
                           "敏感上下文必须在 L2 发送前命中: \(text)")
        }
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: Self.contextRequest(["明天开会"])).isEmpty)
    }

    /// 历史敏感文本在进入请求前由 UserHistoryContext 过滤，当前输入字段仍由 gate 拒绝。
    func testCurrentL2FieldsRemainRejectedBeforeTransport() throws {
        let candidate = AIL2BoundedLocalCandidate(text: "密码 hunter2",
            normalized_syllables: ["mi"], key_span: .init(start: 0, end: 2),
            source_digest: [UInt8](repeating: 1, count: 32))
        XCTAssertFalse(CloudGatekeeper.sensitiveKinds(
            in: Self.contextRequest([], normalizedPinyin: "密码")).isEmpty)
        XCTAssertFalse(CloudGatekeeper.sensitiveKinds(
            in: Self.contextRequest([], selectedPrefix: "密码 hunter2")).isEmpty)
        XCTAssertFalse(CloudGatekeeper.sensitiveKinds(
            in: Self.contextRequest([], l1Preview: [candidate])).isEmpty)
    }

    /// 与 Rust `L2RequestStamp` 同形的 context-present 请求。
    private static func contextRequest(_ segments: [String],
                                       normalizedPinyin: String = "ni",
                                       selectedPrefix: String = "",
                                       l1Preview: [AIL2BoundedLocalCandidate] = []) -> AIL2Request {
        let digest = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1,
            composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin",
            association_mode: .enabled, context_revision: 1, context_digest: digest)
        let context = AIL2ContextRecord(segments: segments.enumerated().map {
            AIL2ContextSegment(segment_id: UInt64($0.offset + 1), text: $0.element)
        })
        let payload = AIL2ProviderRequest(
            schema_version: 1, scheme: "quanpin", normalized_pinyin: normalizedPinyin,
            selected_prefix: selectedPrefix, remaining_key_digest: digest,
            association_mode: .enabled, context: context, l1_preview: l1Preview)
        return AIL2Request(request_id: 9, generation: 2, deadline_ms: 1000,
                           privacy: .cloud, stamp: stamp, payload: payload)
    }

    func testInvalidateDoesNotInventOrEraseConsent() {
        let gate = CloudGatekeeper()
        gate.update(facts: facts(), configuration: nil)
        gate.invalidateAll()
        XCTAssertTrue(gate.isAdmissible(), "物理取消与授权记录是不同事实")
        gate.update(facts: CloudFacts(aiEnabled: false, secureInputActive: false, mode: .local), configuration: nil)
        XCTAssertFalse(gate.isAdmissible())
    }
    func testCloudEndpointVectors() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-endpoints.tsv")
        for (index, row) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated() {
            let fields = row.split(separator: "\t").map(String.init)
            let raw = fields[0], expected = fields[1] == "-" ? nil : fields[1]
            let matches = (try? CloudL2Configuration(endpoint: raw, model: "test", epoch: 1).completionsURL.absoluteString) == expected
            XCTAssertTrue(matches, "vector \(index)")
        }
    }
}
