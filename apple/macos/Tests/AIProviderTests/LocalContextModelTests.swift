import AIHostBridge
import CryptoKit
import Foundation
import ORTContextBridge
import Testing
@testable import LocalContextModel

@Suite struct LocalContextModelTests {
    // A scalar, not a grapheme, is the model's context unit; punctuation is input.
    @Test func contextWindowUsesScalarsAndKeepsPunctuation() throws {
        let request = request(context: [String(repeating: "甲", count: 70), "，乙"], prefix: "e\u{301}。")
        let window = LocalContextInput.context(request)
        #expect(window?.unicodeScalars.count == 64)
        #expect(window?.hasSuffix("，乙e\u{301}。") == true)
    }

    @Test func tokenizerKeepsContextUnknownButRejectsCandidateUnknown() throws {
        let tokenizer = LocalContextTokenizer(tokens: ["<pad>", "<unk>", "<bos>", "甲", "，", "乙"], bos: 2, unk: 1)
        #expect(tokenizer.context("甲，🙂乙") == [2, 3, 4, 1, 5])
        #expect(try tokenizer.candidates(["甲乙", "乙甲"]) == [[3, 5], [5, 3]])
        #expect(throws: LocalContextModelError.unknownCandidate) {
            try tokenizer.candidates(["甲", "🙂"])
        }
    }

    @Test func cancellationKeepsPhysicalSlotAndRejectsBacklog() async throws {
        let gate = BlockingRun()
        let scorer = LocalContextModel { request in
            try await Task.detached { try gate.run(request) }.value
        }
        let first = Task { try await scorer.score(request(id: 1)) }
        await gate.waitUntilStarted()
        await scorer.cancel(request_id: 999) // Other request cannot revoke this one.
        await scorer.cancel(request_id: 1)
        for id in 2...25 {
            await #expect(throws: LocalContextModelError.busy) {
                try await scorer.score(request(id: UInt64(id)))
            }
        }
        #expect(gate.starts == 1)
        gate.release()
        await #expect(throws: CancellationError.self) { try await first.value }
        let result = try await scorer.score(request(id: 26))
        #expect(result.request.request_id == 26)
        #expect(gate.starts == 2)
        #expect(!gate.ranOnMainThread)
    }

    @Test func taskCancellationAlsoKeepsPhysicalSlot() async throws {
        let gate = BlockingRun()
        let scorer = LocalContextModel { request in
            try await Task.detached { try gate.run(request) }.value
        }
        let first = Task { try await scorer.score(request(id: 1)) }
        await gate.waitUntilStarted()
        first.cancel()
        await #expect(throws: LocalContextModelError.busy) { try await scorer.score(request(id: 2)) }
        #expect(gate.starts == 1)
        gate.release()
        await #expect(throws: CancellationError.self) { try await first.value }
        _ = try await scorer.score(request(id: 3))
        #expect(gate.starts == 2)
    }

    @Test func missingResourcesAreUnavailable() async throws {
        let scorer = LocalContextModel(resourceDirectory: URL(fileURLWithPath: "/nonexistent-local-context-model"))
        await #expect(throws: LocalContextModelError.unavailable) { try await scorer.score(request()) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_MODEL_DIR"] != nil,
                   "Requires explicit LINGXI_LOCAL_CONTEXT_MODEL_DIR (real pinned graph)"))
    func pinnedNativeGraphScoresBothArmsAndAlignsSources() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: requireResourceDirectory(), to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try LocalContextResources.verify(directory)
        let scorer = LocalContextModel(resourceDirectory: directory)
        let original = request(context: ["起床"], candidates: ["拉", "啦", "辣"])
        let result = try await Task { @MainActor in try await scorer.score(original) }.value
        #expect(result.request == original.stamp)
        #expect(result.scores.map(\.source_digest) == original.payload.l1_preview.map(\.source_digest))
        #expect(result.context_digest == AIL2RustDigest.digest(Array("起床".utf8)))
        #expect(result.model_digest == LocalContextModel.modelDigest)
        #expect(result.policy_version == 1)
        #expect(result.scores.allSatisfy { $0.with_context.isFinite && $0.without_context.isFinite })
        #expect(result.scores.map(\.with_context) != result.scores.map(\.without_context))
        // A second request must use the existing session, not re-read or re-load resources.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("model.json"))
        let repeated = try await scorer.score(original)
        #expect(result == repeated)
        // Multi-scalar candidates exercise shared prefixes, not autoregressive per-candidate runs.
        let pair = request(context: ["今天"], candidates: ["甲乙", "甲丙", "乙甲"])
        let multi = try await scorer.score(pair)
        #expect(multi.scores.count == 3)
        let permuted = try await scorer.score(request(context: ["今天"], candidates: ["乙甲", "甲丙", "甲乙"]))
        for (index, originalIndex) in [2, 1, 0].enumerated() {
            #expect(abs(permuted.scores[index].with_context - multi.scores[originalIndex].with_context) <= 1e-5)
            #expect(abs(permuted.scores[index].without_context - multi.scores[originalIndex].without_context) <= 1e-5)
        }
        // The quantized graph is batch-dependent; mapping is checked with an unchanged candidate set.
        let empty = try await scorer.score(request(context: [], candidates: ["拉", "啦", "辣"]))
        #expect(empty.scores.allSatisfy { $0.with_context == $0.without_context })
        await #expect(throws: LocalContextModelError.unknownCandidate) {
            try await scorer.score(request(candidates: ["甲", "\u{10FFFF}"]))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_REPLAY_INPUT"] != nil,
                   "Requires explicit ignored calibration replay input/output"))
    func calibrationReplayUsesProductionScorer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let input = try #require(environment["LINGXI_LOCAL_CONTEXT_REPLAY_INPUT"])
        let output = try #require(environment["LINGXI_LOCAL_CONTEXT_REPLAY_OUTPUT"])
        let cases = try JSONDecoder().decode([NativeReplayInput].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        try #require(cases.count == 180)
        let scorer = LocalContextModel(resourceDirectory: try requireResourceDirectory())
        var results: [NativeReplayOutput] = []
        for (index, item) in cases.enumerated() {
            if let rejection = item.rejection {
                results.append(.init(id: item.id, with_context: [], without_context: [],
                                     scoring_ns: 0, max_abs_diff: 0, rejection: rejection))
                continue
            }
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try await scorer.score(request(id: UInt64(index + 1), context: [item.context], candidates: item.candidates))
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            try #require(result.scores.count == item.reference_with.count)
            try #require(result.scores.count == item.reference_without.count)
            let withContext = result.scores.map(\.with_context)
            let withoutContext = result.scores.map(\.without_context)
            let differences = zip(withContext, item.reference_with).map { abs($0 - $1) }
                + zip(withoutContext, item.reference_without).map { abs($0 - $1) }
            let maximumDifference = differences.max() ?? 0
            #expect(maximumDifference <= 1e-5, "native reference parity case \(item.id)")
            results.append(.init(id: item.id, with_context: withContext, without_context: withoutContext,
                                 scoring_ns: elapsed, max_abs_diff: maximumDifference))
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    @Test func corpusWindowsMatchTheFrozenContext() throws {
        let records = try corpusRecords()
        #expect(records.count == 99)
        #expect(records.contains { $0.kind == "case" })
        for record in records {
            let context = LocalContextInput.context(corpusRequest(record))
            #expect(context.map { Array($0.utf8) } == record.expected_context.map { Array($0.utf8) },
                    "frozen window mismatch for \(record.id)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_MODEL_DIR"] != nil,
                   "Requires explicit LINGXI_LOCAL_CONTEXT_MODEL_DIR (real pinned graph)"))
    func corpusNativeReplayScoresFrozenFrames() async throws {
        let output = try #require(ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_CORPUS_OUTPUT"])
        let scorer = LocalContextModel(resourceDirectory: try requireResourceDirectory())
        var rows: [[String: Any]] = []
        var scored = 0
        for record in try corpusRecords() where record.kind == "case" {
            let target = try #require(record.target)
            let official = try #require(record.strict_preview_candidates)
            let controlled = try #require(record.controlled_strict_preview_candidates)
            let olderSegments = try #require(record.long_term_segments)
            for (variant, candidates) in [("official", official), ("controlled", controlled)] {
                for (history, segments) in [("recent", record.bounded_segments), ("long_term", olderSegments)] {
                    var row: [String: Any] = ["id": record.id, "variant": variant, "history": history,
                        "category": record.category ?? "", "target": target, "candidates": candidates]
                    if candidates.count < 2 {
                        row["rejection"] = "engine_ineligible"
                    } else {
                        let request = corpusRequest(record, candidates: candidates, segments: segments)
                        row["context"] = LocalContextInput.context(request)
                        do {
                            let result = try await scorer.score(request)
                            row["with_context"] = result.scores.map(\.with_context)
                            row["without_context"] = result.scores.map(\.without_context)
                            scored += 1
                        } catch let error as LocalContextModelError where error == .unknownCandidate || error == .invalidRequest {
                            row["rejection"] = String(describing: error)
                        }
                    }
                    rows.append(row)
                }
            }
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: output), options: .atomic)
        #expect(scored > 0, "Native replay must score at least one eligible frame")
    }

    @Test func sealedExportWritesBothArmsAndFrozenRejections() async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let scorer = LocalContextModel { value in
            AILocalContextScores(request: value.stamp, model_digest: LocalContextModel.modelDigest,
                                 policy_version: 1, context_digest: [], scores: value.payload.l1_preview.map {
                .init(source_digest: $0.source_digest, with_context: -2, without_context: -4)
            })
        }
        try await exportScores([
            .init(id: "toy", context: "甲，", candidates: ["甲", "乙"], rejection: nil),
            .init(id: "rejected", context: "", candidates: [], rejection: "engine_ineligible")
        ], to: output, scorer: scorer)
        let rows = try String(contentsOf: output, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(SealedExportOutput.self, from: Data($0.utf8))
        }
        #expect(rows.map(\.id) == ["toy", "rejected"])
        #expect(rows[0].with_context == [-2, -2])
        #expect(rows[0].without_context == [-4, -4])
        #expect(rows[1].with_context.isEmpty)
        #expect(rows[1].rejection == "engine_ineligible")
    }

    @Test func sealedExportRefusesExistingOutputBeforeScoring() async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let original = Data("preserve original".utf8)
        try original.write(to: output)
        let scorer = LocalContextModel { _ in
            Issue.record("Existing output must refuse before inference")
            throw LocalContextModelError.unknownCandidate
        }
        await #expect(throws: CocoaError.self) {
            try await exportScores([.init(id: "toy", context: "甲", candidates: ["甲", "乙"], rejection: nil)],
                                   to: output, scorer: scorer)
        }
        #expect(try Data(contentsOf: output) == original)
    }

    @Test func sealedExportPreservesPartialOutputAndPropagatesScoringFailure() async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let scorer = LocalContextModel { _ in throw LocalContextModelError.unknownCandidate }
        await #expect(throws: LocalContextModelError.unknownCandidate) {
            try await exportScores([
                .init(id: "rejected", context: "", candidates: [], rejection: "engine_ineligible"),
                .init(id: "toy", context: "甲", candidates: ["甲", "乙"], rejection: nil)
            ], to: output, scorer: scorer)
        }
        let rows = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
        #expect(rows.count == 1)
        #expect(try JSONDecoder().decode(SealedExportOutput.self, from: Data(rows[0].utf8)).id == "rejected")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_FINAL_INPUT"] != nil,
                   "Requires explicit one-shot sealed final export input/output"))
    func sealedFinalExportsProductionScoresOnce() async throws {
        let environment = ProcessInfo.processInfo.environment
        let input = try #require(environment["LINGXI_LOCAL_CONTEXT_FINAL_INPUT"])
        let output = try #require(environment["LINGXI_LOCAL_CONTEXT_FINAL_OUTPUT"])
        let cases = try JSONDecoder().decode([SealedExportInput].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        try #require(cases.count == 163)
        try await exportScores(cases, to: URL(fileURLWithPath: output),
                               scorer: LocalContextModel(resourceDirectory: try requireResourceDirectory()))
    }

    private func exportScores(_ cases: [SealedExportInput], to output: URL,
                              scorer: LocalContextModel) async throws {
        // Reserve before the first model call; failures leave the durable completed prefix intact.
        try Data().write(to: output, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        for (index, item) in cases.enumerated() {
            let row: SealedExportOutput
            if let rejection = item.rejection {
                row = .init(id: item.id, with_context: [], without_context: [], scoring_ns: 0,
                            rejection: rejection)
            } else {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try await scorer.score(request(id: UInt64(index + 1), context: [item.context],
                                                            candidates: item.candidates))
                row = .init(id: item.id, with_context: result.scores.map(\.with_context),
                            without_context: result.scores.map(\.without_context),
                            scoring_ns: DispatchTime.now().uptimeNanoseconds - start, rejection: nil)
            }
            try handle.write(contentsOf: JSONEncoder().encode(row) + Data([10]))
            try handle.synchronize()
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_PERF_OUTPUT"] != nil,
                   "Requires explicit offline performance output"))
    func nativeColdLoadDistribution() async throws {
        let directory = try requireResourceDirectory()
        let output = try #require(ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_PERF_OUTPUT"])
        let samples = try await Task.detached {
            try (0..<30).map { _ -> UInt64 in
                let start = DispatchTime.now().uptimeNanoseconds
                _ = try NativeContextScorer(directory: directory)
                return DispatchTime.now().uptimeNanoseconds - start
            }
        }.value
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_ARM_PERF_OUTPUT"] != nil,
                   "Requires explicit isolated native-arm performance output"))
    func nativeScoringArmDistributions() async throws {
        let environment = ProcessInfo.processInfo.environment
        let input = try #require(environment["LINGXI_LOCAL_CONTEXT_REPLAY_INPUT"])
        let output = try #require(environment["LINGXI_LOCAL_CONTEXT_ARM_PERF_OUTPUT"])
        let cases = try JSONDecoder().decode([NativeReplayInput].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        let directory = try requireResourceDirectory()
        let samples = try await Task.detached {
            let native = try NativeContextScorer(directory: directory)
            var withContext: [UInt64] = []
            var withoutContext: [UInt64] = []
            for item in cases where item.rejection == nil {
                let bodies = try native.tokenizer.candidates(item.candidates)
                let start = DispatchTime.now().uptimeNanoseconds
                _ = try native.score(context: item.context, bodies: bodies)
                let middle = DispatchTime.now().uptimeNanoseconds
                _ = try native.score(context: "", bodies: bodies)
                withContext.append(middle - start)
                withoutContext.append(DispatchTime.now().uptimeNanoseconds - middle)
            }
            return ["with_context_ns": withContext, "without_context_ns": withoutContext]
        }.value
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    @Test func corruptedResourceIsUnavailable() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Data("wrong graph".utf8).write(to: temporary.appendingPathComponent("lm_step.ort"))
        let scorer = LocalContextModel(resourceDirectory: temporary)
        await #expect(throws: LocalContextModelError.unavailable) { try await scorer.score(request()) }
    }

    @Test func nativeLoadAndTensorErrorsAreSanitized() async throws {
        try await Task.detached {
            #expect(LXContextORTBuildInfo().contains("3ba85bd"))
            do {
                _ = try LXContextORTSession(modelPath: "/nonexistent-private-input-do-not-echo.ort")
                Issue.record("Missing graph was accepted")
            } catch {
                let native = error as NSError
                #expect(native.domain == LXContextORTErrorDomain)
                #expect(!native.description.contains("private-input"))
            }
            let invalid = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ort")
            defer { try? FileManager.default.removeItem(at: invalid) }
            try Data("not an ORT graph".utf8).write(to: invalid)
            #expect(throws: (any Error).self) { try LXContextORTSession(modelPath: invalid.path) }
            #expect(throws: (any Error).self) {
                try LXContextORTTensor(data: NSMutableData(length: 1)!, elementType: .int64, shape: [2])
            }
            let boolean = try LXContextORTTensor(data: NSMutableData(data: Data([1])), elementType: .bool, shape: [1])
            #expect(throws: (any Error).self) { try boolean.copyFloatData() }
        }.value
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_MODEL_DIR"] != nil,
                   "Requires explicit LINGXI_LOCAL_CONTEXT_MODEL_DIR (real resource copy)"))
    func offlineCopyVerifiesManifestAndRejectsCorruption() throws {
        let directory = try requireResourceDirectory()
        let script = packageDirectory.appendingPathComponent("Scripts/prepare-local-context-model.py")
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        #expect(try prepare(script, ["--copy", directory.path, temporary.path]) == 0)
        try LocalContextResources.verify(temporary)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: temporary.appendingPathComponent("manifest.json"))) as! [String: Any]
        let files = manifest["files"] as! [String: [String: Any]]
        #expect(Set(files.keys) == Set(LocalContextResources.files.keys))
        for (name, (bytes, hash)) in LocalContextResources.files {
            #expect(files[name]?["bytes"] as? Int == bytes)
            #expect(files[name]?["sha256"] as? String == hash)
        }
        let notice = temporary.appendingPathComponent("NOTICE")
        var corrupted = try Data(contentsOf: notice)
        corrupted[0] ^= 1 // Same size: this must exercise content hashing, not just a length check.
        try corrupted.write(to: notice)
        #expect(try prepare(script, ["--verify", temporary.path]) != 0)
        #expect(throws: LocalContextModelError.unavailable) { try LocalContextResources.verify(temporary) }
    }

    @Test func packagingIsExplicitAndCopiesBeforeSigning() throws {
        let script = try String(contentsOf: packageDirectory.appendingPathComponent("Scripts/build-input-method.sh"), encoding: .utf8)
        #expect(script.contains("LOCAL_CONTEXT_MODEL_DIR=\"\""))
        #expect(script.contains("--local-context-model)"))
        #expect(script.contains("--verify \"${LOCAL_CONTEXT_MODEL_DIR}\""))
        let copy = try #require(script.range(of: "--copy \"${LOCAL_CONTEXT_MODEL_DIR}\""))
        let sign = try #require(script.range(of: "# 3) ad-hoc"))
        #expect(copy.lowerBound < sign.lowerBound)
        #expect(script.contains("${APP_DIR}/Contents/Resources/LocalContextModel"))
    }

    private func prepare(_ script: URL, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", script.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private var packageDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func requireResourceDirectory() throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["LINGXI_LOCAL_CONTEXT_MODEL_DIR"])
        try #require(!path.isEmpty)
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    /// The frozen L2 typing history corpus lives next to the core crate sources.
    private func corpusRecords() throws -> [CorpusRecord] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent("core/tools/experiments/typing_context")
        var records: [CorpusRecord] = []
        for name in ["dev.jsonl", "heldout.jsonl"] {
            let url = directory.appendingPathComponent(name)
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") where !line.isEmpty {
                records.append(try JSONDecoder().decode(CorpusRecord.self, from: Data(line.utf8)))
            }
        }
        return records
    }
    private func corpusRequest(_ record: CorpusRecord, candidates: [String] = [],
                               segments: [CorpusSegment]? = nil) -> AIL2Request {
        let digest = [UInt8](repeating: 1, count: 32)
        let span = UInt64(max(1, record.keys?.count ?? 1))
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: 7, session_id: 1, activation_id: 2,
            generation: 3, config_revision: 4, privacy_revision: 5, composition_revision: 6,
            raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: span), selected_prefix_digest: digest,
            l1_revision: 8, l1_candidate_digest: digest, engine_instance: 9, dictionary_epoch: 10,
            scheme: record.scheme, association_mode: .enabled, context_revision: 11, context_digest: digest)
        let payload = AIL2ProviderRequest(
            schema_version: 1, scheme: record.scheme, normalized_pinyin: record.keys ?? "",
            selected_prefix: record.selected_prefix ?? "", remaining_key_digest: digest,
            association_mode: .enabled,
            context: AIL2ContextRecord(segments: (segments ?? record.bounded_segments).map {
                .init(segment_id: $0.segment_id, text: $0.text)
            }), l1_preview: candidates.enumerated().map {
                .init(text: $0.element, normalized_syllables: [record.keys ?? ""],
                      key_span: .init(start: 0, end: span),
                      source_digest: Array(repeating: UInt8($0.offset + 1), count: 32))
            })
        return AIL2Request(request_id: 7, generation: 3, deadline_ms: 1000, privacy: .local,
                           stamp: stamp, payload: payload)
    }

    private func request(id: UInt64 = 7, context: [String] = ["甲，"], prefix: String = "",
                         candidates: [String] = ["甲", "乙"]) -> AIL2Request {
        let digest = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: id, session_id: 1, activation_id: 2,
            generation: 3, config_revision: 4, privacy_revision: 5, composition_revision: 6,
            raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: digest,
            l1_revision: 8, l1_candidate_digest: digest, engine_instance: 9, dictionary_epoch: 10,
            scheme: "quanpin", association_mode: .enabled, context_revision: 11, context_digest: digest)
        let payload = AIL2ProviderRequest(
            schema_version: 1, scheme: "quanpin", normalized_pinyin: "jia", selected_prefix: prefix,
            remaining_key_digest: digest, association_mode: .enabled,
            context: AIL2ContextRecord(segments: context.enumerated().map {
                .init(segment_id: UInt64($0.offset + 1), text: $0.element)
            }), l1_preview: candidates.enumerated().map {
                .init(text: $0.element, normalized_syllables: ["jia"], key_span: .init(start: 0, end: 2),
                      source_digest: Array(repeating: UInt8($0.offset + 1), count: 32))
            })
        return AIL2Request(request_id: id, generation: 3, deadline_ms: 1000, privacy: .local,
                           stamp: stamp, payload: payload)
    }
}

