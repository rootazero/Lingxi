import Foundation
import HostSupport

// Task 31：V2 owned publication 适配（AIHostBridge → HostSupport）。
// 完整 installed order 是 mixed absoluteIndex 的唯一来源；frame 只提供当前窗口。
// 校验对齐 Rust DisplayCandidate::validate / DisplayOrderV2::validate，失败时原子拒绝。

/// V2 publication 装配结果：成功携带完整纯值，失败携带诊断标签。
public enum V2PublicationAssembly: Equatable, Sendable {
    case success(V2Publication)
    case failure(V2PublicationAssemblyFailure)
}

public enum V2PublicationAssemblyFailure: String, Equatable, Sendable {
    case emptyCandidates
    case duplicateAbsoluteIndex
    case duplicateStableID
    case invalidStableID
    case invalidHighlight
    case inconsistentSourceTarget
    case inconsistentDisplayRevision
    case inconsistentFrameGeneration
    case inconsistentIdentity
    case inconsistentOrder
    case invalidHandleEpoch
    case inconsistentTotalCount
    case duplicateTarget
    case invalidCandidateText
}

/// 由协调器在 finalizeDisplay 成功后装配；失败时不发布任何部分状态。
public enum V2PublicationAdapter {
    /// 从纯值完整还原 retained stamp，不读取当前状态、不补默认身份字段。
    public static func requestStamp(from stamp: V2RequestStamp) -> AIRequestStamp {
        AIRequestStamp(handle_epoch: stamp.handleEpoch, identity: AIIdentity(
            session_id: stamp.sessionID,
            generation: stamp.generation,
            request_id: stamp.requestID,
            cohort_id: stamp.cohortID,
            client_token: stamp.clientToken,
            activation_token: stamp.activationToken,
            input_epoch: stamp.inputEpoch,
            composition_revision: stamp.compositionRevision,
            context_revision: stamp.contextRevision,
            candidate_revision: stamp.candidateRevision,
            publication_revision: stamp.publicationRevision,
            anchor_revision: stamp.anchorRevision,
            frame_generation: stamp.frameGeneration,
            transaction_id: stamp.transactionID,
            apply_nonce: stamp.applyNonce))
    }

    public static func assemble(
        result: DisplayInstallResultV2,
        handleEpoch: UInt64,
        highlight: UInt32,
        totalCount: UInt32
    ) -> V2PublicationAssembly {
        let order = result.order
        let candidates = order.candidates
        let id = result.batch.identity
        guard handleEpoch > 0 else { return .failure(.invalidHandleEpoch) }
        guard !candidates.isEmpty else { return .failure(.emptyCandidates) }
        guard candidates.count <= Int(CloudL2WireLimit.maxDisplayItems) else {
            return .failure(.inconsistentOrder)
        }
        guard totalCount == UInt32(candidates.count) else {
            return .failure(.inconsistentTotalCount)
        }
        guard order.displayRevision > 0,
              result.receipt.publication_revision == order.displayRevision,
              order.displayRevision == id.publication_revision else {
            return .failure(.inconsistentDisplayRevision)
        }
        guard result.frame.generation == result.receipt.frame_generation,
              result.receipt.frame_generation == id.frame_generation else {
            return .failure(.inconsistentFrameGeneration)
        }
        guard result.receipt.prepared_request_id == id.request_id else {
            return .failure(.inconsistentIdentity)
        }
        guard order.geometryRevision > 0,
              order.firstPageCount > 0, order.firstPageCount <= totalCount,
              (1...2).contains(order.tailSlots) else {
            return .failure(.inconsistentOrder)
        }

        var entries: [V2PublicationEntry] = []
        entries.reserveCapacity(candidates.count)
        var seenStable: Set<UInt64> = []
        var seenBase: Set<UInt32> = []
        var seenTokens: Set<UInt64> = []
        for (index, candidate) in candidates.enumerated() {
            guard candidate.stableID > 0 else { return .failure(.invalidStableID) }
            guard seenStable.insert(candidate.stableID).inserted else {
                return .failure(.duplicateStableID)
            }
            guard !candidate.text.isEmpty,
                  candidate.text.utf8.count <= Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes),
                  !candidate.text.utf8.contains(0) else {
                return .failure(.invalidCandidateText)
            }
            let baseIndex: UInt32?
            let correctionToken: UInt64?
            switch candidate.target {
            case .l1(let base):
                // Rust MAX_REORDER_IDS = 512；correction provenance 可复用真实 L1 target。
                guard base < 512 else { return .failure(.inconsistentSourceTarget) }
                guard seenBase.insert(base).inserted else { return .failure(.duplicateTarget) }
                baseIndex = base
                correctionToken = nil
            case .correction(let token):
                guard candidate.source == .correction, token != 0, token != candidate.stableID else {
                    return .failure(.inconsistentSourceTarget)
                }
                guard seenTokens.insert(token).inserted else { return .failure(.duplicateTarget) }
                baseIndex = nil
                correctionToken = token
            }
            // Rust 用 mixed 表位置查 trusted_targets；不压缩 L1 下标，不给纠错编码 high bit。
            entries.append(V2PublicationEntry(
                absoluteIndex: UInt32(index), stableID: candidate.stableID,
                text: candidate.text, sourceRaw: candidate.source.rawValue,
                baseIndex: baseIndex, correctionToken: correctionToken))
        }
        guard seenTokens.count <= Int(order.tailSlots) else { return .failure(.inconsistentOrder) }
        guard result.frame.highlight == highlight, highlight < totalCount else {
            return .failure(.invalidHighlight)
        }
        let stamp = V2RequestStamp(
            handleEpoch: handleEpoch,
            sessionID: id.session_id,
            generation: id.generation,
            requestID: id.request_id,
            cohortID: id.cohort_id,
            clientToken: id.client_token,
            activationToken: id.activation_token,
            inputEpoch: id.input_epoch,
            compositionRevision: id.composition_revision,
            contextRevision: id.context_revision,
            candidateRevision: id.candidate_revision,
            publicationRevision: id.publication_revision,
            anchorRevision: id.anchor_revision,
            frameGeneration: id.frame_generation,
            transactionID: id.transaction_id,
            applyNonce: id.apply_nonce
        )
        return .success(V2Publication(
            receipt: V2PublicationReceipt(
                preparedRequestID: result.receipt.prepared_request_id,
                publicationRevision: result.receipt.publication_revision,
                frameGeneration: result.receipt.frame_generation),
            stamp: stamp,
            displayRevision: order.displayRevision,
            geometryRevision: order.geometryRevision,
            firstPageCount: order.firstPageCount,
            tailSlots: order.tailSlots,
            highlight: highlight,
            totalCount: totalCount,
            visibleEntries: entries))
    }
}
