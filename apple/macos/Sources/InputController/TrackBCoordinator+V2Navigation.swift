import AIHostBridge
import HostSupport

extension TrackBCoordinator {
    /// typed 单事务导航：保留 mixed order，只替换真实返回的完整身份与帧回执。
    /// publisher 负责接受帧建 viewport；此处不调用旧 navigated/notifyTrackB。
    @discardableResult
    func navigateV2(start: UInt32, highlight: UInt32, stableID: UInt64, kind: AINavKind) -> Bool {
        guard let host, let publication = publisher?.currentV2Publication(),
              publication.stamp.activationToken == host.activation,
              publication.stamp.sessionID == host.session,
              publication.stamp.clientToken == host.client,
              publication.stamp.handleEpoch == handleEpoch,
              publication.stableID(forAbsolute: highlight) == stableID,
              start <= highlight, highlight < publication.totalCount else { return false }
        // 导航是生命周期入口：先同步失效 Direct 登记。navigateDisplay 用桥接内部时钟，
        // 这里在调用前一刻采样同源 clock 作为 batch 内请求的 deadline 起算点。
        provider.invalidate()
        let now = clock()
        do {
            let old = V2PublicationAdapter.requestStamp(from: publication.stamp)
            let result = try bridge.navigateDisplay(stamp: old, start: start, highlight: highlight, stableID: stableID, kind: kind)
            let id = result.stamp.identity
            let base = old.identity
            let retained = AIIdentity(session_id: base.session_id, generation: id.generation,
                request_id: base.request_id, cohort_id: base.cohort_id, client_token: base.client_token,
                activation_token: base.activation_token, input_epoch: id.input_epoch,
                composition_revision: base.composition_revision, context_revision: base.context_revision,
                candidate_revision: base.candidate_revision, publication_revision: base.publication_revision,
                anchor_revision: base.anchor_revision, frame_generation: result.frame.generation,
                transaction_id: base.transaction_id, apply_nonce: base.apply_nonce)
            guard result.stamp.handle_epoch == handleEpoch, id == retained,
                  id.generation > base.generation, id.input_epoch > base.input_epoch,
                  result.frame.generation >= publication.receipt.frameGeneration,
                  result.frame.windowStart == start, result.frame.highlight == highlight,
                  result.frame.error == nil, (result.frame.commit ?? "").isEmpty else {
                failV2Publication(); return false
            }
            generation = id.generation
            inputEpoch = id.input_epoch
            directTrustedRevisions = (0, 0)
            refreshDirectFacts()
            clearContinuation()
            handle(result.batch, now: now, trusted: true)
            let rebound = publication.rebinding(stamp: id, frameGeneration: result.frame.generation, highlight: highlight)
            guard publisher?.publishV2Order(rebound, frame: result.frame) == true else {
                failV2Publication(); return false
            }
            return true
        } catch {
            reject(error)
            failV2Publication()
            return false
        }
    }
}

private extension V2Publication {
    func rebinding(stamp id: AIIdentity, frameGeneration: UInt64, highlight: UInt32) -> V2Publication {
        let stamp = V2RequestStamp(handleEpoch: stamp.handleEpoch, sessionID: id.session_id,
            generation: id.generation, requestID: id.request_id, cohortID: id.cohort_id,
            clientToken: id.client_token, activationToken: id.activation_token, inputEpoch: id.input_epoch,
            compositionRevision: id.composition_revision, contextRevision: id.context_revision,
            candidateRevision: id.candidate_revision, publicationRevision: id.publication_revision,
            anchorRevision: id.anchor_revision, frameGeneration: id.frame_generation,
            transactionID: id.transaction_id, applyNonce: id.apply_nonce)
        return V2Publication(receipt: V2PublicationReceipt(preparedRequestID: receipt.preparedRequestID,
            publicationRevision: receipt.publicationRevision, frameGeneration: frameGeneration),
            stamp: stamp, displayRevision: displayRevision, geometryRevision: geometryRevision,
            firstPageCount: firstPageCount, tailSlots: tailSlots, highlight: highlight,
            totalCount: totalCount, visibleEntries: visibleEntries)
    }
}
