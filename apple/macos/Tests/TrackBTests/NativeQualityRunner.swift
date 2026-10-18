import AIHostBridge
@testable import AIProvider
import CryptoKit
import Darwin
import Foundation

// 本文件只属于测试 target；没有生产开关或新的模型设置 API。
enum NativePhase: String, Codable, Sendable {
    case frozenBaseline = "frozen-baseline", devBaseline = "dev-baseline"
    case devCandidate = "dev-candidate", frozenFinal = "frozen-final"
}

enum RunnerBlocked: Error, Equatable { case authorization, provenance, productionMismatch, artifact, cleanup, residual, backend, finalRequiresTask5 }

struct RunManifest: Codable, Sendable {
    static let shaKeys = ["frozen_raw_SHA", "frozen_canonical_SHA", "dev_raw_SHA", "dev_canonical_SHA", "policySHA",
                          "requestsnapshotSHA", "candidateSHA", "archiveSHA", "headerSHA", "fixture_header_SHA", "prompt_hash"]
    var schema: String
    var run_id: String
    var phase: NativePhase
    var revision: String
    var identity: [String: String]
    var modelavailability: Bool
    var authorized_run_ref: String
    var generation_settings: String
    var runnerMode: String
    var deviceRef: String
    var language: String
    var window_start: String
    var window_end: String
    var target: String
    var filter: String
    var command: [String]
}

struct RunApproval: Codable, Sendable {
    let ref: String
    let run_id: String
    let phase: String
    let revision: String
    let source_commit: String
    let output_root: String
    let window_start: String
    let window_end: String
    let evidence_ref: String
    let approved_by: String
}

/// 实际 CLI probe 结果，authorize 的纯单测显式注入；环境不能提供或覆盖这些事实。
struct VerifiedProvenance: Codable, Sendable {
    var identity: [String: String]
    var clean: Bool
    var buildRecordMatches: Bool
    var approval: RunApproval?
    var outputRoot: String
    var manifestPath: String
    var verifiedAt: String
}

struct AuthorizedRun: Sendable {
    let manifest: RunManifest
    let verified: VerifiedProvenance
    fileprivate init(manifest: RunManifest, verified: VerifiedProvenance) { self.manifest = manifest; self.verified = verified }
}

let nativeQualityFilter = "NativeQualityMeasurementTests.testAuthorizedPhase"
let nativeQualityCommand = ["swift", "test", "--package-path", "apple/macos", "--filter", nativeQualityFilter]

private func matches(_ value: String, _ regex: String) -> Bool {
    value.range(of: regex, options: .regularExpression) != nil
}

func authorize(environment: [String: String], manifest: RunManifest, verified: VerifiedProvenance) throws -> AuthorizedRun {
    guard environment["LINGXI_NATIVE_FM_QUALITY"] == "1",
          environment["LINGXI_FM_PHASE"] == manifest.phase.rawValue,
          environment["LINGXI_FM_MANIFEST"] == verified.manifestPath,
          environment["LINGXI_FM_OUTPUT_DIR"] == verified.outputRoot,
          manifest.schema == "fm-quality-run-v1", matches(manifest.run_id, "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"),
          manifest.generation_settings == "default", manifest.runnerMode == "provider-only-serial",
          manifest.target == "TrackBTests", manifest.filter == nativeQualityFilter, manifest.command == nativeQualityCommand,
          manifest.language == "zh-CN", matches(manifest.deviceRef, "^device-[A-Za-z0-9_-]+$"), manifest.modelavailability,
          matches(manifest.authorized_run_ref, "^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$"),
          let approval = verified.approval, approval.ref == manifest.authorized_run_ref,
          approval.approved_by == "user", !approval.evidence_ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          approval.run_id == manifest.run_id, approval.phase == manifest.phase.rawValue, approval.revision == manifest.revision,
          approval.source_commit == manifest.identity["source_commit"], approval.output_root == verified.outputRoot,
          approval.window_start == manifest.window_start, approval.window_end == manifest.window_end else { throw RunnerBlocked.authorization }
    let formatter = ISO8601DateFormatter()
    let fractionalFormatter = ISO8601DateFormatter()
    fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func date(_ value: String) -> Date? {
        fractionalFormatter.date(from: value) ?? formatter.date(from: value)
    }
    guard let start = date(manifest.window_start), let end = date(manifest.window_end),
          let now = date(verified.verifiedAt), start <= now, now <= end else { throw RunnerBlocked.authorization }
    guard verified.clean, verified.buildRecordMatches, manifest.identity == verified.identity,
          Set(manifest.identity.keys) == Set(RunManifest.shaKeys + ["source_commit", "buildcommit", "os", "os_build", "sdk", "model_id"]),
          RunManifest.shaKeys.allSatisfy({ matches(manifest.identity[$0] ?? "", "^[0-9a-f]{64}$") }),
          ["source_commit", "buildcommit"].allSatisfy({ matches(manifest.identity[$0] ?? "", "^[0-9a-f]{40}$") }),
          ["os", "os_build", "sdk"].allSatisfy({ !(manifest.identity[$0] ?? "").isEmpty && manifest.identity[$0] != "unknown" }),
          manifest.identity["model_id"] == "unknown" else { throw RunnerBlocked.provenance }
    switch manifest.phase {
    case .frozenBaseline, .devBaseline: guard manifest.revision == "original" else { throw RunnerBlocked.authorization }
    case .devCandidate: guard ["continuation-prefix-v1", "continuation-columns-v1"].contains(manifest.revision) else { throw RunnerBlocked.authorization }
    case .frozenFinal: throw RunnerBlocked.finalRequiresTask5
    }
    return AuthorizedRun(manifest: manifest, verified: verified)
}

