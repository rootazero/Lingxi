//! 单个退休版本槽：失效只移动所有权；wake/配置维护才释放大对象。
use super::*;
use crate::{CandidateOrder, ContinuationRecord, FullSnapshot};

#[derive(Debug, Default)]
pub(super) struct RetiredVersion {
    cohort: Option<super::super::Cohort>,
    prepared: Option<(TrackBCIdentity, RankPreparedV2)>,
    ready: Option<(TrackBCIdentity, ContinuationRecord)>,
    witness: Option<KeyboardWitness>,
    corrections: Vec<KeyboardCorrectionProposal>,
    effects: Vec<(TrackBCIdentity, TrackBEffectV2)>,
}
impl RetiredVersion {
    fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.cohort.as_ref().map_or(0, |c| {
                c.snapshot.as_ref().map_or(0, FullSnapshot::owned_bytes)
                    + c.anchor.as_ref().map_or(0, FullSpanAnchor::owned_bytes)
            })
            + self.prepared.as_ref().map_or(0, |(_, p)| prepared_bytes(p))
            + self
                .ready
                .as_ref()
                .map_or(0, |(_, r)| r.suffix.capacity() + r.anchor.owned_bytes())
            + witness_bytes(self.witness.as_ref())
            + proposals_bytes(&self.corrections)
            + effects_bytes(&self.effects)
    }
}
fn witness_bytes(witness: Option<&KeyboardWitness>) -> usize {
    witness.map_or(0, |w| {
        w.original_keys.capacity() + w.selected_prefix.capacity()
    })
}
fn proposals_bytes(proposals: &Vec<KeyboardCorrectionProposal>) -> usize {
    proposals.capacity() * size_of::<KeyboardCorrectionProposal>()
        + proposals
            .iter()
            .map(|p| p.owned_bytes().unwrap_or(usize::MAX))
            .sum::<usize>()
}
fn order_bytes(order: &CandidateOrder) -> usize {
    order.ids.capacity() * size_of::<u64>()
        + order.anchor.as_ref().map_or(0, FullSpanAnchor::owned_bytes)
}
fn prepared_bytes(prepared: &RankPreparedV2) -> usize {
    order_bytes(&prepared.order) + proposals_bytes(&prepared.corrections)
}
fn effects_bytes(effects: &Vec<(TrackBCIdentity, TrackBEffectV2)>) -> usize {
    effects.capacity() * size_of::<(TrackBCIdentity, TrackBEffectV2)>()
        + effects
            .iter()
            .map(|(_, e)| match e {
                TrackBEffectV2::RankRequest(r) => {
                    r.request.snapshot.owned_bytes()
                        + witness_bytes(r.witness.as_ref())
                        + crate::constants::MAX_CONTEXT_BYTES
                }
                TrackBEffectV2::RankPrepared(p) => prepared_bytes(p),
                TrackBEffectV2::ContinuationRequest(r) => {
                    r.request.anchor.owned_bytes() + crate::constants::MAX_CONTEXT_BYTES
                }
                TrackBEffectV2::RankInstalled(_) => 0, // 安装 effect 只由 host 构造，不进入 runtime。
                TrackBEffectV2::DisplayPreviewReady(_) => 0, // preview effect 只由 host 构造。
            })
            .sum::<usize>()
}
impl AiRuntime {
    /// V2 自有请求数、版本容器数和保守 owned 字节；host 的 frozen/batch 另有固定预算。
    pub fn track_b_v2_resource_usage(&self) -> (usize, usize, usize) {
        let state = &self.track_bc;
        let active = state.cohort.as_ref().is_some_and(|c| c.snapshot.is_some())
            || state.v2.prepared.is_some()
            || state.ready.is_some();
        let bytes = state.cohort.as_ref().map_or(0, |c| {
            c.snapshot.as_ref().map_or(0, FullSnapshot::owned_bytes)
                + c.anchor.as_ref().map_or(0, FullSpanAnchor::owned_bytes)
        }) + state
            .v2
            .prepared
            .as_ref()
            .map_or(0, |(_, p)| prepared_bytes(p))
            + state.prepared.as_ref().map_or(0, |(_, p)| order_bytes(p))
            + state
                .ready
                .as_ref()
                .map_or(0, |(_, r)| r.suffix.capacity() + r.anchor.owned_bytes())
            + witness_bytes(state.v2.witness.as_ref())
            + proposals_bytes(&state.v2.corrections)
            + effects_bytes(&state.v2.effects)
            + state.v2.retired.as_ref().map_or(0, RetiredVersion::bytes);
        (
            usize::from(state.pending.is_some()),
            usize::from(active) + usize::from(state.v2.retired.is_some()),
            bytes,
        )
    }
}
impl TrackBCState {
    pub(in crate::runtime::track_bc) fn retire_version(&mut self) {
        if self.v2.config.is_none() || self.v2.retired.is_some() {
            return;
        }
        if self.cohort.as_ref().is_none_or(|c| c.snapshot.is_none())
            && self.v2.prepared.is_none()
            && self.ready.is_none()
            && self.v2.effects.is_empty()
            && self.v2.witness.is_none()
        {
            return;
        }
        // 移动而非 clone，不遍历候选、文本或提案；退休版本不再持有任何可投递请求身份。
        self.v2.retired = Some(RetiredVersion {
            cohort: self.cohort.take(),
            prepared: self.v2.prepared.take(),
            ready: self.ready.take(),
            witness: self.v2.witness.take(),
            corrections: std::mem::take(&mut self.v2.corrections),
            effects: std::mem::take(&mut self.v2.effects),
        });
    }
    pub(in crate::runtime::track_bc) fn maintain_version(&mut self) {
        self.v2.retired = None;
    }
}
