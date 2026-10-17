import AIHostBridge
import Foundation

/// BYOK 直发 L2 Provider（Task 2 / plan 2026-10-17-cloud-l2-direct-byok Task 2）。
/// 只消费已通过 `CloudL2BYOKGatekeeper.register` 的登记：无登记直接 `gateRejected`，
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
/// - 编码器 / 解码器使用 Gatekeeper 返回的 BYOK 配置（即登记时 Entry 冻结的
///   `CloudL2BYOKConfiguration`）；外部 `request.requestConfig` 仅用于精确匹配，
///   不直接用于构造请求。
public actor CloudL2BYOKProvider: L2LanguageModelProvider {

    private let keyProvider: any CloudAIKeyProviding
    private let gatekeeper: CloudL2BYOKGatekeeper
    private let transport: CloudL2BYOKTransport

    public init(keyProvider: any CloudAIKeyProviding,
                gatekeeper: CloudL2BYOKGatekeeper,
                transport: CloudL2BYOKTransport) {
        self.keyProvider = keyProvider
        self.gatekeeper = gatekeeper
        self.transport = transport
    }

    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        let kind = AIRequestKind.rank
        if Task.isCancelled {
            // 早退结算：stamp 已在 Gatekeeper.register 成功登记，幂等终结一次。
            await settle(stamp: request.stamp)
            return AIProviderResult(stamp: request.stamp, status: .cancelled, kind: kind,
                                    error_code: AIErrorCode.cancelled.rawValue, output: .none)
        }
        // 配置快照精确匹配：request.requestConfig 必须与登记时 Entry.config
        // 逐字段相等，否则视为证据不一致，拒为 gateRejected，不发请求。
        guard let configuration = await gatekeeper.configuration(for: request.stamp,
                                                                 matching: request.requestConfig) else {
            // 早退结算：登记未被消费（未进入 transport），不留下 pending。
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: .gateRejected)
        }
        if Task.isCancelled {
            // hop 后再次取消：与上面同源早退结算。
            await settle(stamp: request.stamp)
            return AIProviderResult(stamp: request.stamp, status: .cancelled, kind: kind,
                                    error_code: AIErrorCode.cancelled.rawValue, output: .none)
        }
        let (apiKey, keyCode) = await readAPIKey()
        guard let apiKey else {
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: keyCode)
        }
        let body: Data
        do {
            body = try CloudL2BYOKCodec.encodeRank(request, configuration: configuration)
        } catch {
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: .providerFailure)
        }
        do {
            let data = try await transport.send(stamp: request.stamp, body: body, apiKey: apiKey)
            let decoded = try CloudL2BYOKCodec.decodeRank(data, request: request)
            return AIProviderResult(stamp: request.stamp, status: .success, kind: kind,
                                    error_code: AIErrorCode.none.rawValue,
                                    output: .rankWithCorrections(decoded))
        } catch let error as CloudL2BYOKTransportError {
            return map(error, stamp: request.stamp, kind: kind)
        } catch {
            // 解码失败：登记已由 transport.send 成功路径结算（gate.complete 为 true）。
            return failure(stamp: request.stamp, kind: kind, code: .providerFailure)
        }
    }

    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        let kind = AIRequestKind.continuation
        if Task.isCancelled {
            // 早退结算：stamp 已在 Gatekeeper.register 成功登记，幂等终结一次。
            await settle(stamp: request.stamp)
            return AIProviderResult(stamp: request.stamp, status: .cancelled, kind: kind,
                                    error_code: AIErrorCode.cancelled.rawValue, output: .none)
        }
        guard let configuration = await gatekeeper.configuration(for: request.stamp,
                                                                 matching: request.requestConfig) else {
            // 早退结算：登记未被消费，不留下 pending。
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: .gateRejected)
        }
        if Task.isCancelled {
            // hop 后再次取消：与上面同源早退结算。
            await settle(stamp: request.stamp)
            return AIProviderResult(stamp: request.stamp, status: .cancelled, kind: kind,
                                    error_code: AIErrorCode.cancelled.rawValue, output: .none)
        }
        let (apiKey, keyCode) = await readAPIKey()
        guard let apiKey else {
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: keyCode)
        }
        let body: Data
        do {
            body = try CloudL2BYOKCodec.encodeContinuation(request, configuration: configuration)
        } catch {
            await settle(stamp: request.stamp)
            return failure(stamp: request.stamp, kind: kind, code: .providerFailure)
        }
        do {
            let data = try await transport.send(stamp: request.stamp, body: body, apiKey: apiKey)
            let suffix = try CloudL2BYOKCodec.decodeContinuation(data)
            return AIProviderResult(stamp: request.stamp, status: .success, kind: kind,
                                    error_code: AIErrorCode.none.rawValue,
                                    output: .continuation(suffix))
        } catch let error as CloudL2BYOKTransportError {
            return map(error, stamp: request.stamp, kind: kind)
        } catch {
            return failure(stamp: request.stamp, kind: kind, code: .providerFailure)
        }
    }

    public func cancel(_ stamp: AIRequestStamp) async {
        await transport.cancel(stamp: stamp)
    }

    // MARK: 私有

    /// Keychain 读取：缺 key / 空 key → gateRejected；读取抛错 → providerFailure。
    private func readAPIKey() async -> (key: String?, code: AIErrorCode) {
        do {
            guard let key = try keyProvider.readAPIKey(), !key.isEmpty else {
                return (nil, .gateRejected)
            }
            return (key, .none)
        } catch {
            return (nil, .providerFailure)
        }
    }

    /// 编码前失败的登记结算（transport 未消费登记时由 provider 清账）。
    private func settle(stamp: AIRequestStamp) async {
        await gatekeeper.complete(stamp)
    }

    private func failure(stamp: AIRequestStamp, kind: AIRequestKind,
                         code: AIErrorCode) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: .failure, kind: kind,
                         error_code: code.rawValue, output: .none)
    }

    private func map(_ error: CloudL2BYOKTransportError, stamp: AIRequestStamp,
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
