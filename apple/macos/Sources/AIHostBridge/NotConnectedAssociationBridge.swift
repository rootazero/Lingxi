import Foundation
import HostSupport

// Task 4 切片（2026-10-19）：联想 host bridge 的未连线默认实现。
//
// 真 FFI 桥接尚未落地（Rust contract 在 core/crates/ai/src/l2_contract.rs 已冻结，
// Swift mirror 已在 AssociationContract.swift 提供，但 host 调用面仍缺）。本类型保证：
//   1. 编译期所有 `AssociationHostBridge` 调用点都有可注入实现；
//   2. 运行期未连线状态下，`previewAssociationCommit` 返回 `.notConnected`，
//      `atomicCommitCompositionAndAssociation` 返回 `nil`——UI 拿到结果就
//      **不消费 Tab**、**不写入任何文本**（spec §10.0 + plan Task 4 第 4 条）。
// 任何生产代码必须把 NotConnected 视作不可用；UI 不应自行重试或伪造 receipt。

/// 联想 host bridge 协议。
///
/// Swift 协议而非结构体类型，避免 InputController 直接持有 Rust FFI；测试可注入 fake。
/// `client: Any` 而非 `IMKTextInput`：避免本协议被 InputMethodKit 污染（FFI / CloudAI
/// 等上层均不应反向依赖 IMK）。生产实现需在主线程/宿主队列上把 client 强转为
/// `any IMKTextInput` 并完成 `insertText` / 回读 / receipt 构造。
public protocol AssociationHostBridge: AnyObject, Sendable {
    /// 联想接受前只读预演：返回「已核对 prepared + proof」。
    ///
    /// 返回 `.failure` 时 host **不消费** Tab 键，不写任何文本；UI 状态保持。
    /// 返回 `.success` 时 host 必须立即调用 `atomicCommitCompositionAndAssociation`，
    /// 在写入成功前同样**不消费** Tab。
    func previewAssociationCommit(
        l1: PreparedCommit,
        association: AssociationIdentity
    ) -> Result<(PreparedCommit, AssociationAcceptProof), CommitPreviewError>

    /// 原子写入拼接文本：composition + association 一次 `insertText`。
    ///
    /// 失败（返回 `nil`）时**整次**不写、不消费 Tab，UI 可保留 association 等用户重试。
    /// 成功时返回完整 receipt（含 utf16 range / frame generation / 两段 range）。
    /// client 是 `any IMKTextInput` 的弱类型入口；生产实现需在主线程上完成强转。
    func atomicCommitCompositionAndAssociation(
        composition: String,
        association: String,
        proof: AssociationAcceptProof,
        client: Any
    ) -> AtomicCommitReceipt?
}

/// 默认未连线 host bridge：所有预览/原子提交调用都失败闭。
///
/// `Sendable` 限定符：协议要求 `Sendable`，但 `AnyObject` 默认非 `Sendable`；本类型
/// 不持有可变状态，`@unchecked Sendable` 是安全的——所有方法都是只读常量返回。
public final class NotConnectedAssociationBridge: AssociationHostBridge, @unchecked Sendable {
    public init() {}

    public func previewAssociationCommit(
        l1: PreparedCommit,
        association: AssociationIdentity
    ) -> Result<(PreparedCommit, AssociationAcceptProof), CommitPreviewError> {
        _ = l1
        _ = association
        return .failure(.notConnected)
    }

    public func atomicCommitCompositionAndAssociation(
        composition: String,
        association: String,
        proof: AssociationAcceptProof,
        client: Any
    ) -> AtomicCommitReceipt? {
        _ = composition
        _ = association
        _ = proof
        _ = client
        return nil
    }
}
