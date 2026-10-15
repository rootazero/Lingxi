//! Track B/C 物理结果校验、发布与 nonce 分配；不改变调度状态契约。
use super::track_bc::{Pending, TrackBCState, effect};
use crate::SchedulerEffect;
use crate::track_bc::*;

impl TrackBCState {
    pub(super) fn deliver(
        &mut self,
        result: TrackBCProviderResult,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if result.validate().is_err() || (self.v2_enabled() && now < self.v2_last_now()) {
            return vec![stale(result.identity)];
        }
        let Some(pending) = self.pending.as_ref() else {
            return vec![stale(result.identity)];
        };
        if pending.identity != result.identity
            || pending.kind != result.kind
            || now >= pending.deadline_ms
            || self.cohort_expired(now, result.kind)
        {
            return vec![stale(result.identity)];
        }
        self.record_v2_now(now);
        let Some(pending) = self.pending.take() else {
            return vec![stale(result.identity)];
        };
        match result.kind {
            TrackBCKind::Rank => self.deliver_rank(result, pending, now),
            TrackBCKind::Continuation => self.deliver_continuation(result, pending),
            TrackBCKind::Rewrite => self.deliver_rewrite(result, pending),
        }
    }

    fn cohort_expired(&self, now: u64, kind: TrackBCKind) -> bool {
        kind != TrackBCKind::Rewrite
            && self
                .cohort
                .as_ref()
                .is_none_or(|cohort| now >= cohort.cap_ms)
    }

    fn deliver_rank(
        &mut self,
        result: TrackBCProviderResult,
        pending: Pending,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if result.status != TrackBCPhysicalStatus::Success {
            return self.deliver_rank_failure(result, now);
        }
        let Some(TrackBCProviderOutput::SuccessRank { order: ids }) = result.output else {
            return vec![stale(result.identity)];
        };
        let Some(cohort) = self.cohort.as_ref() else {
            return vec![stale(result.identity)];
        };
        let Some(snapshot) = cohort.snapshot.as_ref() else {
            return self.continue_b(now);
        };
        let anchor = reanchor(snapshot, ids.first());
        let order = CandidateOrder { ids, anchor };
        if order.validate_against(snapshot).is_err() {
            return vec![stale(result.identity)];
        }
        self.prepared = Some((pending.identity, order.clone()));
        vec![effect(
            pending.identity,
            TrackBCEffectPayload::RankPrepared {
                order_count: order.ids.len() as u32,
                publication_revision: pending.identity.publication_revision,
                order,
            },
        )]
    }

    fn deliver_continuation(
        &mut self,
        result: TrackBCProviderResult,
        _pending: Pending,
    ) -> Vec<SchedulerEffect> {
        let Some(TrackBCProviderOutput::SuccessContinuation { suffix }) = result.output else {
            return Vec::new();
        };
        let Some(cohort) = self.cohort.as_ref() else {
            return vec![stale(result.identity)];
        };
        let Some(anchor) = cohort.anchor.clone() else {
            return Vec::new();
        };
        let Some(nonce) = self.token() else {
            return Vec::new();
        };
        let continuation = ContinuationRecord {
            anchor,
            suffix,
            continuation_nonce: nonce,
        };
        let ready_id = TrackBCIdentity {
            apply_nonce: nonce,
            ..result.identity
        };
        self.ready = Some((ready_id, continuation.clone()));
        vec![effect(
            ready_id,
            TrackBCEffectPayload::ContinuationReady {
                text_bytes: continuation.suffix.len() as u32,
                anchor_revision: ready_id.anchor_revision,
                continuation,
            },
        )]
    }

    fn deliver_rewrite(
        &mut self,
        result: TrackBCProviderResult,
        _pending: Pending,
    ) -> Vec<SchedulerEffect> {
        let Some(TrackBCProviderOutput::SuccessRewrite { result: text }) = result.output else {
            return Vec::new();
        };
        let Some(target) = self.rewrite_target.clone() else {
            return vec![stale(result.identity)];
        };
        let Some(apply_nonce) = self.token() else {
            return Vec::new();
        };
        let mode = if target.proof.is_some() {
            RewriteApplyMode::OwnedApply
        } else {
            RewriteApplyMode::CopyOnly
        };
        let preview = RewritePreviewResult {
            result: text,
            result_revision: self.config_revision,
            apply_nonce,
            apply_mode: mode,
        };
        let identity = TrackBCIdentity {
            apply_nonce,
            ..result.identity
        };
        self.rewrite = Some((identity, preview.clone()));
        vec![effect(
            identity,
            TrackBCEffectPayload::RewriteResult {
                transaction_id: identity.transaction_id,
                preview,
            },
        )]
    }

    fn deliver_rank_failure(
        &mut self,
        result: TrackBCProviderResult,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if result.error_code == 2 {
            return vec![effect(
                result.identity,
                TrackBCEffectPayload::LocalBusy {
                    slot: 1,
                    request_id: result.identity.request_id,
                    busy: BusyRecord {
                        reason: Reason::Busy,
                    },
                },
            )];
        }
        if result.error_code == 3 {
            return vec![effect(
                result.identity,
                TrackBCEffectPayload::LocalUnavailable {
                    provider: 1,
                    capability_revision: self.capability_revision,
                    unavailable: UnavailableRecord {
                        reason: Reason::Unavailable,
                    },
                },
            )];
        }
        if let Some(cohort) = self.cohort.as_mut() {
            cohort.continued = false;
        }
        self.continue_b(now)
    }
}

/// 重排后首选的 full-span anchor：沿用 wake 时 L1 anchor 的 Committed 前缀、marked range、
/// expected_preedit 与 phonetic_len，只换成新首选；新首选不覆盖全部按键或 wake 时没有
/// anchor 则为 None（rank 仍可安装，只是不续写）。
fn reanchor(snapshot: &FullSnapshot, first: Option<&u64>) -> Option<FullSpanAnchor> {
    let base = snapshot.anchor.as_ref()?;
    let top = snapshot
        .candidates
        .iter()
        .find(|candidate| Some(&candidate.stable_id) == first)?;
    if top.stable_id == base.candidate.stable_id {
        return Some(base.clone());
    }
    let prefix = base
        .expected_commit
        .strip_suffix(base.candidate.text.as_str())?;
    FullSpanAnchor::from_committed_prefix(
        top.clone(),
        base.phonetic_len,
        base.marked_range,
        base.expected_preedit.clone(),
        prefix,
    )
    .ok()
}

fn stale(id: TrackBCIdentity) -> SchedulerEffect {
    effect(
        id,
        TrackBCEffectPayload::StaleDropped {
            drop_reason: DropReason::Stale,
            request_id: id.request_id,
            stale: StaleRecord {
                reason: Reason::Stale,
            },
        },
    )
}