private struct CorpusSegment: Decodable {
    let segment_id: UInt64
    let text: String
}
private struct CorpusRecord: Decodable {
    let id: String
    let kind: String
    let scheme: String
    let keys: String?
    let target: String?
    let category: String?
    let selected_prefix: String?
    let expected_context: String?
    let segments: [CorpusSegment]
    let bounded_segments: [CorpusSegment]
    let long_term_segments: [CorpusSegment]?
    let strict_preview_candidates: [String]?
    let controlled_strict_preview_candidates: [String]?
}
private struct SealedExportInput: Decodable {
    let id: String
    let context: String
    let candidates: [String]
    let rejection: String?
}

private struct SealedExportOutput: Codable {
    let id: String
    let with_context: [Float]
    let without_context: [Float]
    let scoring_ns: UInt64
    let rejection: String?
}

private struct NativeReplayInput: Decodable {
    let id: String
    let context: String
    let candidates: [String]
    let reference_with: [Float]
    let reference_without: [Float]
    let rejection: String?
}

private struct NativeReplayOutput: Encodable {
    let id: String
    let with_context: [Float]
    let without_context: [Float]
    let scoring_ns: UInt64
    let max_abs_diff: Float
    var rejection: String? = nil
}

/// A synchronous physical call that ignores Task cancellation, like Ort::Run.
private final class BlockingRun: @unchecked Sendable {
    private let condition = NSCondition()
    private var count = 0
    private var released = false
    private var onMain = false
    var starts: Int { condition.withLock { count } }
    var ranOnMainThread: Bool { condition.withLock { onMain } }

    func run(_ request: AIL2Request) throws -> AILocalContextScores {
        condition.lock()
        count += 1
        onMain = onMain || Thread.isMainThread
        if count == 1 { while !released { condition.wait() } }
        condition.unlock()
        return AILocalContextScores(request: request.stamp, model_digest: Array(repeating: 0, count: 32),
                                    policy_version: 1, context_digest: Array(repeating: 0, count: 32), scores: [])
    }
    func waitUntilStarted() async {
        while starts == 0 { await Task.yield() }
    }
    func release() {
        condition.withLock { released = true; condition.broadcast() }
    }
}
