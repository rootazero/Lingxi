import AIHostBridge
import CloudAI
import Foundation
import HostSupport

// Task 8：Cloud L2 Provider（契约 §5.6 / Task 5 L2LanguageModelProvider）。
//
// 设计要点：
//  - 复用 Task 7 的 ``CloudL2Transport`` 做 HTTP 收发、``CloudL2Privacy`` 做脱敏、
//    ``CloudL2CandidateTempRegistry`` 做 0 基临时序号、``CloudL2ResponseDecoder`` 做
//    rank + 纠错解码；本任务不重写也不修改这些组件。
//  - rank：一次物理调用同时返回 `.rankWithCorrections(RankWithCorrections)`：rank
//    排序 + ≤2 纠错提案；缺省 rank 用本地 frozenRank；显式 `[]` 视为整包拒绝。
//  - continuation：独立物理 operation。响应包为 `{"continuation": "...", ...}`，
//    在本 Provider 内部做有界词法检查后解析成纯文本。
//  - 任何失败 / 超时 / 取消 / 闸门拒绝 / 非法响应 → 报 `.failure` 或 `.cancelled`，
//    错误码映射到既有 ``AIErrorCode``；**绝不**自动回退到 Local，绝不自动重试，
//    也绝不触发 Track C。
//  - `confidence_bps` 仅作为「是否值得展示」的本地决策依据；不参与本地证据校验。
//  - 输入只来自请求体（V2 snapshot / context / witness），prompt 仅约束为「按已
//    给候选排序 + 严格 JSON」，禁止任何自由联想。

// MARK: - 端点

/// Cloud L2 两个独立 operation 的端点。生产配置由 `CloudL2Config` 注入；测试注入
/// `URLProtocol` stub，禁止真实出网。
public struct CloudL2Endpoint: Sendable, Equatable {
    public let rank: URL
    public let continuation: URL

    public init(rank: URL, continuation: URL) {
        self.rank = rank
        self.continuation = continuation
    }

    /// 生产默认；具体值在 `CloudL2Config` 中以注入为准。
    public static let productionDefault = CloudL2Endpoint(
        rank: URL(string: "https://api.wokey.ai/v1/l2/rank")!,
        continuation: URL(string: "https://api.wokey.ai/v1/l2/continuation")!
    )
}

// MARK: - Provider

public struct CloudL2Provider: L2LanguageModelProvider {
    private let endpoint: CloudL2Endpoint
    private let transport: CloudL2Transport
    private let sendGate: CloudL2SendGate
    /// 注册在本地能力表中的云端模型身份；非服务端回显，用于 calibration 路由。
    private let cloudModelIdentity: L2ModelIdentity?
    private let nowMs: @Sendable () -> UInt64

