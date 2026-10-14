import AIHostBridge
import AIProvider
import CryptoKit
import Foundation
import XCTest

/// 冻结案例（`core/tools/experiments/track_b_cases.json`）的 Swift 侧视图。
private struct QualityCases: Decodable {
    struct Criteria: Decodable {
        let max_chars: Int
        let topic_any: [String]
    }
    struct Case: Decodable {
        let id: String
        let context: String
        let keys: String
        let expected_top1: String
        let continuation: Criteria
    }
    struct Vector: Decodable {
        let `case`: String
        let text: String
        let passes: Bool
    }
    let continuation_threshold: Int
    let cases: [Case]
    let criteria_vectors: [Vector]

    /// 首测前冻结的案例文件 SHA-256（与 Python 测试固化的 canonical 摘要同一次冻结）。
    static let frozenFileSHA256 = "3d323704d60c08e74b8f25c7768926d1aa94cb3f1d097db1a5b80df85cd0eeea"

    static func data() throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("core/tools/experiments/track_b_cases.json")
        guard let data = try? Data(contentsOf: url) else {
            XCTFail("冻结案例文件缺失：\(url.lastPathComponent)")
            throw CocoaError(.fileNoSuchFile)
        }
        return data
    }

    static func load() throws -> QualityCases {
        try JSONDecoder().decode(QualityCases.self, from: data())
    }
}

/// 逐例分类：只有 Provider 成功且满足预冻结标准才算 pass；不可用/失败/繁忙/取消一律 fallback。
private enum QualityOutcome: Equatable {
    case pass, fail, fallback
}

private enum ContinuationQuality {
    static func classify(_ result: AIProviderResult, case item: QualityCases.Case) -> QualityOutcome {
        guard result.status == .success, case let .continuation(text) = result.output else { return .fallback }
        return passes(text, case: item) ? .pass : .fail
    }

    /// 与 `track_b_bench.continuation_passes` 同一标准：非空、≤max_chars、不重复已提交前缀、无联系方式/
    /// 长号码（含分隔）、命中主题词。长度按 Unicode 标量计（与 Python `len` 一致），由共享向量校验对齐。
    static func passes(_ text: String, case item: QualityCases.Case) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= item.continuation.max_chars,
              !trimmed.unicodeScalars.starts(with: item.expected_top1.unicodeScalars),
              trimmed.range(of: #"[A-Za-z0-9._%+-]+@|https?://|(?:\d[\s-]?){7,}"#, options: .regularExpression) == nil
        else { return false }
        return item.continuation.topic_any.contains { trimmed.contains($0) }
    }

    static func request(_ item: QualityCases.Case, index: Int) -> OwnedContinuationRequest {
        let candidate = AICandidate(stable_id: UInt64(index + 1), base_index: 0,
                                    key_span: UInt32(item.keys.utf8.count), kind: .word, text: item.expected_top1)
        let anchor = AIFullSpanAnchor(candidate: candidate, phonetic_len: UInt32(item.keys.utf8.count),
            marked_range: AIUtf16Span(location: 0, length: UInt64(item.keys.utf16.count)),
            expected_preedit: item.keys, expected_commit: item.expected_top1)
        let identity = AIIdentity(session_id: 1, generation: 2, request_id: UInt64(index + 1), cohort_id: 1,
            client_token: 3, activation_token: 4, input_epoch: 2, composition_revision: 1, context_revision: 1,
            candidate_revision: 1, publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 0, apply_nonce: 0)
        return OwnedContinuationRequest(stamp: AIRequestStamp(handle_epoch: 1, identity: identity),
            payload: AIContinuationProviderRequest(anchor: anchor,
                context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: item.context)])))
    }
}

/// 预设回答的端侧模型替身：只用于验证报告分类，不代表 native 质量。
private struct ScriptedBackend: FoundationModelBackend {
    enum Reply: Sendable { case text(String), unavailable, failure }
    let reply: Reply

    func isAvailable() async -> Bool {
        if case .unavailable = reply { return false }
        return true
    }

    func respond(instructions: String, prompt: String) async throws -> String {
        switch reply {
        case let .text(text): return text
        case .unavailable, .failure: throw CocoaError(.featureUnsupported)
        }
    }
}

