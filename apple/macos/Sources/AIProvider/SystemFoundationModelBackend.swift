import Foundation
import FoundationModels

/// 生产 backend：`SystemLanguageModel.default` 的真实 availability + 每次新建 session。
///
/// FoundationModels 没有 `session.cancel()`；取消只由 ``LocalModelSlot`` 标记，物理返回后丢弃。
/// 不可用时不走任何 URLSession / 云端 fallback（契约 §8）。
public struct SystemFoundationModelBackend: FoundationModelBackend {
    public init() {}

    public func isAvailable() async -> Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    public func respond(instructions: String, prompt: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt).content
    }
}
