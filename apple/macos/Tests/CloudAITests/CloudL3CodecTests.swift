import AIHostBridge
import Foundation
import HostSupport
import Testing
@testable import CloudAI

// MARK: - 测试工具

private func digest(_ byte: UInt8 = 0xAB) -> [UInt8] {
    [UInt8](repeating: byte, count: 32)
}

private func l3Request(providerScope: String = CloudL2Gatekeeper.byokL3Scope,
                       expectedText: String = "你好") -> AIL3Request {
    AIL3Request(requestID: 1, deadline: 1000, mode: 3, schemaVersion: 1,
                correctionKind: "typo_only", expectedText: expectedText,
                expectedUTF8Digest: digest(), sentenceLengthScalars: 2,
                providerScope: providerScope)
}

/// 把内层相对纠正 JSON 包进 OpenAI chat-completion wrapper。
private func openAIWrapper(inner: [String: Any]) -> Data {
    let innerData = try! JSONSerialization.data(withJSONObject: inner)
    let innerString = String(data: innerData, encoding: .utf8)!
    let wrapper: [String: Any] = [
        "choices": [["finish_reason": "stop",
                     "message": ["role": "assistant", "content": innerString]]]
    ]
    return try! JSONSerialization.data(withJSONObject: wrapper)
}

private func validRelativeInner() -> [String: Any] {
    ["schema_version": 1, "correction_kind": "typo_only",
     "replacement_text": "尼好",
     "edits": [["relative_utf16_start": 0, "relative_utf16_end": 1,
                "expected_text": "你", "replacement_text": "尼"]]]
}

private func byokFacts(secureInput: Bool = false) -> CloudL2Facts {
    var f = CloudL2Facts(aiMasterEnabled: true, l2Enabled: true, l2Provider: .byok,
                         l2AssociationEnabled: false, l2ReplacementSlots: 2, l3Provider: .byok,
                         l3AutoSentenceCorrection: true,
                         l3AutoConsent: L3AutoConsent(origin: "https://api.deepseek.com",
                                                      policyRevision: 1,
                                                      fieldScope: CloudL2Gatekeeper.byokL3Scope,
                                                      granted: true),
                         byokReauthRequired: false, secureInputActive: secureInput)
    f.targetConfigured = true
    return f
}

// MARK: - BYOK L3 codec（encodeL3 / decodeL3）

@Suite struct CloudL3CodecTests {
    @Test func encodeL3BodyIsRelativeAndOmitsIdentity() throws {
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        let body = try CloudL2Codec.encodeL3(l3Request(), configuration: config)
        let text = String(data: body, encoding: .utf8)!
        #expect(text.contains("correction_kind"))
        #expect(text.contains("expected_utf8_digest"))
        // 绝对范围 / 身份 / generation / provider proof 一律不得出现。
        #expect(!text.contains("source_sentence_id"))
        #expect(!text.contains("utf16_range"))
        #expect(!text.contains("generation"))
        #expect(!text.contains("document_identity"))
        #expect(!text.contains("provider_proof"))
    }

