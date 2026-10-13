import AIHostBridge
import Foundation

/// Track C 改写 Provider 接缝（只在用户显式确认后由 Scheduler 驱动）。
public protocol CloudRewriteProvider: Sendable {
    func rewrite(_ request: OwnedRewriteRequest) async -> AIProviderResult
    func cancel(_ stamp: AIRequestStamp) async
}

/// 测试与离线开发用的确定性改写 Provider：不访问任何网络，原样回显脱敏文本。
/// 空文本按 Provider failure 处理，绝不伪造结果。
public struct MockCloudProvider: CloudRewriteProvider {
    public init() {}

    public func rewrite(_ request: OwnedRewriteRequest) async -> AIProviderResult {
        let text = request.payload.redacted
        guard !text.isEmpty else {
            return AIProviderResult(stamp: request.stamp, status: .failure, kind: .rewrite,
                                    error_code: AIErrorCode.providerFailure.rawValue, output: .none)
        }
        return AIProviderResult(stamp: request.stamp, status: .success, kind: .rewrite,
                                error_code: AIErrorCode.none.rawValue, output: .rewrite(text))
    }

    public func cancel(_ stamp: AIRequestStamp) async {}
}
