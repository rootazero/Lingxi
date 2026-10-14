import AIHostBridge
import CryptoKit
import Foundation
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
