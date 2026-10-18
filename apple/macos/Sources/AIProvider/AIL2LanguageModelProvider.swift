import Foundation
import AIHostBridge
import HostSupport

// Task 5 L2 切片：L2 envelope 的 language model provider 协议 + raw result DTO。
//
// 切分依据：L2 envelope（schema=3, kind=27）自带的 `AIL2Request` / `AIL2RequestStamp`
// 与 V1/V2 路径（`AIProviderResult` + `L2RequestConfigV2`）是两条独立 seam：
//   - V1/V2 provider 在 `L2ProviderRouter` 之后用 `rank` / `continueText` 形状回投
//     `AIProviderResult`，Engine 自行消化 stamp 中的 L2 字段子集。
//   - L2 envelope 是 raw 物理 provider → host 之间的最小契约：provider 不应
//     也不允许构造 Engine-valid `ValidatedL2Candidate`（proof_digest 是 FNV-1a
//     4-lane fingerprint，但 reading proof 只能由本地 Engine 产生）。
//
// 因此 L2 provider 返回的是**raw bounded provider output**（texts + syllables
// + associations），没有 proof_digest、没有 selectable token、没有 target。
// `AIL2ProviderDispatcher` 在拿到 raw output 后做以下工作：
//   1. 写入 wire 端 `proof_digest`（FNV-1a 4-lane，确定性纯函数）。
//   2. 检查 `key_span` 与 `stamp.remaining_key_span` 一致（按 Rust
//      `L2Result::validate_against` 的硬约束）。
//   3. 编码为 L2 wire result（schema=3, kind=5），经 `AIHostBridgeProtocol.deliverL2`
//      回投 Engine。
//
// 任何不满足以上约束的 raw output 都被丢弃（fail-closed），**绝不**回填
// Engine-valid identity。

// MARK: - Raw result DTO

/// L2 provider 的 raw bounded 输出（不含 proof_digest、不含 target）。
///
/// 与 Rust `L2ProviderResponse`（`core/crates/ai/src/l2_contract.rs`）的 Swift
/// 镜像对齐。`words` 是一组 raw（text + syllables）候选，**不是** `ValidatedL2Candidate`；
/// `associations` 是 `text + kind` 的纯文字组合，不含 anchor（anchor 由 dispatcher
/// 从 stamp 派生）。
///
/// 字段上限：每段 text ≤ 64B；每 syllables 元素 ≤ 16B；syllables 元素数 ≤ 16；
/// 候选数 ≤ 2；关联数 ≤ 3。所有约束由 `AIL2LanguageModelProvider` 实现
/// 在写回前自检，越界即 `.invalidResponse`。
public struct AIL2ProviderRawWord: Equatable, Sendable {
    public let text: String
    public let normalized_syllables: [String]

    public init(text: String, normalized_syllables: [String]) {
        self.text = text
        self.normalized_syllables = normalized_syllables
    }
}

public struct AIL2ProviderRawAssociation: Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case association
    }
    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

public struct AIL2ProviderRawResult: Equatable, Sendable {
    /// 触发本次响应的 L2 envelope 的 stamp。Dispatcher 用来：
    /// 1. 校验 `request_id` 与 in-flight 记录匹配（cancel race）；
    /// 2. 派生 candidate `key_span` 与 association anchor。
    /// 不允许 provider 改写 stamp 字段。
    public let stamp: AIL2RequestStamp
    public let words: [AIL2ProviderRawWord]
    public let associations: [AIL2ProviderRawAssociation]

    public init(stamp: AIL2RequestStamp, words: [AIL2ProviderRawWord],
                associations: [AIL2ProviderRawAssociation]) {
        self.stamp = stamp
        self.words = words
        self.associations = associations
    }
}

// MARK: - Provider 协议

/// L2 envelope 的 language model provider 协议。
///
/// `run` 必须 fail-closed：抛错、provider 未注册、wire 校验失败、privacy 不支持、
/// consent 缺失、network 失败等任何异常路径返回 `AIL2ProviderError`，**不**返回
/// fake candidate。`cancel` 按 stamp.request_id 取消特定 in-flight 请求；
/// `cancelAll` 取消所有 in-flight 请求（config rotation 时调用）。
///
/// 实现责任：
/// 1. 根据 `AIL2Request.privacy` 选择 backend（local=0 / cloud=1）；
/// 2. 序列化 `AIL2ProviderRequest` 为 backend 接受的 body（Cloud 走现有
///    `CloudL2Transport` / `CloudL2BoundaryCodec` / `CloudL2ResponseDecoder`）；
/// 3. 解析响应为 `AIL2ProviderRawResult`（raw bounded candidates + associations）；
/// 4. 写回的 raw result 中 `stamp` 字段必须**完全等于**入参 stamp（一字节都不变）。
public protocol AIL2LanguageModelProvider: Sendable {
    func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult
    func cancel(request_id: UInt64) async
    func cancelAll() async
}

/// Provider 调用错误。区分隐私/许可/网络/响应错误，所有路径都是 fail-closed：
/// dispatcher 捕获后丢弃 raw output（即使部分已就绪），不构造 Engine-valid 候选。
public enum AIL2ProviderError: Error, Equatable, Sendable {
    /// L2 envelope 的 privacy 不是当前 backend 支持的（如 local 没有 backend 时
    /// 调用 L2 envelope 走 local；cloud 未授权时调用 L2 envelope 走 cloud）。
    case privacyUnsupported(privacy: AIL2Privacy)
    /// 用户未授予相应 scope 的云端许可，或 consent 已被撤销。
    case consentDenied
    /// Cloud 设置缺失/已轮换但未持久化、API key 为空、endpoint 非法。
    case settingsMissing
    /// Network 错误（DNS / TLS / HTTP 5xx / 408 / 429 / cancellation）。
    case networkFailed(reason: String)
    /// 响应越界、UTF-8 损坏、字段缺失/未知。绝不允许部分解码。
    case invalidResponse(reason: String)
    /// Stamp 不一致（provider 修改了入参 stamp）。绝不允许。
    case stampMutated
    /// 本次提交已被 cancel 抢占，结果丢弃。
    case cancelled
}