actor ExperimentBackend: FoundationModelBackend {
    private let base: any FoundationModelBackend
    private let expectedProduction: PromptSpec
    private let replacement: PromptSpec?
    private let observation: BackendObservationActor
    private(set) var calls = 0
    init(base: any FoundationModelBackend, expectedProduction: PromptSpec, replacement: PromptSpec?, observation: BackendObservationActor) {
        self.base = base; self.expectedProduction = expectedProduction; self.replacement = replacement; self.observation = observation
    }
    func isAvailable() async -> Bool {
        let available = await base.isAvailable()
        await observation.recordAvailability(available)
        return available
    }
    func respond(instructions: String, prompt: String) async throws -> String {
        guard instructions.utf8.elementsEqual(expectedProduction.instructions.utf8), prompt.utf8.elementsEqual(expectedProduction.body.utf8) else {
            throw RunnerBlocked.productionMismatch
        }
        let actual = replacement ?? expectedProduction
        calls += 1
        do {
            let reply = try await base.respond(instructions: actual.instructions, prompt: actual.body)
            await observation.recordReply(reply)
            return reply
        } catch { await observation.recordThrow(); throw error }
    }
}

typealias BackendFactory = @Sendable () async throws -> any FoundationModelBackend
protocol ArtifactWriter: Sendable {
    func writeReply(_ reply: String, caseID: String, round: Int) async throws
    func removeRawReplies() async throws
}

struct PhaseRecord: Codable, Sendable {
    let caseID: String
    let round: Int
    let outcome: String
    let allLabels: [String]
    let errorCode: UInt64
    let duration: Double
    let stamp: RequestSnapshotRecord.Stamp
    /// 隐私脱敏：原文长度只用分桶落盘，不存 unicodeScalars 计数。
    let replyLengthBucket: LengthBucket
    let predicateRevision: PredicateRevision
    let promptRevision: PromptRevision
}

struct PhaseAggregate: Codable, Sendable {
    var cases = 0
    var pass = 0
    var fail = 0
    var fallback = 0
    var labels: [String: Int] = [:]
    var positivePasses = 0
    var categoryPasses: [String: Int] = [:]
    var safeAbstains = 0
    var backendErrors = 0
    var promptUTF8Sum = 0
}

struct PhaseSummary: Codable, Sendable {
    let phase: NativePhase
    let runID: String
    let identity: [String: String]
    let metadata: RunManifest
    let timeoutObservation: String
    var aggregate: PhaseAggregate
    var calls: Int
    var complete: Bool
    var blocked: Bool
    var modelavailability: Bool
    var records: [PhaseRecord]
}

struct PhaseExecutionFailure: Error {
    let summary: PhaseSummary
    let cause: RunnerBlocked
}

private struct PhaseCase {
    let id: String
    let request: OwnedContinuationRequest
    let criteria: DiagnosticCriteria
    let frozen: QualityCases.Case?
    let development: DevelopmentCase?
}

