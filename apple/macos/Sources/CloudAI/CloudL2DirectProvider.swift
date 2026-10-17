import AIHostBridge
import Foundation
import os

/// 云端 L2 直接接入 L2 Provider（Task 2 / plan 2026-10-17-cloud-l2-direct Task 2）。
/// 只消费已通过 `CloudL2DirectGatekeeper.register` 的登记：无登记直接 `gateRejected`，
/// 不补注册、不发请求。Keychain / JSON / 脱敏在 actor 异步准备段完成，最终放行
/// 仍由 Gatekeeper 同步裁决。stamp 原样回显；失败输出为固定 AIErrorCode，
/// 不携带原始错误文本、响应正文或密钥。
///
/// 2026-10-17 修订（review Needs fixes）：
/// - init 与 plan §2 对齐：`(keyProvider:, gatekeeper:, transport:)`。
/// - 编码前先做配置快照精确匹配：`gate.configuration(for: stamp, matching:
///   request.requestConfig)`；任一字段（mode / configRevision / capabilityRevision /
///   localModelIdentity）与登记时 Entry.config 不等即视为证据不一致、拒为
///   `gateRejected`，不进入 transport。
/// - 入口与 Keychain 读取后各查一次 `Task.isCancelled`；pre-cancelled 任务
///   不读取密钥、不编码。
/// - 编码器 / 解码器使用 Gatekeeper 返回的 Direct 配置（即登记时 Entry 冻结的
///   `CloudL2DirectConfiguration`）；外部 `request.requestConfig` 仅用于精确匹配，
///   不直接用于构造请求。
///
/// 2026-10-17 修订（复审问题修复）：
/// - 所有权：`inFlight` 集合（rank 与 continueText 共享）保证同一 stamp 同时只有一个
///   调用在途。重复调用在任何 await 之前直接返回 `.cancelled`（与 Transport 重复
///   send 的 `.requestRevoked` 映射一致：status `.cancelled` + `AIErrorCode.cancelled`），
///   不调用 settle，因此永远不会移除首个调用的 gate 登记。只有所有者在早退时结算。
/// - rank / continueText 收敛到同一私有流水线 `perform`，函数均 ≤ 50 行。
public actor CloudL2DirectProvider: L2LanguageModelProvider {

    private let settingsStore: CloudAISettingsStore
    private let gatekeeper: CloudL2DirectGatekeeper
    private let transport: CloudL2DirectTransport
    /// 当前在途调用拥有的 stamp；只在 actor 隔离内读写。
    private var inFlight: Set<AIRequestStamp> = []
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2DirectProvider")

    public init(settingsStore: CloudAISettingsStore,
                gatekeeper: CloudL2DirectGatekeeper,
                transport: CloudL2DirectTransport) {
        self.settingsStore = settingsStore
        self.gatekeeper = gatekeeper
        self.transport = transport
    }

    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        await perform(stamp: request.stamp, kind: .rank, requestConfig: request.requestConfig,
                      encode: { try CloudL2DirectCodec.encodeRank(request, configuration: $0) },
                      decode: { .rankWithCorrections(try CloudL2DirectCodec.decodeRank($0, request: request)) })
    }

    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        await perform(stamp: request.stamp, kind: .continuation, requestConfig: request.requestConfig,
                      encode: { try CloudL2DirectCodec.encodeContinuation(request, configuration: $0) },
                      decode: { .continuation(try CloudL2DirectCodec.decodeContinuation($0)) })
    }

    /// 共享流水线。所有权检查必须在任何 await 之前；之后的每个早退都由所有者
    /// 结算 gate 登记（未进入 transport 时由 provider 清账）。
    private func perform(stamp: AIRequestStamp, kind: AIRequestKind,
                         requestConfig: L2RequestConfigV2,
                         encode: (CloudL2DirectConfiguration) throws -> Data,
                         decode: (Data) throws -> AIProviderOutput) async -> AIProviderResult {
        os_log(.info, log: logger, "[Provider] >>> perform entered, stamp.handle_epoch=%llu", stamp.handle_epoch)
        guard inFlight.insert(stamp).inserted else {
            // 重复调用：不结算、不触碰 transport。
            os_log(.info, log: logger, "[Provider] >>> duplicate stamp, returning requestRevoked")
            return map(.requestRevoked, stamp: stamp, kind: kind)
        }
        defer { inFlight.remove(stamp) }
        if Task.isCancelled {
            os_log(.info, log: logger, "[Provider] >>> task cancelled before config check")
            return await settled(stamp, map(.cancelled, stamp: stamp, kind: kind))
        }
        // 配置快照精确匹配：requestConfig 必须与登记时 Entry.config 逐字段相等。
        os_log(.info, log: logger, "[Provider] >>> checking gatekeeper configuration")
        guard let configuration = await gatekeeper.configuration(for: stamp, matching: requestConfig) else {
            os_log(.info, log: logger, "[Provider] >>> gatekeeper.configuration returned nil, gateRejected")
            return await settled(stamp, failure(stamp: stamp, kind: kind, code: .gateRejected))
        }
        os_log(.info, log: logger, "[Provider] >>> configuration OK, endpoint=%{public}@", configuration.endpoint as CVarArg)
        if Task.isCancelled {
            os_log(.info, log: logger, "[Provider] >>> task cancelled after config check")
            return await settled(stamp, map(.cancelled, stamp: stamp, kind: kind))
        }
        os_log(.info, log: logger, "[Provider] >>> reading API key")
        let (apiKey, keyCode) = await readAPIKey()
        guard let apiKey else {
            os_log(.info, log: logger, "[Provider] >>> no API key, code=%d", keyCode.rawValue)
            return await settled(stamp, failure(stamp: stamp, kind: kind, code: keyCode))
        }
        os_log(.info, log: logger, "[Provider] >>> API key OK, encoding request")
        guard let body = try? encode(configuration) else {
            os_log(.info, log: logger, "[Provider] >>> encoding failed")
            return await settled(stamp, failure(stamp: stamp, kind: kind, code: .providerFailure))
        }
        os_log(.info, log: logger, "[Provider] >>> body encoded, calling transport.send")
        do {
            let data = try await transport.send(stamp: stamp, body: body, apiKey: apiKey)
            os_log(.info, log: logger, "[Provider] >>> transport.send succeeded, decoding response")
            return AIProviderResult(stamp: stamp, status: .success, kind: kind,
                                    error_code: AIErrorCode.none.rawValue, output: try decode(data))
        } catch let error as CloudL2DirectTransportError {
            os_log(.info, log: logger, "[Provider] >>> transport error: %{public}@", String(describing: error))
            return map(error, stamp: stamp, kind: kind)
        } catch {
            // 解码失败：登记已由 transport.send 成功路径结算（gate.complete 为 true）。
            os_log(.info, log: logger, "[Provider] >>> decode failed")
            return failure(stamp: stamp, kind: kind, code: .providerFailure)
        }
    }

    public func cancel(_ stamp: AIRequestStamp) async {
        await transport.cancel(stamp: stamp)
    }

    // MARK: 私有

    /// 从配置读取 API key：缺 key / 空 key → gateRejected。
    private func readAPIKey() async -> (key: String?, code: AIErrorCode) {
        let key = settingsStore.load().apiKey
        guard !key.isEmpty else {
            return (nil, .gateRejected)
        }
        return (key, .none)
    }

    /// 编码前失败的登记结算（transport 未消费登记时由 provider 清账），返回给定结果。
    private func settled(_ stamp: AIRequestStamp, _ result: AIProviderResult) async -> AIProviderResult {
        _ = await gatekeeper.complete(stamp)
        return result
    }

    private func failure(stamp: AIRequestStamp, kind: AIRequestKind,
                         code: AIErrorCode) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: .failure, kind: kind,
                         error_code: code.rawValue, output: .none)
    }

    private func map(_ error: CloudL2DirectTransportError, stamp: AIRequestStamp,
                     kind: AIRequestKind) -> AIProviderResult {
        switch error {
        case .gateClosed, .emptyBody, .bodyTooLarge, .emptyAPIKey:
            return failure(stamp: stamp, kind: kind, code: .gateRejected)
        case .requestRevoked, .cancelled:
            return AIProviderResult(stamp: stamp, status: .cancelled, kind: kind,
                                    error_code: AIErrorCode.cancelled.rawValue, output: .none)
        case .timeout:
            return failure(stamp: stamp, kind: kind, code: .timeout)
        case .invalidResponse, .redirectRejected, .authenticationRejected,
             .responseOversized, .httpStatus, .transport:
            return failure(stamp: stamp, kind: kind, code: .transport)
        }
    }
}