    @Test func encodeL3RejectsEmptyTextAndBadDigest() throws {
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        #expect(throws: CloudL2CodecError.encodingFailed) {
            _ = try CloudL2Codec.encodeL3(
                AIL3Request(requestID: 1, deadline: 1000, mode: 3, schemaVersion: 1,
                            correctionKind: "typo_only", expectedText: "",
                            expectedUTF8Digest: digest(), sentenceLengthScalars: 0,
                            providerScope: CloudL2Gatekeeper.byokL3Scope),
                configuration: config)
        }
        #expect(throws: CloudL2CodecError.encodingFailed) {
            _ = try CloudL2Codec.encodeL3(
                AIL3Request(requestID: 1, deadline: 1000, mode: 3, schemaVersion: 1,
                            correctionKind: "typo_only", expectedText: "你好",
                            expectedUTF8Digest: [1, 2, 3], sentenceLengthScalars: 2,
                            providerScope: CloudL2Gatekeeper.byokL3Scope),
                configuration: config)
        }
    }

    @Test func decodeL3RoundTripsRelativeResponse() throws {
        let request = l3Request()
        let result = try CloudL2Codec.decodeL3(openAIWrapper(inner: validRelativeInner()),
                                               request: request)
        #expect(result.replacementText == "尼好")
        #expect(result.edits.count == 1)
        #expect(result.edits[0].relativeUTF16Start == 0)
        #expect(result.edits[0].relativeUTF16End == 1)
        #expect(result.edits[0].expectedText == "你")
        #expect(result.edits[0].replacementText == "尼")
        // digest 绑定自 retained request，不信任模型回显。
        #expect(result.expectedUTF8Digest == request.expectedUTF8Digest)
    }

    @Test func decodeL3RejectsAbsoluteRangeField() {
        let request = l3Request()
        var inner = validRelativeInner()
        inner["edits"] = [["absolute_start": 0, "absolute_end": 1,
                           "expected_text": "你", "replacement_text": "尼"]]
        #expect(throws: (any Error).self) {
            _ = try CloudL2Codec.decodeL3(openAIWrapper(inner: inner), request: request)
        }
    }

    @Test func decodeL3RejectsOversizeReplacement() {
        let request = l3Request()
        var inner = validRelativeInner()
        // 1025 个汉字 = 3075 bytes ≤ 4096，但 1025 scalars > 1024 → 触发 innerL3ReplacementOversize。
        inner["replacement_text"] = String(repeating: "好", count: 1025)
        #expect(throws: CloudL2CodecError.innerL3ReplacementOversize) {
            _ = try CloudL2Codec.decodeL3(openAIWrapper(inner: inner), request: request)
        }
    }

    @Test func decodeL3RejectsOversizeEditText() {
        let request = l3Request()
        var inner = validRelativeInner()
        // nested edit 的 expected_text/replacement_text 各上限 4 bytes（单字）；"你好" 6 bytes → 拒绝。
        inner["edits"] = [["relative_utf16_start": 0, "relative_utf16_end": 2,
                           "expected_text": "你好", "replacement_text": "尼"]]
        #expect(throws: CloudL2CodecError.innerL3EditOversize) {
            _ = try CloudL2Codec.decodeL3(openAIWrapper(inner: inner), request: request)
        }
    }

    @Test func decodeL3RejectsTooManyEdits() {
        let request = l3Request()
        var inner = validRelativeInner()
        inner["edits"] = [
            ["relative_utf16_start": 0, "relative_utf16_end": 1, "expected_text": "你", "replacement_text": "尼"],
            ["relative_utf16_start": 1, "relative_utf16_end": 2, "expected_text": "好", "replacement_text": "浩"],
            ["relative_utf16_start": 2, "relative_utf16_end": 3, "expected_text": "啊", "replacement_text": "阿"]
        ]
        #expect(throws: CloudL2CodecError.innerL3TooManyEdits) {
            _ = try CloudL2Codec.decodeL3(openAIWrapper(inner: inner), request: request)
        }
    }

    @Test func decodeL3RejectsMissingEdits() {
        let request = l3Request()
        var inner = validRelativeInner()
        inner.removeValue(forKey: "edits")
        #expect(throws: CloudL2CodecError.innerL3EditsNotArray) {
            _ = try CloudL2Codec.decodeL3(openAIWrapper(inner: inner), request: request)
        }
    }
}

// MARK: - CloudL2Gatekeeper（canonical scope + L3 发送门）