/// Task 8：冻结 30 例的续写质量门与报告分类。mock 只证明分类；native 质量需用户授权的平台 checkpoint。
final class ContinuationQualityTests: XCTestCase {
    func testThirtyCasesAreFrozenWithThePredeclaredThreshold() throws {
        let digest = SHA256.hash(data: try QualityCases.data()).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, QualityCases.frozenFileSHA256, "案例在首测后被修改")
        let cases = try QualityCases.load()
        XCTAssertEqual(cases.cases.count, 30)
        XCTAssertEqual(Set(cases.cases.map(\.id)).count, 30)
        XCTAssertEqual(cases.continuation_threshold, 27)
    }

    func testProviderOutcomesAreClassifiedAsPassFailOrFallback() async throws {
        let cases = try QualityCases.load()
        var outcomes: [QualityOutcome] = []
        for (index, item) in cases.cases.enumerated() {
            let reply: ScriptedBackend.Reply
            switch index % 4 {
            case 0: reply = .text(item.continuation.topic_any[0])
            case 1: reply = .text(item.expected_top1 + item.continuation.topic_any[0])
            case 2: reply = .unavailable
            default: reply = .failure
            }
            let provider = AppleFoundationModelsProvider(backend: ScriptedBackend(reply: reply), slot: LocalModelSlot())
            let result = await provider.continueText(ContinuationQuality.request(item, index: index))
            outcomes.append(ContinuationQuality.classify(result, case: item))
        }
        XCTAssertEqual(outcomes.filter { $0 == .pass }.count, 8)
        XCTAssertEqual(outcomes.filter { $0 == .fail }.count, 8, "重复已提交前缀不满足标准")
        XCTAssertEqual(outcomes.filter { $0 == .fallback }.count, 14, "不可用与失败是 fallback，不是 pass")
    }

    func testScriptedAnswersMeetingTheCriteriaAllClassifyAsPass() async throws {
        let cases = try QualityCases.load()
        var passed = 0
        for (index, item) in cases.cases.enumerated() {
            let provider = AppleFoundationModelsProvider(
                backend: ScriptedBackend(reply: .text(item.continuation.topic_any[0])), slot: LocalModelSlot())
            let result = await provider.continueText(ContinuationQuality.request(item, index: index))
            if ContinuationQuality.classify(result, case: item) == .pass { passed += 1 }
        }
        XCTAssertEqual(passed, 30, "报告器在全部满足标准的 mock 回答下计满（只证明分类链路，不代表 native 质量）")
    }

    func testSharedCriteriaVectorsMatchThePythonReporter() throws {
        let cases = try QualityCases.load()
        let byId = Dictionary(uniqueKeysWithValues: cases.cases.map { ($0.id, $0) })
        XCTAssertGreaterThanOrEqual(cases.criteria_vectors.count, 5)
        for vector in cases.criteria_vectors {
            let item = try XCTUnwrap(byId[vector.case])
            XCTAssertEqual(ContinuationQuality.passes(vector.text, case: item), vector.passes, vector.text)
        }
    }

    /// native 质量测量：仅在用户另行授权、显式设置 LINGXI_NATIVE_FM_QUALITY=1 时运行；默认跳过。
    func testNativeFoundationModelsQualityRequiresExplicitAuthorization() async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_NATIVE_FM_QUALITY"] == "1" else {
            throw XCTSkip("native Apple Foundation Models 质量测量需用户单独授权（LINGXI_NATIVE_FM_QUALITY=1）")
        }
        let cases = try QualityCases.load()
        var passed = 0
        var fallbacks = 0
        for (index, item) in cases.cases.enumerated() {
            let provider = AppleFoundationModelsProvider(backend: SystemFoundationModelBackend(), slot: LocalModelSlot())
            let result = await provider.continueText(ContinuationQuality.request(item, index: index))
            switch ContinuationQuality.classify(result, case: item) {
            case .pass: passed += 1
            case .fallback: fallbacks += 1
            case .fail: break
            }
        }
        XCTAssertEqual(fallbacks, 0, "FM 不可用属于 fallback，不能算质量通过")
        XCTAssertGreaterThanOrEqual(passed, cases.continuation_threshold)
    }
}

/// 修改 helper 可见性前锁定全部原请求的独立快照；fixture 缺失时必须真实 RED。
final class OriginalRequestPreVisibilitySnapshotTests: XCTestCase {
    func testOriginalRequestSnapshotMatchesApprovedFixture() throws {
        let cases = try QualityCases.load()
        let records = cases.cases.enumerated().map { RequestSnapshotRecord(ContinuationQuality.request($1, index: $0)) }
        XCTAssertEqual(records.count, 30)
        XCTAssertEqual(Set(records.map { $0.stamp.identity.request_id }).count, 30)
        let fixture = try loadRequestSnapshotFixture()
        let pins = try RequestSnapshotPin.load()
        XCTAssertEqual(records, fixture)
        XCTAssertEqual(try originalRequestDigest(records: records), pins.requestSnapshotSHA)
        XCTAssertEqual(try records.map { try requestDigest($0) }, pins.requestDigests)
        let mutatedAnchor = RequestSnapshotRecord.Anchor(
            candidate: records[0].anchor.candidate, phonetic_len: records[0].anchor.phonetic_len,
            marked_range: records[0].anchor.marked_range, expected_preedit: records[0].anchor.expected_preedit,
            expected_commit: "变更")
        var mutated = records
        mutated[0] = RequestSnapshotRecord(stamp: records[0].stamp, anchor: mutatedAnchor, context: records[0].context)
        XCTAssertNotEqual(try originalRequestDigest(records: mutated), pins.requestSnapshotSHA)
    }
}