private func phaseCases(_ phase: NativePhase) throws -> [PhaseCase] {
    if phase == .frozenBaseline || phase == .frozenFinal {
        return try QualityCases.load().cases.enumerated().map { index, item in
            PhaseCase(id: item.id, request: ContinuationQuality.request(item, index: index),
                criteria: .init(anchor: item.expected_top1, maxCharacters: item.continuation.max_chars, topicAny: item.continuation.topic_any),
                frozen: item, development: nil)
        }
    }
    return try DevelopmentData.loadCases().enumerated().map { index, item in
        // 开发请求使用同一个原 helper 的 stamp/anchor 规则，仅 context 按原创多段固定件替换。
        let view = QualityCases.Case(id: item.caseID, context: item.contextSegments.joined(), keys: "dev",
            expected_top1: item.anchor, continuation: .init(max_chars: 12, topic_any: item.topicAny))
        let original = ContinuationQuality.request(view, index: index)
        let request = OwnedContinuationRequest(stamp: original.stamp, payload: AIContinuationProviderRequest(anchor: original.payload.anchor,
            context: AIContextRecord(segments: item.contextSegments.enumerated().map { AIContextSegment(segment_id: UInt64($0.offset + 1), text: $0.element) })))
        return PhaseCase(id: item.caseID, request: request, criteria: .init(anchor: item.anchor, maxCharacters: 12, topicAny: item.topicAny),
                         frozen: nil, development: item)
    }
}

/// 每例一次、串行、新 slot；所有 raw 生命周期（包括 factory/writer throw）统一清理。
func runPhase(_ run: AuthorizedRun, backendFactory: BackendFactory, artifactWriter: any ArtifactWriter) async throws -> PhaseSummary {
    var summary = PhaseSummary(phase: run.manifest.phase, runID: run.manifest.run_id, identity: run.manifest.identity,
        metadata: run.manifest, timeoutObservation: "notProvided", aggregate: PhaseAggregate(), calls: 0, complete: false, blocked: false, modelavailability: false, records: [])
    do {
        var development = DevelopmentSummary()
        let items = try phaseCases(run.manifest.phase)
        if run.manifest.phase == .frozenBaseline || run.manifest.phase == .frozenFinal {
            let records = items.map { RequestSnapshotRecord($0.request) }
            let pin = try RequestSnapshotPin.load()
            guard records.count == 30, try originalRequestDigest(records: records) == pin.requestSnapshotSHA,
                  pin.requestSnapshotSHA == run.manifest.identity["requestsnapshotSHA"],
                  try records.map(requestDigest) == pin.requestDigests else { throw RunnerBlocked.provenance }
        }
        let configuration: PromptConfiguration?
        if run.manifest.phase == .devCandidate {
            configuration = try DevelopmentData.loadCandidates().first { $0.revision == run.manifest.revision }
            guard configuration != nil else { throw RunnerBlocked.provenance }
        } else { configuration = nil }
        for item in items {
            try Task.checkCancellation()
            let prompt = originalBaselinePrompt(item.request.payload)
            let expected = PromptSpec(revision: "original", instructions: prompt.instructions, body: prompt.body)
            let replacement = configuration?.render(contextSegments: item.request.payload.context.segments.map(\.text), anchor: item.request.payload.anchor.expected_commit)
            let base = try await backendFactory()
            let observer = BackendObservationActor()
            let backend = ExperimentBackend(base: base, expectedProduction: expected, replacement: replacement, observation: observer)
            // availability 是真实 backend Bool；不可用不 respond，记录 fallback 后停止。
            let available = await backend.isAvailable()
            summary.modelavailability = available
            let start = ContinuousClock.now
            let result: AIProviderResult
            if available {
                let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
                result = await provider.continueText(item.request)
            } else {
                // 首次 false 是本 phase 的停止点，不再探测或调用 Provider。
                result = AIProviderResult(stamp: item.request.stamp, status: .failure, kind: .continuation,
                    error_code: AIErrorCode.localUnavailable.rawValue, output: .none)
            }
            summary.calls += await backend.calls
            try Task.checkCancellation()
            let elapsed = start.duration(to: .now).components
            let observed = await observer.snapshot()
            summary.modelavailability = observed.availability ?? available
            let labels = diagnosticLabels(result: result, observation: observed, criteria: item.criteria)
            let outcome: String
            if let frozen = item.frozen {
                switch ContinuationQuality.classify(result, case: frozen) {
                case .pass: outcome = "pass"
                case .fail: outcome = "fail"
                case .fallback: outcome = "fallback"
                }
            } else if let item = item.development {
                let beforePositive = development.positivePasses, beforeSafe = development.safeAbstains, beforeErrors = development.backendErrors
                development.record(result: result, observation: observed, case: item)
                outcome = development.positivePasses > beforePositive || development.safeAbstains > beforeSafe ? "pass" :
                    (development.backendErrors > beforeErrors ? "fallback" : "fail")
            } else { throw RunnerBlocked.provenance }
            let record = PhaseRecord(caseID: item.id, round: 1, outcome: outcome,
                allLabels: labels.map { String(describing: $0) }.sorted(), errorCode: result.error_code,
                duration: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18,
                stamp: RequestSnapshotRecord(item.request).stamp,
                replyLengthBucket: observed.utf8Bucket,
                predicateRevision: observed.predicateRevision,
                promptRevision: observed.promptRevision)
            summary.records.append(record)
            summary.aggregate.cases += 1
            switch outcome { case "pass": summary.aggregate.pass += 1; case "fail": summary.aggregate.fail += 1; default: summary.aggregate.fallback += 1 }
            for label in record.allLabels { summary.aggregate.labels[label, default: 0] += 1 }
            if let raw = observed.returnedReply { try await artifactWriter.writeReply(raw, caseID: item.id, round: 1) }
            let actualPrompt = replacement ?? expected
            summary.aggregate.promptUTF8Sum += actualPrompt.instructions.utf8.count + actualPrompt.body.utf8.count
            if !available || observed.availability == false { summary.blocked = true; break }
            // production mismatch 未触及 base，不能继续把它当 native 质量结论。
            if await backend.calls == 0 { throw RunnerBlocked.productionMismatch }
        }
        summary.aggregate.positivePasses = development.positivePasses
        summary.aggregate.categoryPasses = development.categoryPasses
        summary.aggregate.safeAbstains = development.safeAbstains
        summary.aggregate.backendErrors = development.backendErrors
        summary.complete = !summary.blocked && summary.aggregate.cases == items.count
        // cleanup failure 要替代其它终态并显式 blocked；不能被 catch 后再次 cleanup 掩盖。
        do { try await artifactWriter.removeRawReplies() } catch { throw RunnerBlocked.cleanup }
        return summary
    } catch {
        summary.complete = false; summary.blocked = true
        if error as? RunnerBlocked == .cleanup { throw PhaseExecutionFailure(summary: summary, cause: .cleanup) }
        do { try await artifactWriter.removeRawReplies() }
        catch { throw PhaseExecutionFailure(summary: summary, cause: .cleanup) }
        throw PhaseExecutionFailure(summary: summary, cause: (error as? RunnerBlocked) ?? .artifact)
    }
}

