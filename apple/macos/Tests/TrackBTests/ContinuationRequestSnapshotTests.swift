import AIHostBridge
import CryptoKit
import Foundation
@testable import AIProvider
import XCTest

struct RequestSnapshotRecord: Codable, Equatable, Sendable {
    struct UInt16Span: Codable, Equatable, Sendable { let location: UInt64; let length: UInt64 }
    struct Candidate: Codable, Equatable, Sendable {
        let stable_id: UInt64; let base_index: UInt32; let key_span: UInt32; let kind: UInt32; let text: String
    }
    struct Anchor: Codable, Equatable, Sendable {
        let candidate: Candidate; let phonetic_len: UInt32; let marked_range: UInt16Span
        let expected_preedit: String; let expected_commit: String
    }
    struct Segment: Codable, Equatable, Sendable { let segment_id: UInt64; let text: String }
    struct Identity: Codable, Equatable, Sendable {
        let session_id: UInt64; let generation: UInt64; let request_id: UInt64; let cohort_id: UInt64
        let client_token: UInt64; let activation_token: UInt64; let input_epoch: UInt64
        let composition_revision: UInt64; let context_revision: UInt64; let candidate_revision: UInt64
        let publication_revision: UInt64; let anchor_revision: UInt64; let frame_generation: UInt64
        let transaction_id: UInt64; let apply_nonce: UInt64
    }
    struct Stamp: Codable, Equatable, Sendable { let handle_epoch: UInt64; let identity: Identity }

    let stamp: Stamp
    let anchor: Anchor
    let context: [Segment]

    init(stamp: Stamp, anchor: Anchor, context: [Segment]) {
        self.stamp = stamp
        self.anchor = anchor
        self.context = context
    }

    init(_ request: OwnedContinuationRequest) {
        let candidate = request.payload.anchor.candidate
        self.stamp = Stamp(handle_epoch: request.stamp.handle_epoch, identity: Identity(
            session_id: request.stamp.identity.session_id, generation: request.stamp.identity.generation,
            request_id: request.stamp.identity.request_id, cohort_id: request.stamp.identity.cohort_id,
            client_token: request.stamp.identity.client_token, activation_token: request.stamp.identity.activation_token,
            input_epoch: request.stamp.identity.input_epoch, composition_revision: request.stamp.identity.composition_revision,
            context_revision: request.stamp.identity.context_revision, candidate_revision: request.stamp.identity.candidate_revision,
            publication_revision: request.stamp.identity.publication_revision, anchor_revision: request.stamp.identity.anchor_revision,
            frame_generation: request.stamp.identity.frame_generation, transaction_id: request.stamp.identity.transaction_id,
            apply_nonce: request.stamp.identity.apply_nonce))
        self.anchor = Anchor(
            candidate: Candidate(stable_id: candidate.stable_id, base_index: candidate.base_index,
                                 key_span: candidate.key_span, kind: candidate.kind.rawValue, text: candidate.text),
            phonetic_len: request.payload.anchor.phonetic_len,
            marked_range: UInt16Span(location: request.payload.anchor.marked_range.location,
                                     length: request.payload.anchor.marked_range.length),
            expected_preedit: request.payload.anchor.expected_preedit,
            expected_commit: request.payload.anchor.expected_commit)
        self.context = request.payload.context.segments.map { Segment(segment_id: $0.segment_id, text: $0.text) }
    }
}

struct RequestSnapshotPin: Codable, Equatable, Sendable {
    let requestSnapshotSHA: String
    let requestDigests: [String]
    let recordsSHA: String
    let productionInstructions: String
    let productionBodies: [String]

    static func load() throws -> RequestSnapshotPin {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("core/tools/experiments/fm_quality/original_requests.pin.json")
        return try JSONDecoder().decode(RequestSnapshotPin.self, from: Data(contentsOf: url))
    }
}

func canonicalRequestData(_ records: [RequestSnapshotRecord]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(records)
}

func originalRequestDigest(records: [RequestSnapshotRecord]) throws -> String {
    SHA256.hash(data: try canonicalRequestData(records)).map { String(format: "%02x", $0) }.joined()
}

func requestDigest(_ record: RequestSnapshotRecord) throws -> String {
    SHA256.hash(data: try canonicalRequestData([record])).map { String(format: "%02x", $0) }.joined()
}

func requestSnapshotFixtureURL() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("core/tools/experiments/fm_quality/original_requests.json")
}

func loadRequestSnapshotFixture() throws -> [RequestSnapshotRecord] {
    try JSONDecoder().decode([RequestSnapshotRecord].self, from: Data(contentsOf: requestSnapshotFixtureURL()))
}

/// 原生产模板的固定 baseline 副本；不调用当前生产模板，因此不会阻止后续 prompt promotion。
func originalBaselinePrompt(_ request: AIContinuationProviderRequest) -> AIProviderPrompt.Text {
    AIProviderPrompt.Text(
        instructions: "你是中文输入法续写助手。根据上文与正在输入的文字，给出紧接其后的简短续写。"
            + "只输出续写部分，不重复已输入文字，不加引号或解释。",
        body: "上文：\(request.context.segments.map(\.text).joined())\n正在输入：\(request.anchor.expected_commit)")
}

