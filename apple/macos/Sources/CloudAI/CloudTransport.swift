import LingxiAIShared
import AIHostBridge
import Foundation

/// 极简云端 L2 传输 - 直接发送 HTTPS 请求。
///
/// **唯一出网收口**：所有云端请求都经过这里，因此退避/冷却只需在此一处生效。
///
/// 网络策略（安全前提）：
/// - **保留** URLSession 默认的系统代理 / PAC / TUN 行为：既不读也不写
///   `connectionProxyDictionary`，不探测 CFNetwork 系统代理，不强制直连，
///   不做「检测到代理就绕过」的自作聪明。用户在 OpenClash / Tailscale / NordVPN
///   等环境下的代理语义完全由系统决定。
/// - 传入的 `URLSessionConfiguration` 会被 **copy** 后再改超时，绝不修改调用方对象
///   （原实现直接改传入对象，会污染调用方的配置）。
/// - 显式 `waitsForConnectivity = false`：避免在网络不可用时长时间挂起等待
///   连接，把预算耗尽后表现为 `-1001` 超时（路径故障）而不是无限期挂起。
public final class CloudL2Transport: Sendable {

    private let session: URLSession
    private let health: CloudNetworkHealth

    /// - Parameters:
    ///   - configuration: URLSession 配置（会被 copy，不被修改）。
    ///   - health: 路径健康状态机（默认新建；测试可注入可控时钟）。
    public init(configuration: URLSessionConfiguration = .ephemeral,
                health: CloudNetworkHealth = CloudNetworkHealth(),
                timeoutInterval: TimeInterval = 10) {
        precondition(timeoutInterval.isFinite && timeoutInterval > 0)
        // copy：避免修改调用方传入的配置对象；系统代理/PAC 相关字段原样保留。
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = timeoutInterval
        // 显式关闭「等待连通性」：不可用时尽快失败并进入分类/退避，而不是挂起。
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
        self.health = health
    }

    /// 路径健康状态机（只读引用；供上层观测冷却状态）。
    public var networkHealth: CloudNetworkHealth { health }

    /// 发送请求并返回响应数据。
    ///
    /// 失败时抛出 ``CloudTransportFailure``（集中分类）：
    /// - 本地取消 → `.cancelled`；
    /// - 无本地取消证据的 -999 → `.cancelledUnattributed`（计入路径故障）；
    /// - DNS / 连接 / TLS / 超时 / 重置 → `.pathUnreachable`；
    /// - 429 → `.rateLimited`；5xx/408 → `.serverUnavailable`；其它非 2xx → `.httpStatus`；
    /// - 非 HTTP 响应 → `.invalidResponse`；
    /// - 冷却期内 → `.coolingDown`（**零网络请求**）。
    public func send(url: URL, body: Data, apiKey: String,
                     timeoutInterval: TimeInterval? = nil) async throws -> Data {
        // 取消优先于冷却：被取消的请求必须报「取消」而不是「冷却中」，
        // 否则上层会把本地取消误当成网络故障并触发 L1 回退噪音。
        if Task.isCancelled { throw CloudTransportFailure.cancelled }
        // 冷却期：零网络请求（不发合成探针，只等真实请求到期后半开）。
        if let remaining = await health.cooldownRemaining() {
            throw CloudTransportFailure.coolingDown(retryAfter: remaining)
        }

        guard !Task.isCancelled else { throw CloudTransportFailure.cancelled }
        var request = URLRequest(url: url)
        if let timeoutInterval {
            // 非法 timeout 是**调用方契约错误**，不是「取消」，也不是网络故障：
            // 保持既有语义（`CancellationError`），不得记入路径故障冷却。
            guard timeoutInterval.isFinite, timeoutInterval > 0 else {
                throw CancellationError()
            }
            request.timeoutInterval = min(timeoutInterval, session.configuration.timeoutIntervalForResource)
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body

        do {
            let (data, response) = try await session.data(for: request,
                delegate: NoRedirects())

            guard let httpResponse = response as? HTTPURLResponse else {
                throw CloudTransportFailure.invalidResponse
            }

            let status = httpResponse.statusCode
            guard (200...299).contains(status) else {
                throw CloudFailureClassifier.classify(statusCode: status,
                                                      retryAfter: Self.retryAfterSeconds(httpResponse))
            }

            await health.recordSuccess()
            return data
        } catch let failure as CloudTransportFailure {
            if failure.isPathFault {
                await health.recordPathFailure()
            } else {
                // 非路径失败（429/5xx/4xx/无效响应）不参与路径计数，也不解除冷却。
                await health.recordNonPathFailure()
            }
            throw failure
        } catch {
            let failure = CloudFailureClassifier.classify(error: error, taskCancelled: Task.isCancelled)
            if failure.isPathFault {
                await health.recordPathFailure()
            } else {
                await health.recordNonPathFailure()
            }
            throw failure
        }
    }

    /// 解析 `Retry-After` 响应头（秒数形式；日期形式忽略）。
    private static func retryAfterSeconds(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let seconds = TimeInterval(trimmed), seconds > 0 else { return nil }
        return seconds
    }

    public func check(_ action: CloudServiceCheck, request: URLRequest) async throws -> CloudServiceCheck.Response {
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw CloudServiceCheck.Failure.network }
            guard (200..<300).contains(http.statusCode) else { throw action.failure(status: http.statusCode) }
            guard response.expectedContentLength <= action.maximumBytes else {
                throw CloudServiceCheck.Failure.oversized
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < action.maximumBytes else { throw CloudServiceCheck.Failure.oversized }
                data.append(byte)
            }
            return try action.decode(data, request: request, maximumModelBytes: .max)
        } catch URLError.timedOut { throw CloudServiceCheck.Failure.timeout }
        catch let error as CloudServiceCheck.Failure { throw error }
        catch { throw CloudServiceCheck.Failure.network }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