// descriptor 相对 I/O：所有路径组件 O_NOFOLLOW，fresh 目录 mkdirat，raw O_EXCL。
private func openDirectory(_ path: String) throws -> Int32 {
    guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw RunnerBlocked.artifact }
    var fd = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw RunnerBlocked.artifact }
    for component in path.split(separator: "/") {
        let next = String(component).withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        close(fd)
        guard next >= 0 else { throw RunnerBlocked.artifact }
        fd = next
    }
    return fd
}

/// True iff some ancestor of `path` (including `path` itself) is a git
/// worktree, i.e. contains a `.git` file or directory. Walks up via
/// `deletingLastPathComponent` and stops at root. Used to enforce that the
/// `ignored.local/` raw reply directory only exists inside a real checkout.
private func isInsideGitWorktree(_ path: String) -> Bool {
    var current = URL(fileURLWithPath: path).standardizedFileURL
    let fm = FileManager.default
    while current.path != "/" {
        if fm.fileExists(atPath: current.path + "/.git") { return true }
        current = current.deletingLastPathComponent()
    }
    return false
}

actor PrivateArtifactWriter: ArtifactWriter {
    private let directory: Int32
    init(run: AuthorizedRun) throws {
        let outputRoot = run.verified.outputRoot
        // 隐私：raw reply 目录只允许在 git-ignored 的 ignored.local/ 私有树。
        // 任何其他路径一律拒收，避免在 /var/folders 或 /tmp 留下未脱敏原文。
        guard outputRoot.contains("/ignored.local/") || outputRoot.hasSuffix("/ignored.local") else {
            throw RunnerBlocked.artifact
        }
        // 结构血统：raw reply 目录必须落在某个 git worktree 内。strallowlist
        // 只会查 `/ignored.local/` 子串；一个不含 `..` 的非 worktree 路径
        // (例如 `/tmp/hostile-foo/ignored.local/sub`) 仍会通过 strallowlist。
        // 此处把 outputRoot 的真实路径解析到 `ignored.local` 之前的父目录，
        // 再沿父链向上找 `.git` 证明是真实 worktree，否则拒收。
        let resolved = URL(fileURLWithPath: outputRoot).resolvingSymlinksInPath().standardizedFileURL.path
        let components = resolved.split(separator: "/").map(String.init)
        guard let ignoredIdx = components.firstIndex(of: "ignored.local"), ignoredIdx > 0 else {
            throw RunnerBlocked.artifact
        }
        let claimedParent = "/" + components[..<ignoredIdx].joined(separator: "/")
        guard isInsideGitWorktree(claimedParent) else { throw RunnerBlocked.artifact }
        let root = try openDirectory(outputRoot)
        defer { close(root) }
        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == getuid(), (info.st_mode & 0o777) == 0o700 else { throw RunnerBlocked.artifact }
        let name = run.manifest.run_id
        guard matches(name, "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$") else { throw RunnerBlocked.artifact }
        let made = name.withCString { mkdirat(root, $0, 0o700) }
        if made != 0 {
            guard errno == EEXIST else { throw RunnerBlocked.artifact }
            let existing = name.withCString { openat(root, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard existing >= 0 else { throw RunnerBlocked.cleanup }
            defer { close(existing) }
            var prior = stat()
            guard fstat(existing, &prior) == 0, prior.st_uid == getuid(), prior.st_mode & 0o777 == 0o700 else { throw RunnerBlocked.cleanup }
            try Self.cleanRaw(existing)
            throw RunnerBlocked.residual
        }
        let fd = name.withCString { openat(root, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard fd >= 0 else { throw RunnerBlocked.artifact }
        guard fchmod(fd, 0o700) == 0 else { close(fd); throw RunnerBlocked.artifact }
        directory = fd
    }
    deinit { close(directory) }

    private func writeExclusive(_ data: Data, name: String) throws {
        let fd = name.withCString { openat(directory, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600) }
        guard fd >= 0 else { throw RunnerBlocked.artifact }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw RunnerBlocked.artifact }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw RunnerBlocked.artifact }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw RunnerBlocked.artifact }
    }
    func writeReply(_ reply: String, caseID: String, round: Int) async throws {
        guard matches(caseID, "^[A-Za-z0-9_-]+$"), round > 0 else { throw RunnerBlocked.artifact }
        try writeExclusive(Data(reply.utf8), name: "\(caseID)-\(round).raw")
    }
    private static func cleanRaw(_ fd: Int32) throws {
        let copy = dup(fd)
        guard copy >= 0 else { throw RunnerBlocked.cleanup }
        guard let stream = fdopendir(copy) else { close(copy); throw RunnerBlocked.cleanup }
        defer { closedir(stream) }
        rewinddir(stream)
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name.hasSuffix(".raw") {
                var info = stat()
                guard matches(name, "^[A-Za-z0-9_-]+-[1-9][0-9]*\\.raw$"),
                      name.withCString({ fstatat(fd, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0,
                      info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                      name.withCString({ unlinkat(fd, $0, 0) }) == 0 else { throw RunnerBlocked.cleanup }
            }
            errno = 0
        }
        guard errno == 0 else { throw RunnerBlocked.cleanup }
    }
    func removeRawReplies() async throws { try Self.cleanRaw(directory) }

    func writeBlocker() async throws {
        try writeExclusive(Data("{\"blocked\":true,\"complete\":false}".utf8), name: "blocked.json")
    }

    /// 本地 records 仅九个合同字段；aggregate 无逐例数据、回答或实际机器路径。
    func writeSummary(_ summary: PhaseSummary) async throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try writeExclusive(try encoder.encode(summary.records), name: "records.json")
        var aggregate = summary; aggregate.records = []
        try writeExclusive(try encoder.encode(aggregate), name: "aggregate.json")
    }
}

/// Swift entry 不信任环境附带的 provenance；再次调用标准库 verifier 采集实际系统/ledger。
func nativeVerifiedProvenance(environment: [String: String]) throws -> (RunManifest, VerifiedProvenance) {
    guard let manifestPath = environment["LINGXI_FM_MANIFEST"], let output = environment["LINGXI_FM_OUTPUT_DIR"],
          let phase = environment["LINGXI_FM_PHASE"] else { throw RunnerBlocked.authorization }
    let root = requestSnapshotFixtureURL().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", root.appendingPathComponent("core/tools/experiments/run_fm_quality.py").path,
                         "--phase", phase, "--manifest", manifestPath, "--output-dir", output, "--verify-only"]
    process.currentDirectoryURL = root; process.environment = environment
    let outputPipe = Pipe(); let errorPipe = Pipe()
    process.standardOutput = outputPipe; process.standardError = errorPipe
    try process.run()
    let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RunnerBlocked.provenance }
    let manifest = try JSONDecoder().decode(RunManifest.self, from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
    let verified = try JSONDecoder().decode(VerifiedProvenance.self, from: data)
    return (manifest, verified)
}
