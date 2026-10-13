import AIHostBridge
import Foundation

/// 端侧模型的最小能力接缝：生产用 Apple Foundation Models，测试注入可控假模型。
/// 只收 owned 字符串，不捕获原文上下文之外的任何对象。
public protocol FoundationModelBackend: Sendable {
    /// 当前设备上模型是否可用（不可用即 L1 fallback，不转云端）。
    func isAvailable() async -> Bool
    /// 一次物理生成；返回前不可被提前释放 slot。
    func respond(instructions: String, prompt: String) async throws -> String
}

/// Track B 本地 Provider（契约 §8）：只走端侧模型，不可用/失败即 L1 fallback，无云端兜底。
///
/// 物理 slot 由 ``LocalModelSlot`` 守住：占不到即 `LocalBusy`，不启动第二个物理调用；
/// `cancel` 只标记，仍待物理返回才释放 slot 并报告 `Cancelled`。结果原样回显 retained stamp。
public struct AppleFoundationModelsProvider: LocalLanguageModelProvider {
    private let backend: any FoundationModelBackend
    private let slot: LocalModelSlot

    public init(backend: any FoundationModelBackend, slot: LocalModelSlot = .shared) {
        self.backend = backend
        self.slot = slot
    }

    public func rank(_ request: OwnedRankRequest) async -> AIProviderResult {
        let candidates = request.payload.snapshot.candidates
        let prompt = AIProviderPrompt.rank(request.payload)
        return await run(request.stamp, kind: .rank, prompt: prompt) { reply in
            AIProviderPrompt.parsePermutation(reply, count: candidates.count).map { order in
                .rank(order.map { candidates[$0].stable_id })
            }
        }
    }

    public func continueText(_ request: OwnedContinuationRequest) async -> AIProviderResult {
        let prompt = AIProviderPrompt.continuation(request.payload)
        return await run(request.stamp, kind: .continuation, prompt: prompt) { reply in
            AIProviderPrompt.parseSuffix(reply).map { .continuation($0) }
        }
    }

    public func cancel(_ stamp: AIRequestStamp) async {
        await slot.cancel(stamp)
    }

    /// 可用性 → 占 slot → 一次物理调用 → 物理返回后释放 slot → 按取消/解析结果终态化。
    private func run(_ stamp: AIRequestStamp, kind: AIRequestKind, prompt: AIProviderPrompt.Text,
                     parse: (String) -> AIProviderOutput?) async -> AIProviderResult {
        guard await backend.isAvailable() else { return Self.failure(stamp, kind, .localUnavailable) }
        let ticket: UInt64
        switch await slot.acquire(for: stamp) {
        case let .acquired(value): ticket = value
        case .busy: return Self.failure(stamp, kind, .localBusy)
        case .cancelled: return Self.cancelled(stamp, kind)
        }
        let reply: String?
        do {
            reply = try await backend.respond(instructions: prompt.instructions, prompt: prompt.body)
        } catch {
            reply = nil
        }
        let cancelled = await slot.release(ticket)
        if cancelled { return Self.cancelled(stamp, kind) }
        guard let reply, let output = parse(reply) else { return Self.failure(stamp, kind, .providerFailure) }
        return AIProviderResult(stamp: stamp, status: .success, kind: kind,
                                error_code: AIErrorCode.none.rawValue, output: output)
    }

    private static func cancelled(_ stamp: AIRequestStamp, _ kind: AIRequestKind) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: .cancelled, kind: kind,
                         error_code: AIErrorCode.cancelled.rawValue, output: .none)
    }

    private static func failure(_ stamp: AIRequestStamp, _ kind: AIRequestKind,
                                _ code: AIErrorCode) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: .failure, kind: kind, error_code: code.rawValue, output: .none)
    }
}
