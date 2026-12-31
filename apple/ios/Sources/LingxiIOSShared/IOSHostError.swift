import Foundation

/// Rust's non-sensitive frame error, copied before the next handle call.
public struct IOSFrameError: Equatable, Sendable {
    public let stage: UInt32
    public let code: UInt32
    public let recoverable: Bool
    public let userVisible: Bool
    public let detail: String

    public init(stage: UInt32, code: UInt32, recoverable: Bool, userVisible: Bool, detail: String) {
        self.stage = stage
        self.code = code
        self.recoverable = recoverable
        self.userVisible = userVisible
        self.detail = detail
    }
}

public enum IOSHostError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case invalidFrame(String)
    case invalidDeliveryBatch(String)
    indirect case promotionFrameCopyFailed(IOSHostError)
    case invalidStatistics(String)
    case invalidLearningStatistics(String)
    case invalidDictionaryInfo(String)
    case ffi(IOSFrameError)
    case destroyed
}

extension IOSHostError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(detail): "配置无效：\(detail)"
        case let .promotionFrameCopyFailed(cause): cause.errorDescription
        case let .invalidDeliveryBatch(detail): "Rust 投递返回批次无效：\(detail)"
        case let .invalidFrame(detail): "Rust 帧无效：\(detail)"
        case let .invalidStatistics(detail): "统计快照无效：\(detail)"
        case let .invalidLearningStatistics(detail): "学习统计无效：\(detail)"
        case let .invalidDictionaryInfo(detail): "词库诊断无效：\(detail)"
        case let .ffi(error): "Rust 操作失败（阶段 \(error.stage)，代码 \(error.code)）"
        case .destroyed: "Rust 输入主机已销毁。"
        }
    }
}
