import AIHostBridge
import Foundation

/// L3 自动纠错 provider 抽象：只认相对句（`AIL3Request`），返回有界相对纠正
/// （`AIL3ProviderRawResult`）。绝不接受绝对文档范围、宿主身份、generation 或 provider proof。
/// 语义校验全部由 Rust `deliverAutoL3` 承担。
public protocol AIL3LanguageModelProvider: Sendable {
    func run(_ request: AIL3Request) async throws -> AIL3ProviderRawResult
    func cancel(requestID: UInt64) async
    func cancelAll() async
}
