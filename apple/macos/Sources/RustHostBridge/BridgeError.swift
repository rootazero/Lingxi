import Foundation

/// 跨 FFI 边界的结构化错误（非敏感）。
///
/// 只携带 ABI 的整数编码与**固定**的宿主侧描述——绝不包含用户输入、候选文本或
/// 路径等 PII（spec §9.2）。`detail` 由 Swift 侧按 ``stage`` 生成，不读取 Rust 的
/// `error_detail`（该字段只允许出现在帧里，且同样要求非敏感）。
///
/// `status` 是入口返回的 `LxStatus`；`stage` 是 `LX_STAGE_*`；`code` 是帧内的
/// `error_code`（仅帧级错误使用）。创建 / 落盘这类**无帧**入口只用 `status` + `stage`。
public struct BridgeError: LocalizedError, Equatable, Sendable {
    /// `LxStatus` 原始值（0 = OK；非 0 由各入口返回）。
    public let status: UInt32
    /// `LX_STAGE_*`。
    public let stage: UInt32
    /// 帧内 `error_code`（无帧入口等于 `status`）。
    public let code: UInt32
    /// 宿主侧生成的**非敏感**描述。
    public let detail: String

    public var errorDescription: String? { detail }

    public init(status: UInt32, stage: UInt32, code: UInt32? = nil, detail: String) {
        self.status = status
        self.stage = stage
        self.code = code ?? status
        self.detail = detail
    }
}

/// `LxStatus` 冻结取值（Swift 侧常量，避免在纯目标里依赖 C 符号）。
public enum BridgeStatus {
    public static let ok: UInt32 = 0
    public static let invalidArgument: UInt32 = 1
    public static let invalidUtf8: UInt32 = 2
    public static let invalidEvent: UInt32 = 3
    public static let staleResult: UInt32 = 4
    public static let notFound: UInt32 = 5
    public static let backpressure: UInt32 = 6
    public static let transactionRejected: UInt32 = 7
    public static let internalError: UInt32 = 8
}

/// `LX_STAGE_*` 冻结取值。
public enum BridgeStage {
    public static let none: UInt32 = 0
    public static let abi: UInt32 = 1
    public static let config: UInt32 = 2
    public static let dict: UInt32 = 3
    public static let learn: UInt32 = 4
    public static let event: UInt32 = 5
    public static let frame: UInt32 = 6
    public static let persist: UInt32 = 7
    public static let maintain: UInt32 = 8
}

/// `LX_ERROR_FLAG_*` 冻结位域。
public enum BridgeErrorFlag {
    public static let recoverable: UInt32 = 1 << 0
    public static let userVisible: UInt32 = 1 << 1
}

public extension BridgeError {
    /// 创建失败时映射到「词库不可用」所需的判断（spec §9.4）。
    ///
    /// 词典缺失 / 损坏 / 不兼容统一表现为 `create` 失败；此处只判断状态是否为
    /// 明确的「未找到」，其余失败同样视为词库不可用（宿主一律展示同一提示）。
    var isDictionaryUnavailable: Bool {
        status == BridgeStatus.notFound || stage == BridgeStage.dict
    }

    /// 由 `LxStatus` 与 stage 生成非敏感描述。
    static func from(status: UInt32, stage: UInt32) -> BridgeError {
        BridgeError(status: status, stage: stage, detail: Self.describe(status: status, stage: stage))
    }

    private static func describe(status: UInt32, stage: UInt32) -> String {
        switch status {
        case BridgeStatus.invalidArgument: return "参数非法"
        case BridgeStatus.invalidUtf8: return "非 UTF-8 编码"
        case BridgeStatus.invalidEvent: return "非法事件"
        case BridgeStatus.staleResult: return "结果过期"
        case BridgeStatus.notFound: return "词库文件未找到"
        case BridgeStatus.backpressure: return "背压"
        case BridgeStatus.transactionRejected: return "事务被拒绝"
        case BridgeStatus.internalError: return "内部错误"
        default: return "未知状态码 \(status)"
        }
    }
}