final class OriginalRequestPreVisibilitySnapshotTests: XCTestCase {
    func testEverySemanticFieldMutationChangesDigest() throws {
        let records = try QualityCases.load().cases.enumerated().map {
            RequestSnapshotRecord(ContinuationQuality.request($1, index: $0))
        }
        let originalSHA = try originalRequestDigest(records: records)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: canonicalRequestData(records)) as? [[String: Any]])
        func mutations(_ value: Any) -> [Any] {
            if let dictionary = value as? [String: Any] {
                return dictionary.keys.sorted().flatMap { key in
                    mutations(dictionary[key]!).map { replacement -> Any in
                        var copy = dictionary
                        copy[key] = replacement
                        return copy
                    }
                }
            }
            if let array = value as? [Any] {
                return array.indices.flatMap { index in
                    mutations(array[index]).map { replacement -> Any in
                        var copy = array
                        copy[index] = replacement
                        return copy
                    }
                }
            }
            if let string = value as? String { return [string + "变"] }
            if let number = value as? NSNumber { return [NSNumber(value: number.uint64Value + 1)] }
            return []
        }
        let vectors = mutations(object[0])
        // 16 stamp 字段、10 anchor 字段、2 context 字段。
        XCTAssertEqual(vectors.count, 28)
        for value in vectors {
            var array = object
            array[0] = try XCTUnwrap(value as? [String: Any])
            let data = try JSONSerialization.data(withJSONObject: array, options: [.sortedKeys, .fragmentsAllowed])
            let changed = try JSONDecoder().decode([RequestSnapshotRecord].self, from: data)
            XCTAssertNotEqual(try originalRequestDigest(records: changed), originalSHA)
        }
        let first = records[0]
        let segments = first.context + [.init(segment_id: 2, text: "第二段")]
        let ordered = RequestSnapshotRecord(stamp: first.stamp, anchor: first.anchor, context: segments)
        let reversed = RequestSnapshotRecord(stamp: first.stamp, anchor: first.anchor, context: Array(segments.reversed()))
        XCTAssertNotEqual(try requestDigest(ordered), try requestDigest(reversed))
    }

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
        let rawFixtureSHA = SHA256.hash(data: try Data(contentsOf: requestSnapshotFixtureURL())).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(rawFixtureSHA, pins.recordsSHA)
        // 原 prompt 只冻结 baseline expectedProduction；promotion 后不约束当前生产 prompt。
        for (index, item) in cases.cases.enumerated() {
            let prompt = originalBaselinePrompt(ContinuationQuality.request(item, index: index).payload)
            XCTAssertEqual(prompt.instructions, pins.productionInstructions)
            XCTAssertEqual(prompt.body, pins.productionBodies[index])
        }
        let anchorMutation = RequestSnapshotRecord.Anchor(
            candidate: records[0].anchor.candidate, phonetic_len: records[0].anchor.phonetic_len,
            marked_range: records[0].anchor.marked_range, expected_preedit: records[0].anchor.expected_preedit,
            expected_commit: "变更")
        var mutated = records
        mutated[0] = RequestSnapshotRecord(stamp: records[0].stamp, anchor: anchorMutation, context: records[0].context)
        XCTAssertNotEqual(try originalRequestDigest(records: mutated), pins.requestSnapshotSHA)

        var contextMutation = records
        contextMutation[0] = RequestSnapshotRecord(
            stamp: records[0].stamp, anchor: records[0].anchor,
            context: [RequestSnapshotRecord.Segment(segment_id: 1, text: "不同上下文")])
        XCTAssertNotEqual(try originalRequestDigest(records: contextMutation), pins.requestSnapshotSHA)
        var stampMutation = records
        stampMutation[0] = RequestSnapshotRecord(
            stamp: RequestSnapshotRecord.Stamp(handle_epoch: 99, identity: records[0].stamp.identity),
            anchor: records[0].anchor, context: records[0].context)
        XCTAssertNotEqual(try originalRequestDigest(records: stampMutation), pins.requestSnapshotSHA)
        var candidateMutation = records
        let alteredCandidate = RequestSnapshotRecord.Candidate(
            stable_id: 99, base_index: 0, key_span: records[0].anchor.candidate.key_span,
            kind: records[0].anchor.candidate.kind, text: records[0].anchor.candidate.text)
        let alteredAnchor = RequestSnapshotRecord.Anchor(
            candidate: alteredCandidate, phonetic_len: records[0].anchor.phonetic_len,
            marked_range: records[0].anchor.marked_range,
            expected_preedit: records[0].anchor.expected_preedit,
            expected_commit: records[0].anchor.expected_commit)
        candidateMutation[0] = RequestSnapshotRecord(
            stamp: records[0].stamp, anchor: alteredAnchor, context: records[0].context)
        XCTAssertNotEqual(try originalRequestDigest(records: candidateMutation), pins.requestSnapshotSHA)
    }
}
