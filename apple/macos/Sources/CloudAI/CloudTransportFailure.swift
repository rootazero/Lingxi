import Foundation

/// 云端传输故障的**集中分类**（代理故障退避任务）。
///
/// 设计前提（来自真实网络环境）：OpenClash Fake-IP / TUN 透明代理下，应用层
/// **看不到**任何显式代理配置——`URLSessionConfiguration.connectionProxyDictionary`
/// 与系统代理设置都不反映 TUN 路径。因此任何「检查代理配置再决定行为」的分类都是
/// 伪命题：故障只能从**实际观测到的请求结果**推断。
///
/// 因此本文件只做一件事：把一次出网尝试的**可观测结果**映射到一个穷尽的分类集合，
/// 让 `CloudNetworkHealth` 只对「路径故障」计数，而不会把服务端错误或本地取消
/// 误判成网络不可用。
///
/// 分类要点：
/// - 本地取消（`CancellationError` / `Task.isCancelled` / provider 取消墓碑命中）
///   一律是 `.cancelled`，**不**计入路径故障冷却。
/// - `URLError.cancelled`（-999）但**没有**本地取消证据：透明代理撕裂连接时
///   CFNetwork 也会给 -999。此时**不得**误报为取消，按路径故障计入冷却。
/// - HTTP 429 / 5xx / 4xx / 非 HTTP 响应：网络是通的（服务器或配额问题），
///   **不**计入路径故障冷却。
public enum CloudTransportFailure: Error, Equatable, Sendable {

    /// 已确认的本地取消：`CancellationError`、`Task.isCancelled == true` 或取消墓碑命中。
    case cancelled

    /// -999 且无本地取消证据：透明代理撕裂连接 / CFNetwork 内部 abort。
    ///
    /// 不误报为取消；按路径故障计数（`isPathFault == true`）。
    case cancelledUnattributed

    /// 应用不可见的路径故障：DNS / 连接 / TLS / 超时 / 连接重置等。
    ///
    /// 在 OpenClash Fake-IP/TUN 失败场景中，最常见的观测值是**超时**
    /// （云端 L2 预算约 7700ms，transport 的 10s 只是物理上限），所以超时是一等公民。
    case pathUnreachable(reason: PathReason, underlying: URLError.Code?)

    /// HTTP 429。计入「配额」语义，不计入路径故障冷却。
    case rateLimited(retryAfter: TimeInterval?)

    /// HTTP 5xx（或 408）：网络通、服务器坏。不计入路径故障冷却。
    case serverUnavailable(status: Int)

    /// 其它 HTTP 状态（4xx 等）。不计入路径故障冷却。
    case httpStatus(Int)

    /// 非 HTTP 响应 / 协议层失败。不计入路径故障冷却。
    case invalidResponse

    /// 冷却期内：零网络请求被发出。
    case coolingDown(retryAfter: TimeInterval)

    /// 路径故障的具体归因。
    public enum PathReason: String, Equatable, Sendable {
        case dns
        case connect
        case tls
        case timeout
        case reset
        /// 无法进一步归因的路径故障（含未知 URL 错误码、其它传输层错误）。
        case unreachable
    }

    /// 是否计入路径故障冷却（路径熔断）。
    ///
    /// 只有「路径不可达」和「无本地取消证据的 -999」计数；429 / 5xx / 4xx /
    /// 无效响应 / 本地取消 / 冷却中都不计数。
    public var isPathFault: Bool {
        switch self {
        case .pathUnreachable, .cancelledUnattributed:
            return true
        case .cancelled, .rateLimited, .serverUnavailable, .httpStatus, .invalidResponse, .coolingDown:
            return false
        }
    }