    public init(endpoint: CloudL2Endpoint = .productionDefault,
                transport: CloudL2Transport,
                sendGate: CloudL2SendGate,
                cloudModelIdentity: L2ModelIdentity? = nil,
                nowMs: @escaping @Sendable () -> UInt64 = { 0 }) {
        self.endpoint = endpoint
        self.transport = transport
        self.sendGate = sendGate
        self.cloudModelIdentity = cloudModelIdentity
        self.nowMs = nowMs
    }

    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        let frozenRank = request.snapshot.candidates.map(\.stable_id)
        let keyText = request.snapshot.phonetic
        let body: CloudL2HTTPBody
        do {
            body = try Self.buildRankBody(
                endpoint: endpoint.rank,
                request: request,
                cloudModelIdentity: cloudModelIdentity
            )
        } catch let error as CloudL2TransportError {
            return Self.failureResult(stamp: request.stamp, kind: .rank,
                                      code: Self.errorCode(for: error), error: error)
        } catch {
            return Self.failureResult(stamp: request.stamp, kind: .rank,
                                      code: AIErrorCode.providerFailure.rawValue, error: error)
        }
        do {
            let data = try await transport.send(body, stamp: request.stamp)
            let decoded = try CloudL2ResponseDecoder.decode(
                data, registry: body.registry, schema: CloudL2WireLimit.v2Schema,
                keyText: keyText, frozenRank: frozenRank
            )
            return AIProviderResult(
                stamp: request.stamp,
                status: .success,
                kind: .rank,
                error_code: AIErrorCode.none.rawValue,
                output: .rankWithCorrections(decoded)
            )
        } catch let error as CloudL2TransportError {
            return Self.failureResult(stamp: request.stamp, kind: .rank,
                                      code: Self.errorCode(for: error), error: error)
        } catch let error as CloudL2ResponseDecoderError {
            return Self.failureResult(stamp: request.stamp, kind: .rank,
                                      code: AIErrorCode.providerFailure.rawValue, error: error)
        } catch {
            return Self.failureResult(stamp: request.stamp, kind: .rank,
                                      code: AIErrorCode.providerFailure.rawValue, error: error)
        }
    }

    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        let body: CloudL2HTTPBody
        do {
            body = try Self.buildContinuationBody(
                endpoint: endpoint.continuation,
                request: request,
                cloudModelIdentity: cloudModelIdentity
            )
        } catch let error as CloudL2TransportError {
            return Self.failureResult(stamp: request.stamp, kind: .continuation,
                                      code: Self.errorCode(for: error), error: error)
        } catch {
            return Self.failureResult(stamp: request.stamp, kind: .continuation,
                                      code: AIErrorCode.providerFailure.rawValue, error: error)
        }
        do {
            let data = try await transport.send(body, stamp: request.stamp)
            let text = try Self.decodeContinuation(data, nowMs: nowMs())
            return AIProviderResult(
                stamp: request.stamp,
                status: .success,
                kind: .continuation,
                error_code: AIErrorCode.none.rawValue,
                output: .continuation(text)
            )
        } catch let error as CloudL2TransportError {
            return Self.failureResult(stamp: request.stamp, kind: .continuation,
                                      code: Self.errorCode(for: error), error: error)
        } catch {
            return Self.failureResult(stamp: request.stamp, kind: .continuation,
                                      code: AIErrorCode.providerFailure.rawValue, error: error)
        }
    }

    public func cancel(_ stamp: AIRequestStamp) async {
        // Cloud 取消不占用 Local slot：仅撤销本 stamp 在闸门中的登记，让 transport 的
        // late callback 丢包；不触碰 LocalModelSlot，不调用 Local provider。
        // ``CloudL2SendGate`` 标 `@MainActor`：用 await 跨 actor 跳到主线程执行撤销。
        await sendGate.revoke(stamp: stamp)
    }

    // MARK: - Body 构造

    private static func buildRankBody(endpoint: URL, request: OwnedRankRequestV2,
                                      cloudModelIdentity: L2ModelIdentity?) throws -> CloudL2HTTPBody {
        try buildBody(
            endpoint: endpoint,
            operation: "rank",
            keyText: request.snapshot.phonetic,
            candidates: request.snapshot.candidates,
            context: request.context,
            cloudModelIdentity: cloudModelIdentity
        )
    }

    private static func buildContinuationBody(endpoint: URL, request: OwnedContinuationRequestV2,
                                              cloudModelIdentity: L2ModelIdentity?) throws -> CloudL2HTTPBody {
        // Continuation：键入文本来自 anchor 的 `expected_commit`（已上屏的 L1 commit）。
        let keyText = request.anchor.expected_commit
        // 候选：用 anchor.candidate 一项作 L1 锚点；本地 L1 候选即上屏的那一条。
        let candidates: [AICandidate] = [request.anchor.candidate]
        return try buildBody(
            endpoint: endpoint,
            operation: "continuation",
            keyText: keyText,
            candidates: candidates,
            context: request.context,
            cloudModelIdentity: cloudModelIdentity
        )
    }

    private static func buildBody(endpoint: URL, operation: String, keyText: String,
                                  candidates: [AICandidate], context: AIContextRecord,
                                  cloudModelIdentity: L2ModelIdentity?) throws -> CloudL2HTTPBody {
        // 1. 脱敏 + 越界：key 必须非空且 ≤4 KiB；任一被改写即拒。
        let keyRedaction = try CloudL2Privacy.prepare(keyText, maxUTF8: CloudL2Limit.maxKeyUTF8)
        guard !keyRedaction.wasChanged else {
            throw CloudL2TransportError.redactedChanged
        }
        // 2. 候选临时序号 + 脱敏；空候选拒（rank 至少要有原序）。
        let stableIDs = candidates.map(\.stable_id)
        let registry = try CloudL2CandidateTempRegistry(stableIDs: stableIDs)
        var candidateRedactions: [CloudL2Redaction] = []
        candidateRedactions.reserveCapacity(candidates.count)
        for cand in candidates {
            let r = try CloudL2Privacy.prepare(cand.text, maxUTF8: CloudL2Limit.maxCandidateTextUTF8)
            guard !r.wasChanged else { throw CloudL2TransportError.redactedChanged }
            candidateRedactions.append(r)
        }
        // 3. 上下文：分段脱敏，长度超即拒。
        guard context.segments.count <= CloudL2Limit.maxContextSegments else {
            throw CloudL2TransportError.payloadOversized
        }
        var contextRedactions: [CloudL2Redaction] = []
        contextRedactions.reserveCapacity(context.segments.count)
        for seg in context.segments {
            let r = try CloudL2Privacy.prepare(seg.text, maxUTF8: CloudL2Limit.maxContextSegmentUTF8)
            contextRedactions.append(r)
        }
        // 4. body：上行的 candidates 文本用脱敏后的版本（与原候选 stable_id 不挂钩）。
        let bodyCandidates: [CloudL2RequestBody.Candidate] = zip(candidates.indices, candidates).map { idx, cand in
            CloudL2RequestBody.Candidate(tempIndex: UInt32(idx), text: candidateRedactions[idx].redacted)
        }
        let bodyContextStrings: [String] = contextRedactions.map(\.redacted)
        let body = CloudL2RequestBody(
            operation: operation,
            schema: CloudL2WireLimit.v2Schema,
            key: keyRedaction.redacted,
            candidates: bodyCandidates,
            context: bodyContextStrings,
            modelIdentity: cloudModelIdentity
        )
        let payload = try CloudL2BodyEncoder.encode(body)
        return CloudL2HTTPBody(
            endpoint: endpoint,
            operation: operation,
            schema: CloudL2WireLimit.v2Schema,
            modelIdentity: cloudModelIdentity,
            keyRedaction: keyRedaction,
            candidateRedactions: candidateRedactions,
            contextRedactions: contextRedactions,
            payload: payload,
            registry: registry
        )
    }

    // MARK: - Continuation 响应解码

    private static let continuationAllowedTopLevel: Set<String> = Set([
        CloudL2ResponseField.operation.rawValue,
        CloudL2ResponseField.schema.rawValue,
        "continuation"
    ])

    private static func decodeContinuation(_ data: Data, nowMs: UInt64) throws -> String {
        try CloudL2LexicalJSONCheck.check(data, allowedTopLevel: continuationAllowedTopLevel)
        let envelope = try JSONDecoder().decode(ContinuationEnvelope.self, from: data)
        let trimmed = envelope.continuation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= AIProviderPrompt.suffixBytes else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("continuation_text")
        }
        _ = nowMs
        return trimmed
    }

    private struct ContinuationEnvelope: Decodable {
        let operation: String
        let schema: UInt32
        let continuation: String
    }

    // MARK: - 错误码映射

    private static func errorCode(for error: CloudL2TransportError) -> UInt64 {
        switch error {
        case .productionDenied, .hostNotAllowed, .endpointInvalid, .tokenInvalid,
             .tokenLifetimeExceeded, .tokenOriginMismatch, .evidenceInvalid,
             .evidenceOriginMismatch, .invalidEvidenceBinding, .modelIdentityOversized,
             .endpointStale, .consentStale, .configStale, .generationStale,
             .sessionStale, .targetUnconfigured, .notActivated, .secureInputActive,
             .contentBindingMismatch, .gateClosed:
            return AIErrorCode.gateRejected.rawValue
        case .requestRevoked, .transportCancelled:
            return AIErrorCode.cancelled.rawValue
        case .transportTimedOut:
            return AIErrorCode.timeout.rawValue
        case .payloadOversized, .payloadEmpty, .emptyKey, .redactedChanged,
             .responseOversized, .redirectRejected, .invalidResponse,
             .httpStatus, .rankExplictlyEmpty:
            return AIErrorCode.transport.rawValue
        }
    }

    private static func failureResult(stamp: AIRequestStamp, kind: AIRequestKind,
                                      code: UInt64, error: Error) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: .failure, kind: kind,
                         error_code: code, output: .none)
    }
}