@Suite @MainActor struct CloudL3GateTests {
    @Test func canonicalL3Scope() {
        let gate = CloudL2Gatekeeper()
        #expect(gate.canonicalL3Scope(for: .byok) == CloudL2Gatekeeper.byokL3Scope)
        #expect(gate.canonicalL3Scope(for: .officialCloud) == CloudL2Gatekeeper.officialL3Scope)
        #expect(gate.canonicalL3Scope(for: .local) == "")
        #expect(gate.canonicalL3Scope(for: .followsL2) == "")
    }

    @Test func l3AdmissibleRejectsWithoutConsent() {
        let gate = CloudL2Gatekeeper()
        var f = byokFacts()
        f.l3AutoConsent = nil
        gate.update(facts: f, configuration: nil)
        #expect(!gate.l3Admissible(platformAllowsL3: true))
    }

    @Test func l3AdmissibleRejectsIosV1AndSecureInput() {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: byokFacts(), configuration: nil)
        #expect(gate.l3Admissible(platformAllowsL3: true))
        // iOS v1 无 L3 host capability → platformAllowsL3=false 永不允许。
        #expect(!gate.l3Admissible(platformAllowsL3: false))
        // 安全输入 → 拒绝。
        gate.update(facts: byokFacts(secureInput: true), configuration: nil)
        #expect(!gate.l3Admissible(platformAllowsL3: true))
    }

    @Test func startL3DedicatedRejectsL2ScopeConsent() throws {
        let gate = CloudL2Gatekeeper()
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        var f = byokFacts()
        // 授权记录 fieldScope 错误地用了 L2 scope —— 不得复用。
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudL2Gatekeeper.byokL2Scope, granted: true)
        gate.update(facts: f, configuration: config)
        #expect(throws: CloudL2CodecError.evidenceChanged) {
            _ = try gate.startL3Dedicated(configuration: config, request: l3Request(),
                                          body: Data([1]), apiKey: "k",
                                          transport: CloudL2Transport())
        }
    }

    @Test func startL3DedicatedRejectsOriginMismatch() throws {
        let gate = CloudL2Gatekeeper()
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        var f = byokFacts()
        f.l3AutoConsent = L3AutoConsent(origin: "https://evil.example", policyRevision: 1,
                                        fieldScope: CloudL2Gatekeeper.byokL3Scope, granted: true)
        gate.update(facts: f, configuration: config)
        #expect(throws: CloudL2CodecError.evidenceChanged) {
            _ = try gate.startL3Dedicated(configuration: config, request: l3Request(),
                                          body: Data([1]), apiKey: "k",
                                          transport: CloudL2Transport())
        }
    }

    @Test func startL3DedicatedRejectsSecureInput() throws {
        let gate = CloudL2Gatekeeper()
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        gate.update(facts: byokFacts(secureInput: true), configuration: config)
        #expect(throws: CloudL2CodecError.evidenceChanged) {
            _ = try gate.startL3Dedicated(configuration: config, request: l3Request(),
                                          body: Data([1]), apiKey: "k",
                                          transport: CloudL2Transport())
        }
    }

    @Test func startL3DedicatedRejectsDeniedConsent() throws {
        let gate = CloudL2Gatekeeper()
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        var f = byokFacts()
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudL2Gatekeeper.byokL3Scope, granted: false)
        gate.update(facts: f, configuration: config)
        #expect(throws: CloudL2CodecError.evidenceChanged) {
            _ = try gate.startL3Dedicated(configuration: config, request: l3Request(),
                                          body: Data([1]), apiKey: "k",
                                          transport: CloudL2Transport())
        }
    }

    @Test func startL3DedicatedAllowsL2DisabledWhenL3Authorized() throws {
        let gate = CloudL2Gatekeeper()
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        var f = byokFacts()
        f.l2Enabled = false
        gate.update(facts: f, configuration: config)
        let (id, task) = try gate.startL3Dedicated(configuration: config, request: l3Request(),
                                                   body: Data([1]), apiKey: "k",
                                                   transport: CloudL2Transport())
        #expect(!id.uuidString.isEmpty)
        task.cancel()
    }
}