    /// 是否是**本地**取消（可安全向上层报 cancelled，不必报网络故障）。
    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }

    /// 供日志 / 上层错误映射使用的稳定短描述（不含任何用户文本）。
    public var diagnosticLabel: String {
        switch self {
        case .cancelled:
            return "cancelled"
        case .cancelledUnattributed:
            return "cancelled_unattributed"
        case .pathUnreachable(let reason, let underlying):
            if let underlying {
                return "path_unreachable:\(reason.rawValue):\(underlying.rawValue)"
            }
            return "path_unreachable:\(reason.rawValue)"
        case .rateLimited:
            return "rate_limited"
        case .serverUnavailable(let status):
            return "server_unavailable:\(status)"
        case .httpStatus(let status):
            return "http_status:\(status)"
        case .invalidResponse:
            return "invalid_response"
        case .coolingDown:
            return "cooling_down"
        }
    }
}

// MARK: - 分类器

/// 故障分类器：把一次出网尝试的观测结果映射到 ``CloudTransportFailure``。
///
/// 判定顺序（顺序本身是契约的一部分）：
/// 1. `CancellationError` → `.cancelled`；
/// 2. `Task.isCancelled == true` → `.cancelled`（本地取消证据优先于错误码）；
/// 3. `-999`（`URLError.cancelled`）且无本地取消证据 → `.cancelledUnattributed`；
/// 4. 其余 URL 错误按码归因；未知码按路径故障处理（保守：宁可冷却也不误报成功）。
public enum CloudFailureClassifier {

    /// 分类一次传输错误。
    ///
    /// - Parameters:
    ///   - error: 捕获到的错误。
    ///   - taskCancelled: 调用点观测到的 `Task.isCancelled`（本地取消证据）。
    public static func classify(error: Error, taskCancelled: Bool) -> CloudTransportFailure {
        if error is CancellationError { return .cancelled }
        if taskCancelled { return .cancelled }
        if let failure = error as? CloudTransportFailure { return failure }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return classify(urlErrorCode: URLError.Code(rawValue: nsError.code))
        }
        if let urlError = error as? URLError {
            return classify(urlErrorCode: urlError.code)
        }
        // 非 URL 域错误：来源不明，按路径故障保守处理（否则会在网络不可用时
        // 继续每次出网，违背退避目的）。
        return .pathUnreachable(reason: .unreachable, underlying: nil)
    }

    /// 按 `URLError.Code` 归因。
    public static func classify(urlErrorCode code: URLError.Code) -> CloudTransportFailure {
        switch code {
        case .cancelled:
            // 无本地取消证据的 -999：透明代理撕裂连接，按路径故障处理。
            return .cancelledUnattributed
        case .timedOut:
            return .pathUnreachable(reason: .timeout, underlying: code)
        case .cannotFindHost, .dnsLookupFailed:
            return .pathUnreachable(reason: .dns, underlying: code)
        case .cannotConnectToHost:
            return .pathUnreachable(reason: .connect, underlying: code)
        case .networkConnectionLost:
            return .pathUnreachable(reason: .reset, underlying: code)
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,
             .serverCertificateUntrusted,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return .pathUnreachable(reason: .tls, underlying: code)
        case .notConnectedToInternet:
            return .pathUnreachable(reason: .unreachable, underlying: code)
        case .badURL, .unsupportedURL, .badServerResponse:
            // 请求构造 / 协议层问题：既不是路径故障，也不是网络问题。
            return .invalidResponse
        default:
            // 未知 URL 错误码：按路径故障保守处理。
            return .pathUnreachable(reason: .unreachable, underlying: code)
        }
    }

    /// 分类一次 HTTP 状态。
    ///
    /// 429 → `.rateLimited`；5xx 与 408 → `.serverUnavailable`；其它非 2xx → `.httpStatus`。
    /// 三者都**不**计入路径故障冷却。
    public static func classify(statusCode: Int, retryAfter: TimeInterval? = nil) -> CloudTransportFailure {
        if statusCode == 429 { return .rateLimited(retryAfter: retryAfter) }
        if statusCode == 408 || (500...599).contains(statusCode) {
            return .serverUnavailable(status: statusCode)
        }
        return .httpStatus(statusCode)
    }
}
