import AIHostBridge
@testable import AIProvider
import Darwin
import Foundation
import XCTest

actor RunnerSpyBackend: FoundationModelBackend {
    var calls = 0
    var received: [String] = []
    let reply: ScriptedBackend.Reply
    init(_ reply: ScriptedBackend.Reply = .text("天气")) { self.reply = reply }
    func isAvailable() async -> Bool { if case .unavailable = reply { return false }; return true }
    func respond(instructions: String, prompt: String) async throws -> String {
        calls += 1; received = [instructions, prompt]
        if case let .text(text) = reply { return text }
        throw RunnerBlocked.backend
    }
}

actor RunnerAvailabilityFlipBackend: FoundationModelBackend {
    var availabilityChecks = 0
    var calls = 0
    func isAvailable() async -> Bool { availabilityChecks += 1; return availabilityChecks > 1 }
    func respond(instructions: String, prompt: String) async throws -> String { calls += 1; return "天气" }
}

actor RunnerPausedBackend: FoundationModelBackend {
    var calls = 0
    private var response: CheckedContinuation<String, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    func isAvailable() async -> Bool { true }
    func respond(instructions: String, prompt: String) async throws -> String {
        calls += 1
        guard calls == 30 else { return "天气" }
        return await withCheckedContinuation { continuation in
            response = continuation
            waiting?.resume(); waiting = nil
        }
    }
    func waitUntilPaused() async {
        if response != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func resumeReply() { response?.resume(returning: "天气"); response = nil }
}

actor RunnerFactorySpy {
    var calls = 0
    func make() -> any FoundationModelBackend { calls += 1; return RunnerSpyBackend() }
}

actor RunnerSpyWriter: ArtifactWriter {
    var writes = 0
    var cleanups = 0
    let failWrite: Bool
    let failCleanup: Bool
    init(failWrite: Bool = false, failCleanup: Bool = false) {
        self.failWrite = failWrite; self.failCleanup = failCleanup
    }
    func writeReply(_ reply: String, caseID: String, round: Int) async throws {
        writes += 1
        if failWrite { throw RunnerBlocked.artifact }
    }
    func removeRawReplies() async throws {
        cleanups += 1
        if failCleanup { throw RunnerBlocked.cleanup }
    }
}

final class NativeQualityRunnerTests: XCTestCase {
    func fixture() throws -> (RunManifest, VerifiedProvenance, [String: String]) {
        // Raw reply dir must live under `ignored.local/`: production writer
        // rejects any other root, so the test fixture mirrors that constraint.
        let testFile = URL(fileURLWithPath: #filePath)
        let worktreeRoot = testFile
            .deletingLastPathComponent()  // NativeQualityRunnerTests
            .deletingLastPathComponent()  // TrackBTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // macos
            .deletingLastPathComponent()  // apple
            .path
        let localBase = worktreeRoot + "/ignored.local/fm-test-artifacts"
        try FileManager.default.createDirectory(atPath: localBase, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let root = localBase + "/" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root) { try FileManager.default.removeItem(atPath: root) }
        }
        var identity = Dictionary(uniqueKeysWithValues: RunManifest.shaKeys.map { ($0, String(repeating: "b", count: 64)) })
        identity["requestsnapshotSHA"] = try RequestSnapshotPin.load().requestSnapshotSHA
        identity.merge(["source_commit": String(repeating: "a", count: 40), "buildcommit": String(repeating: "a", count: 40),
                        "os": "26.0", "os_build": "fixture", "sdk": "26.0", "model_id": "unknown"]) { _, value in value }
        let start = "2026-10-14T00:00:00Z", end = "2026-10-14T01:00:00Z"
        let manifest = RunManifest(schema: "fm-quality-run-v1", run_id: "fixture-run", phase: .frozenBaseline,
            revision: "original", identity: identity, modelavailability: true, authorized_run_ref: "fixture-user-approval",
            generation_settings: "default", runnerMode: "provider-only-serial", deviceRef: "device-fixture", language: "zh-CN",
            window_start: start, window_end: end, target: "TrackBTests", filter: nativeQualityFilter, command: nativeQualityCommand)
        let approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id, phase: manifest.phase.rawValue,
            revision: manifest.revision, source_commit: identity["source_commit"]!, output_root: root, window_start: start,
            window_end: end, evidence_ref: "fixture-user-message", approved_by: "user")
        let verified = VerifiedProvenance(identity: identity, clean: true, buildRecordMatches: true, approval: approval,
            outputRoot: root, manifestPath: root + "/manifest.json", verifiedAt: "2026-10-14T00:30:00Z")
        let env = ["LINGXI_NATIVE_FM_QUALITY": "1", "LINGXI_FM_PHASE": manifest.phase.rawValue,
                   "LINGXI_FM_MANIFEST": verified.manifestPath, "LINGXI_FM_OUTPUT_DIR": root]
        return (manifest, verified, env)
    }

    func testPythonTimestampFormatsAuthorizeOffline() throws {
        let (manifest, facts, env) = try fixture()
        for value in ["2026-10-14T00:30:00.123456Z", "2026-10-14T00:30:00.000000Z", "2026-10-14T00:30:00Z"] {
            var verified = facts; verified.verifiedAt = value
            XCTAssertNoThrow(try authorize(environment: env, manifest: manifest, verified: verified), value)
        }
        var expired = facts; expired.verifiedAt = "2026-10-14T01:00:01.123456Z"
        XCTAssertThrowsError(try authorize(environment: env, manifest: manifest, verified: expired))
    }

    func testInitialUnavailableNeverRespondsEvenIfNextProbeWouldBeAvailable() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let backend = RunnerAvailabilityFlipBackend(), writer = RunnerSpyWriter()
        let summary = try await runPhase(run, backendFactory: { backend }, artifactWriter: writer)
        let checks = await backend.availabilityChecks, calls = await backend.calls
        XCTAssertEqual(checks, 1); XCTAssertEqual(calls, 0)
        XCTAssertEqual(summary.calls, 0)
        XCTAssertTrue(summary.blocked); XCTAssertFalse(summary.complete); XCTAssertFalse(summary.modelavailability)
        XCTAssertEqual(summary.aggregate.fallback, 1)
        XCTAssertEqual(summary.records.first?.outcome, "fallback")
        XCTAssertEqual(summary.records.first?.errorCode, 3)
        let cleanups = await writer.cleanups, writes = await writer.writes
        XCTAssertEqual(cleanups, 1); XCTAssertEqual(writes, 0)
    }

    func testCancellationDuringFinalResponseCannotComplete() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let backend = RunnerPausedBackend(), writer = RunnerSpyWriter()
        let task = Task { try await runPhase(run, backendFactory: { backend }, artifactWriter: writer) }
        await backend.waitUntilPaused()
        task.cancel()
        await backend.resumeReply()
        do { _ = try await task.value; XCTFail("最后响应期间取消必须 blocked") }
        catch let failure as PhaseExecutionFailure {
            XCTAssertTrue(failure.summary.blocked); XCTAssertFalse(failure.summary.complete)
            XCTAssertEqual(failure.summary.calls, 30)
        }
        let calls = await backend.calls, cleanups = await writer.cleanups
        XCTAssertEqual(calls, 30); XCTAssertEqual(cleanups, 1)
    }

    func testAuthorizationRejectsBeforeBackendFactory() async throws {
        let (manifest, verified, env) = try fixture()
        let factory = RunnerFactorySpy()
        let writer = RunnerSpyWriter()
        func denied(_ badEnv: [String: String], _ badManifest: RunManifest, _ facts: VerifiedProvenance) async {
            do {
                let run = try authorize(environment: badEnv, manifest: badManifest, verified: facts)
                _ = try await runPhase(run, backendFactory: { await factory.make() }, artifactWriter: writer)
                XCTFail("必须拒绝授权")
            } catch {}
        }
        for key in ["LINGXI_NATIVE_FM_QUALITY", "LINGXI_FM_PHASE", "LINGXI_FM_MANIFEST", "LINGXI_FM_OUTPUT_DIR"] {
            var bad = env; bad[key] = "conflict"
            XCTAssertThrowsError(try authorize(environment: bad, manifest: manifest, verified: verified))
            await denied(bad, manifest, verified)
        }
        var missing = manifest; missing.authorized_run_ref = ""
        XCTAssertThrowsError(try authorize(environment: env, manifest: missing, verified: verified))
        await denied(env, missing, verified)
        var wrong = manifest; wrong.identity["source_commit"] = String(repeating: "c", count: 40)
        XCTAssertThrowsError(try authorize(environment: env, manifest: wrong, verified: verified))
        await denied(env, wrong, verified)
        var forged = verified; forged.approval = nil
        XCTAssertThrowsError(try authorize(environment: env, manifest: manifest, verified: forged))
        await denied(env, manifest, forged)
        let calls = await factory.calls
        XCTAssertEqual(calls, 0)
    }

    func testBackendChecksProductionAndCallsBaseOnce() async throws {
        let base = RunnerSpyBackend()
        let production = PromptSpec(revision: "original", instructions: "原", body: "正文")
        let replacement = PromptSpec(revision: "candidate", instructions: "新", body: "候选正文")
        let backend = ExperimentBackend(base: base, expectedProduction: production,
                                        replacement: replacement, observation: BackendObservationActor())
        do { _ = try await backend.respond(instructions: "错误", prompt: production.body); XCTFail("应拒绝") }
        catch {}
        do { _ = try await backend.respond(instructions: production.instructions, prompt: "错误正文"); XCTFail("应拒绝") }
        catch { XCTAssertEqual(error as? RunnerBlocked, .productionMismatch) }
        var calls = await base.calls; XCTAssertEqual(calls, 0)
        _ = try await backend.respond(instructions: production.instructions, prompt: production.body)
        calls = await base.calls; XCTAssertEqual(calls, 1)
        let received = await base.received; XCTAssertEqual(received, [replacement.instructions, replacement.body])
        let plain = ExperimentBackend(base: base, expectedProduction: production,
                                     replacement: nil, observation: BackendObservationActor())
        _ = try await plain.respond(instructions: production.instructions, prompt: production.body)
        let plainReceived = await base.received; XCTAssertEqual(plainReceived, [production.instructions, production.body])
        let totalCalls = await base.calls; XCTAssertEqual(totalCalls, 2)
    }

    func testMetadataCannotBeClaimedByEnvironment() throws {
        let (manifest, verified, env) = try fixture()
        for key in RunManifest.shaKeys + ["os", "os_build", "sdk", "source_commit", "buildcommit", "headerSHA"] {
            var changed = manifest; changed.identity[key] = "unknown"
            var claimed = env; claimed[key] = manifest.identity[key]
            XCTAssertThrowsError(try authorize(environment: claimed, manifest: changed, verified: verified), key)
        }
        var missing = manifest; missing.identity.removeValue(forKey: "dev_raw_SHA")
        XCTAssertThrowsError(try authorize(environment: env, manifest: missing, verified: verified))
        var dirty = verified; dirty.clean = false
        XCTAssertThrowsError(try authorize(environment: env, manifest: manifest, verified: dirty))
        var build = verified; build.buildRecordMatches = false
        XCTAssertThrowsError(try authorize(environment: env, manifest: manifest, verified: build))
        var metadata = verified; metadata.identity["sdk"] = "different"
        XCTAssertThrowsError(try authorize(environment: env, manifest: manifest, verified: metadata))
        _ = try authorize(environment: env, manifest: manifest, verified: verified)
    }

    func testDevelopmentBaselineAndCandidatesUseOneSerialCallEach() async throws {
        let (original, facts, originalEnv) = try fixture()
        for revision in ["original", "continuation-prefix-v1", "continuation-columns-v1"] {
            var manifest = original
            manifest.phase = revision == "original" ? .devBaseline : .devCandidate
            manifest.revision = revision
            var verified = facts
            verified.approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id,
                phase: manifest.phase.rawValue, revision: revision, source_commit: manifest.identity["source_commit"]!,
                output_root: facts.outputRoot, window_start: manifest.window_start, window_end: manifest.window_end,
                evidence_ref: "fixture-user-message", approved_by: "user")
            var env = originalEnv; env["LINGXI_FM_PHASE"] = manifest.phase.rawValue
            let run = try authorize(environment: env, manifest: manifest, verified: verified)
            let factory = RunnerFactorySpy(), writer = RunnerSpyWriter()
            let summary = try await runPhase(run, backendFactory: { await factory.make() }, artifactWriter: writer)
            XCTAssertTrue(summary.complete)
            XCTAssertEqual(summary.calls, 24)
            XCTAssertEqual(summary.aggregate.cases, 24)
            let factoryCalls = await factory.calls
            XCTAssertEqual(factoryCalls, 24)
            XCTAssertEqual(summary.records.count, 24)
            XCTAssertTrue(summary.records.allSatisfy { $0.round == 1 })
            let encoded = String(decoding: try JSONEncoder().encode(summary.records), as: UTF8.self)
            XCTAssertFalse(encoded.contains("stubraw"))
            XCTAssertFalse(encoded.contains("正在输入"))
        }
    }

    func testFactoryThrowAndCancellationAlwaysCleanup() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let writer = RunnerSpyWriter()
        do {
            _ = try await runPhase(run, backendFactory: { throw RunnerBlocked.backend }, artifactWriter: writer)
            XCTFail("factory throw")
        } catch let failure as PhaseExecutionFailure {
            XCTAssertTrue(failure.summary.blocked); XCTAssertFalse(failure.summary.complete)
            XCTAssertEqual(failure.summary.calls, 0)
        }
        let cleaned = await writer.cleanups; XCTAssertEqual(cleaned, 1)
        let secondWriter = RunnerSpyWriter()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runPhase(run, backendFactory: { RunnerSpyBackend() }, artifactWriter: secondWriter)
        }
        do { _ = try await task.value; XCTFail("cancelled run") }
        catch let failure as PhaseExecutionFailure { XCTAssertTrue(failure.summary.blocked); XCTAssertEqual(failure.summary.calls, 0) }
        let secondCleaned = await secondWriter.cleanups; XCTAssertEqual(secondCleaned, 1)
    }

    func testRawSymlinkCleanupIsBlockedAndDoesNotTouchTarget() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let writer = try PrivateArtifactWriter(run: run)
        let target = verified.outputRoot + "/target.txt"
        try Data("stubraw".utf8).write(to: URL(fileURLWithPath: target))
        let link = verified.outputRoot + "/" + manifest.run_id + "/C01-1.raw"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        do { try await writer.removeRawReplies(); XCTFail("symlink cleanup") }
        catch { XCTAssertEqual(error as? RunnerBlocked, .cleanup) }
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "stubraw")
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run))
    }

    func testArtifactPermissionsCleanupAndResidualBlock() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        defer { do { try FileManager.default.removeItem(atPath: verified.outputRoot) } catch { XCTFail("fixture cleanup") } }
        let writer = try PrivateArtifactWriter(run: run)
        try await writer.writeReply("合成回答", caseID: "C01", round: 1)
        let dir = verified.outputRoot + "/" + manifest.run_id
        let raw = dir + "/C01-1.raw"
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: raw)[.posixPermissions] as? Int, 0o600)
        do { try await writer.writeReply("覆盖", caseID: "C01", round: 1); XCTFail("overwrite") } catch {}
        try await writer.removeRawReplies()
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw))
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run))
        // 模拟 kill 遗留：再次访问必须清理受控 raw 后 blocked，不续跑。
        try Data("遗留".utf8).write(to: URL(fileURLWithPath: raw))
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run))
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw))
        try FileManager.default.createSymbolicLink(atPath: raw, withDestinationPath: "/tmp")
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run))
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw))
    }

    func testInjectedLifecycleSuccessFailureThrowAndCleanupBlocked() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        for reply in [ScriptedBackend.Reply.text("天气"), .failure, .unavailable] {
            let writer = RunnerSpyWriter()
            let summary = try await runPhase(run, backendFactory: { RunnerSpyBackend(reply) }, artifactWriter: writer)
            let cleaned = await writer.cleanups; XCTAssertEqual(cleaned, 1)
            XCTAssertEqual(summary.complete, !summary.blocked)
            if case .unavailable = reply { XCTAssertEqual(summary.calls, 0); XCTAssertTrue(summary.blocked) }
            else { XCTAssertEqual(summary.calls, 30) }
        }
        for (writeFailure, cleanupFailure) in [(true, false), (false, true), (true, true)] {
            let writer = RunnerSpyWriter(failWrite: writeFailure, failCleanup: cleanupFailure)
            do { _ = try await runPhase(run, backendFactory: { RunnerSpyBackend() }, artifactWriter: writer); XCTFail("必须抛错") }
            catch {
                let failure = try XCTUnwrap(error as? PhaseExecutionFailure)
                XCTAssertTrue(failure.summary.blocked)
                XCTAssertFalse(failure.summary.complete)
                XCTAssertGreaterThan(failure.summary.aggregate.cases, 0)
                if cleanupFailure { XCTAssertEqual(failure.cause, .cleanup) }
            }
            let cleaned = await writer.cleanups; XCTAssertEqual(cleaned, 1)
        }
        let writer = RunnerSpyWriter()
        do { _ = try await runPhase(run, backendFactory: { throw RunnerBlocked.backend }, artifactWriter: writer); XCTFail("factory throw") }
        catch {}
        let cleaned = await writer.cleanups; XCTAssertEqual(cleaned, 1)
    }

    /// PhaseRecord must persist only the approved redacted fields. The brief
    /// forbids text-derived `unicodeCount`, raw reply, anchor, topic, prompt,
    /// error description, text hash, and Apple SDK typed cause. The new
    /// privacy-safe fields are `replyLengthBucket` (LengthBucket),
    /// `predicateRevision`, and `promptRevision`. Historical identity
    /// (caseID/round/stamp) is preserved.
    func testPhaseRecordPersistsApprovedFieldsOnly() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let writer = RunnerSpyWriter()
        let summary = try await runPhase(run, backendFactory: { RunnerSpyBackend() }, artifactWriter: writer)
        let record = try XCTUnwrap(summary.records.first)
        let mirror = Mirror(reflecting: record)
        let fieldNames = Set(mirror.children.compactMap { $0.label })
        XCTAssertTrue(fieldNames.contains("caseID"))
        XCTAssertTrue(fieldNames.contains("round"))
        XCTAssertTrue(fieldNames.contains("stamp"))
        XCTAssertTrue(fieldNames.contains("replyLengthBucket"))
        XCTAssertTrue(fieldNames.contains("predicateRevision"))
        XCTAssertTrue(fieldNames.contains("promptRevision"))
        XCTAssertFalse(fieldNames.contains("unicodeCount"))
        let encoded = String(decoding: try JSONEncoder().encode(summary.records), as: UTF8.self)
        XCTAssertFalse(encoded.contains("天气"))
        XCTAssertFalse(encoded.contains("stubraw"))
        XCTAssertFalse(encoded.contains("正在输入"))
        let aggregateEncoded = String(decoding: try JSONEncoder().encode(summary.aggregate), as: UTF8.self)
        XCTAssertFalse(aggregateEncoded.contains("天气"))
        XCTAssertFalse(aggregateEncoded.contains("stubraw"))
    }

    /// PrivateArtifactWriter must reject any output root that is not under
    /// `ignored.local/`. Raw reply text is unredacted and may only live in
    /// the git-ignored private tree; anywhere else is a privacy violation.
    func testPrivateArtifactWriterRejectsOutputOutsideIgnoredLocal() throws {
        let resolved = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        let basePath = String(cString: resolved); free(resolved)
        let root = basePath + "/" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root) { try FileManager.default.removeItem(atPath: root) }
        }
        var identity = Dictionary(uniqueKeysWithValues: RunManifest.shaKeys.map { ($0, String(repeating: "b", count: 64)) })
        identity["requestsnapshotSHA"] = try RequestSnapshotPin.load().requestSnapshotSHA
        identity.merge(["source_commit": String(repeating: "a", count: 40), "buildcommit": String(repeating: "a", count: 40),
                        "os": "26.0", "os_build": "fixture", "sdk": "26.0", "model_id": "unknown"]) { _, value in value }
        let start = "2026-10-14T00:00:00Z", end = "2026-10-14T01:00:00Z"
        let manifest = RunManifest(schema: "fm-quality-run-v1", run_id: "fixture-run", phase: .frozenBaseline,
            revision: "original", identity: identity, modelavailability: true, authorized_run_ref: "fixture-user-approval",
            generation_settings: "default", runnerMode: "provider-only-serial", deviceRef: "device-fixture", language: "zh-CN",
            window_start: start, window_end: end, target: "TrackBTests", filter: nativeQualityFilter, command: nativeQualityCommand)
        let approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id, phase: manifest.phase.rawValue,
            revision: manifest.revision, source_commit: identity["source_commit"]!, output_root: root, window_start: start,
            window_end: end, evidence_ref: "fixture-user-message", approved_by: "user")
        let verified = VerifiedProvenance(identity: identity, clean: true, buildRecordMatches: true, approval: approval,
            outputRoot: root, manifestPath: root + "/manifest.json", verifiedAt: "2026-10-14T00:30:00Z")
        let env = ["LINGXI_NATIVE_FM_QUALITY": "1", "LINGXI_FM_PHASE": manifest.phase.rawValue,
                   "LINGXI_FM_MANIFEST": verified.manifestPath, "LINGXI_FM_OUTPUT_DIR": root]
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run))
    }

    // MARK: - Brief Task 3 vector coverage

    /// `replyLengthBucket` must be `.notObserved` when no trimmed reply was
    /// observed (thrown, unavailable, or cancel-before-respond). The check
    /// decodes the `replyLengthBucket` field directly so the assertion is
    /// on the typed value, not a substring match against the encoded
    /// representation.
    func testPhaseRecordLengthBucketFieldEqualsNotObserved() async throws {
        struct RecordLengthOnly: Decodable {
            let replyLengthBucket: LengthBucket
        }
        let (manifest, verified, env) = try fixture()
        // Thrown backend → no reply was returned; length is unknown.
        do {
            let run = try authorize(environment: env, manifest: manifest, verified: verified)
            let summary = try await runPhase(run, backendFactory: { RunnerSpyBackend(.failure) },
                                             artifactWriter: RunnerSpyWriter())
            XCTAssertFalse(summary.records.isEmpty, "frozen baseline produces 30 records")
            for record in summary.records {
                let data = try JSONEncoder().encode(record)
                let decoded = try JSONDecoder().decode(RecordLengthOnly.self, from: data)
                XCTAssertEqual(decoded.replyLengthBucket, .notObserved,
                               "thrown outcome length must equal notObserved, got \(decoded.replyLengthBucket)")
            }
        }
        // Unavailable backend → isAvailable returned false; length is unknown.
        do {
            let run = try authorize(environment: env, manifest: manifest, verified: verified)
            let summary = try await runPhase(run, backendFactory: { RunnerSpyBackend(.unavailable) },
                                             artifactWriter: RunnerSpyWriter())
            XCTAssertFalse(summary.records.isEmpty, "unavailable baseline still records")
            for record in summary.records {
                let data = try JSONEncoder().encode(record)
                let decoded = try JSONDecoder().decode(RecordLengthOnly.self, from: data)
                XCTAssertEqual(decoded.replyLengthBucket, .notObserved,
                               "unavailable outcome length must equal notObserved, got \(decoded.replyLengthBucket)")
            }
        }
    }

    /// `PhaseRecord` and `PhaseAggregate` must not leak input text, anchor,
    /// topic, prompt, raw reply, error description, or SDK type name across
    /// all outcomes: success, thrown, unavailable, empty (whitespace),
    /// overlong, writer failure, and cancellation. The brief permits the
    /// redacted fields (`replyLengthBucket`, `predicateRevision`,
    /// `promptRevision`) and historical identity (`caseID`, `round`, `stamp`)
    /// only. Markers are real strings drawn from the loaded case payload
    /// and the SDK error path, not synthetic concepts.
    func testPhaseRecordPrivacyAcrossAllOutcomes() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)
        let distinctiveReply = "PRIVACY_DISTINCTIVE_RAW_REPLY_xyz"
        let overlongPrefix = "OVERLONG_LEAK_PREFIX_"
        let realMarkers = [
            item.context,                                                      // real context from loaded case
            item.keys,                                                         // real input keys from loaded case
            item.expected_top1,                                                // real expected answer (= anchor)
            item.continuation.topic_any.first ?? "天气",                       // real topic from loaded case
            distinctiveReply,                                                  // distinctive raw reply marker
            String(describing: CocoaError(.featureUnsupported)),              // real SDK error type
        ]
        let (manifest, verified, env) = try fixture()

        struct Outcome {
            let label: String
            let backendFactory: @Sendable () -> any FoundationModelBackend
            let writerFactory: @Sendable () -> any ArtifactWriter
            let extraMarkers: [String]
        }
        let overlongReply = overlongPrefix + String(repeating: "A", count: 4097 - overlongPrefix.utf8.count)
        let outcomes: [Outcome] = [
            .init(label: "success",
                  backendFactory: { RunnerSpyBackend(.text(distinctiveReply)) },
                  writerFactory: { RunnerSpyWriter() },
                  extraMarkers: []),
            .init(label: "thrown",
                  backendFactory: { RunnerSpyBackend(.failure) },
                  writerFactory: { RunnerSpyWriter() },
                  extraMarkers: []),
            .init(label: "unavailable",
                  backendFactory: { RunnerSpyBackend(.unavailable) },
                  writerFactory: { RunnerSpyWriter() },
                  extraMarkers: []),
            .init(label: "empty",
                  backendFactory: { RunnerSpyBackend(.text(" \n")) },
                  writerFactory: { RunnerSpyWriter() },
                  extraMarkers: []),
            .init(label: "overlong",
                  backendFactory: { RunnerSpyBackend(.text(overlongReply)) },
                  writerFactory: { RunnerSpyWriter() },
                  extraMarkers: [overlongPrefix]),
            .init(label: "writer-failure",
                  backendFactory: { RunnerSpyBackend(.text(distinctiveReply)) },
                  writerFactory: { RunnerSpyWriter(failWrite: true) },
                  extraMarkers: []),
        ]
        for outcome in outcomes {
            let run = try authorize(environment: env, manifest: manifest, verified: verified)
            let allMarkers = realMarkers + outcome.extraMarkers
            do {
                let summary = try await runPhase(run,
                                                 backendFactory: outcome.backendFactory,
                                                 artifactWriter: outcome.writerFactory())
                Self.assertNoMarkerLeak(summary, label: outcome.label, markers: allMarkers)
            } catch let failure as PhaseExecutionFailure {
                Self.assertNoMarkerLeak(failure.summary, label: outcome.label, markers: allMarkers)
            } catch {
                XCTFail("\(outcome.label) outcome threw unexpected error: \(error)")
            }
        }

        // Cancellation outcome: paused backend, cancel mid-flight, verify no
        // leak on whatever records survive the cancellation boundary.
        let paused = RunnerPausedBackend()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let writer = RunnerSpyWriter()
        let task = Task<PhaseSummary, Error> { try await runPhase(run, backendFactory: { paused }, artifactWriter: writer) }
        await paused.waitUntilPaused()
        task.cancel()
        // The scripted backend is deliberately not cancellation-aware. Release
        // its checked continuation before awaiting the cancelled runner, or the
        // test would wait forever on the mock rather than exercise cleanup.
        await paused.resumeReply()
        do {
            _ = try await task.value
            XCTFail("cancellation must throw")
        } catch let failure as PhaseExecutionFailure {
            Self.assertNoMarkerLeak(failure.summary, label: "cancellation", markers: realMarkers)
        } catch {
            XCTFail("cancellation threw unexpected error: \(error)")
        }
    }

    private static func assertNoMarkerLeak(_ summary: PhaseSummary, label: String, markers: [String]) {
        guard let recordsData = try? JSONEncoder().encode(summary.records),
              let recordsEncoded = String(data: recordsData, encoding: .utf8) else {
            XCTFail("\(label) records could not be encoded for privacy check")
            return
        }
        guard let aggregateData = try? JSONEncoder().encode(summary.aggregate),
              let aggregateEncoded = String(data: aggregateData, encoding: .utf8) else {
            XCTFail("\(label) aggregate could not be encoded for privacy check")
            return
        }
        for marker in markers {
            XCTAssertFalse(recordsEncoded.contains(marker),
                           "\(label) records must not contain \(marker): \(recordsEncoded)")
            XCTAssertFalse(aggregateEncoded.contains(marker),
                           "\(label) aggregate must not contain \(marker): \(aggregateEncoded)")
        }
    }

    /// `removeRawReplies()` must be called exactly once per successful
    /// `runPhase` invocation. The cleanup-before-writeSummary ordering is
    /// the contract that prevents stale raw replies from surviving into a
    /// later phase run.
    func testCleanupCalledExactlyOncePerRunOnSuccess() async throws {
        let (manifest, verified, env) = try fixture()
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        let writer = RunnerSpyWriter()
        _ = try await runPhase(run, backendFactory: { RunnerSpyBackend() }, artifactWriter: writer)
        let cleanups = await writer.cleanups
        let writes = await writer.writes
        XCTAssertEqual(cleanups, 1, "cleanup must be called exactly once on success")
        XCTAssertGreaterThan(writes, 0, "success path writes at least one reply")
    }

    /// `PrivateArtifactWriter` must reject output roots that escape the
    /// `ignored.local/` tree via `..` path components, even when the literal
    /// substring `/ignored.local/` is present. The string allowlist accepts
    /// any path containing the substring; the `openDirectory` check
    /// additionally rejects paths with a `..` component. This test pins the
    /// second defense line as a regression guard.
    func testPrivateArtifactWriterRejectsDotDotTraversalUnderIgnoredLocal() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let worktreeRoot = testFile
            .deletingLastPathComponent()  // NativeQualityRunnerTests
            .deletingLastPathComponent()  // TrackBTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // macos
            .deletingLastPathComponent()  // apple
            .path
        // Path contains "/ignored.local/" as substring AND a ".." component
        // attempting to traverse out of the worktree.
        let hostile = worktreeRoot + "/ignored.local/../hostile-escape-" + UUID().uuidString
        var identity = Dictionary(uniqueKeysWithValues: RunManifest.shaKeys.map { ($0, String(repeating: "b", count: 64)) })
        identity["requestsnapshotSHA"] = try RequestSnapshotPin.load().requestSnapshotSHA
        identity.merge(["source_commit": String(repeating: "a", count: 40), "buildcommit": String(repeating: "a", count: 40),
                        "os": "26.0", "os_build": "fixture", "sdk": "26.0", "model_id": "unknown"]) { _, value in value }
        let start = "2026-10-14T00:00:00Z", end = "2026-10-14T01:00:00Z"
        let manifest = RunManifest(schema: "fm-quality-run-v1", run_id: "fixture-run", phase: .frozenBaseline,
            revision: "original", identity: identity, modelavailability: true, authorized_run_ref: "fixture-user-approval",
            generation_settings: "default", runnerMode: "provider-only-serial", deviceRef: "device-fixture", language: "zh-CN",
            window_start: start, window_end: end, target: "TrackBTests", filter: nativeQualityFilter, command: nativeQualityCommand)
        let approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id, phase: manifest.phase.rawValue,
            revision: manifest.revision, source_commit: identity["source_commit"]!, output_root: hostile, window_start: start,
            window_end: end, evidence_ref: "fixture-user-message", approved_by: "user")
        let verified = VerifiedProvenance(identity: identity, clean: true, buildRecordMatches: true, approval: approval,
            outputRoot: hostile, manifestPath: hostile + "/manifest.json", verifiedAt: "2026-10-14T00:30:00Z")
        let env = ["LINGXI_NATIVE_FM_QUALITY": "1", "LINGXI_FM_PHASE": manifest.phase.rawValue,
                   "LINGXI_FM_MANIFEST": verified.manifestPath, "LINGXI_FM_OUTPUT_DIR": hostile]
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run),
                             "hostile path with .. must be rejected")
    }

    /// `PrivateArtifactWriter` must accept a nested subdirectory under
    /// `ignored.local/`. The string allowlist uses a substring match so
    /// additional path components after `/ignored.local/` are permitted.
    /// This is a positive control for the rejection tests above. The
    /// teardown removes the full `{UUID}` subtree (parent of `nested/`)
    /// so no residual `nested/` directory is left behind between tests.
    func testPrivateArtifactWriterAcceptsNestedSubdirectoryOfIgnoredLocal() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let worktreeRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        let localBase = worktreeRoot + "/ignored.local/fm-test-artifacts"
        try FileManager.default.createDirectory(atPath: localBase, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let uuid = UUID().uuidString
        let root = localBase + "/" + uuid + "/nested/sub"
        let teardownRoot = localBase + "/" + uuid
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: teardownRoot) {
                try? FileManager.default.removeItem(atPath: teardownRoot)
            }
        }
        var identity = Dictionary(uniqueKeysWithValues: RunManifest.shaKeys.map { ($0, String(repeating: "b", count: 64)) })
        identity["requestsnapshotSHA"] = try RequestSnapshotPin.load().requestSnapshotSHA
        identity.merge(["source_commit": String(repeating: "a", count: 40), "buildcommit": String(repeating: "a", count: 40),
                        "os": "26.0", "os_build": "fixture", "sdk": "26.0", "model_id": "unknown"]) { _, value in value }
        let start = "2026-10-14T00:00:00Z", end = "2026-10-14T01:00:00Z"
        let manifest = RunManifest(schema: "fm-quality-run-v1", run_id: "fixture-run", phase: .frozenBaseline,
            revision: "original", identity: identity, modelavailability: true, authorized_run_ref: "fixture-user-approval",
            generation_settings: "default", runnerMode: "provider-only-serial", deviceRef: "device-fixture", language: "zh-CN",
            window_start: start, window_end: end, target: "TrackBTests", filter: nativeQualityFilter, command: nativeQualityCommand)
        let approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id, phase: manifest.phase.rawValue,
            revision: manifest.revision, source_commit: identity["source_commit"]!, output_root: root, window_start: start,
            window_end: end, evidence_ref: "fixture-user-message", approved_by: "user")
        let verified = VerifiedProvenance(identity: identity, clean: true, buildRecordMatches: true, approval: approval,
            outputRoot: root, manifestPath: root + "/manifest.json", verifiedAt: "2026-10-14T00:30:00Z")
        let env = ["LINGXI_NATIVE_FM_QUALITY": "1", "LINGXI_FM_PHASE": manifest.phase.rawValue,
                   "LINGXI_FM_MANIFEST": verified.manifestPath, "LINGXI_FM_OUTPUT_DIR": root]
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        XCTAssertNoThrow(try PrivateArtifactWriter(run: run),
                         "nested subdirectory under ignored.local/ must be accepted")
    }

    /// `PrivateArtifactWriter` must reject a path that contains the literal
    /// `/ignored.local/` substring but lives outside any git worktree
    /// (e.g. `/tmp/hostile-foo/ignored.local/sub`). The string allowlist
    /// alone would accept such a path because there is no `..` component;
    /// the structural ancestry check requires the path to be under a
    /// directory that is itself inside a git worktree, so non-worktree
    /// hosts cannot host the raw reply directory even if the substring
    /// is present.
    func testPrivateArtifactWriterRejectsNonWorktreeIgnoredLocalSubpath() throws {
        let fooDir = "/tmp/hostile-foo-" + UUID().uuidString
        let root = fooDir + "/ignored.local/sub"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: fooDir) {
                try? FileManager.default.removeItem(atPath: fooDir)
            }
        }
        var identity = Dictionary(uniqueKeysWithValues: RunManifest.shaKeys.map { ($0, String(repeating: "b", count: 64)) })
        identity["requestsnapshotSHA"] = try RequestSnapshotPin.load().requestSnapshotSHA
        identity.merge(["source_commit": String(repeating: "a", count: 40), "buildcommit": String(repeating: "a", count: 40),
                        "os": "26.0", "os_build": "fixture", "sdk": "26.0", "model_id": "unknown"]) { _, value in value }
        let start = "2026-10-14T00:00:00Z", end = "2026-10-14T01:00:00Z"
        let manifest = RunManifest(schema: "fm-quality-run-v1", run_id: "fixture-run", phase: .frozenBaseline,
            revision: "original", identity: identity, modelavailability: true, authorized_run_ref: "fixture-user-approval",
            generation_settings: "default", runnerMode: "provider-only-serial", deviceRef: "device-fixture", language: "zh-CN",
            window_start: start, window_end: end, target: "TrackBTests", filter: nativeQualityFilter, command: nativeQualityCommand)
        let approval = RunApproval(ref: manifest.authorized_run_ref, run_id: manifest.run_id, phase: manifest.phase.rawValue,
            revision: manifest.revision, source_commit: identity["source_commit"]!, output_root: root, window_start: start,
            window_end: end, evidence_ref: "fixture-user-message", approved_by: "user")
        let verified = VerifiedProvenance(identity: identity, clean: true, buildRecordMatches: true, approval: approval,
            outputRoot: root, manifestPath: root + "/manifest.json", verifiedAt: "2026-10-14T00:30:00Z")
        let env = ["LINGXI_NATIVE_FM_QUALITY": "1", "LINGXI_FM_PHASE": manifest.phase.rawValue,
                   "LINGXI_FM_MANIFEST": verified.manifestPath, "LINGXI_FM_OUTPUT_DIR": root]
        let run = try authorize(environment: env, manifest: manifest, verified: verified)
        XCTAssertThrowsError(try PrivateArtifactWriter(run: run),
                             "non-worktree ignored.local/ subpath must be rejected by structural ancestry check")
    }
}
