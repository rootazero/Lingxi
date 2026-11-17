//! Task 4 切片 4a：AI host 状态与 batch store 拥有型封装。
//!
//! `AiHostState` 持有 [`AiRuntime`] 与 [`AiBatchStore`]；`AiBatchStore` 拥有 effect
//! 数组与每个 effect 的 payload 缓冲，`LxAiBatch` 头指针指向 store 内部内存。同 handle
//! 任何调用开始时（含旧 API、失败调用、destroy）调用 [`AiHostState::invalidate`] 使
//! 上次 AI borrowed batch 终止。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod accept;
mod batch;
pub mod contracts;
pub(crate) mod exports;
mod install;
mod l3_observation;
pub(crate) mod versioned;
pub(crate) mod wake;

pub(crate) use batch::{AiBatchStore, L2ResultBatchEffect};

use crate::LxStatus;
use crate::ai_abi::LxAiIdentity;
use ai::track_bc::TrackBCIdentity;
use ai::{AiRuntime, SchedulerConfig, TrackBCEvent, TrackBCEventPayload};

/// FFI 层 AI host 状态。
pub(crate) struct AiHostState {
    pub(crate) translation: crate::translation_utilities::State,
    /// AI 编排运行时；同 host 串行调用，单线程。
    pub(crate) runtime: AiRuntime,
    /// owned batch store；`LxAiBatch` 头指针指向 store 内部。
    pub(crate) batch: AiBatchStore,
    /// 最近一次 process/deliver 的 event/result identity；空 batch header 也沿用。
    /// 初始化为 `default_identity()` 以满足 4a 段 fresh-host snapshot 契约。
    last_identity: LxAiIdentity,
    /// host 所有的完整候选集身份（4b 裁决 A）：初值 1，每次候选表失效 checked 加一；
    /// `None` 表示 checked 耗尽，此后只禁 AI、不影响 L1。
    candidate_revision: Option<u64>,
    /// wake 的 stable ID 分配器；跨 wake 单调不复用。
    stable_ids: wake::StableIds,
    /// 最近一次 `snapshot=Some` 的 wake 为全表分配的连续 stable ID（4c 安装映射用）。
    ranked: Option<RankedIds>,
    /// Last copied L1 frame admitted through the versioned input boundary.
    last_input_frame_generation: Option<u64>,
    /// V2 原子安装已准备的 batch；exports 不得重复编码后失败。
    prebuilt_v2: bool,
    published_v2: Option<TrackBCIdentity>,
    frozen_v2: Option<ai::FullSnapshot>,
    next_preview_revision: Option<u64>,
    /// 每个 handle 唯一 Arc；staging 不可跨 host 复用，也不依赖裸地址复用。
    preview_owner: std::sync::Arc<()>,
    staged_v2: Option<versioned::DisplayPreviewV2>,
}

/// wake 为完整候选表分配的连续 stable ID：`first + base_index`。
#[derive(Debug, Clone, Copy)]
struct RankedIds {
    candidate_revision: u64,
    first: u64,
    count: usize,
}

impl AiHostState {
    /// 新建 host AI 状态。
    pub(crate) fn new() -> Self {
        Self {
            translation: Default::default(),
            runtime: AiRuntime::new(SchedulerConfig::default()),
            batch: AiBatchStore::new(),
            last_identity: default_identity(),
            candidate_revision: Some(1),
            stable_ids: wake::StableIds::default(),
            last_input_frame_generation: None,
            ranked: None,
            prebuilt_v2: false,
            published_v2: None,
            frozen_v2: None,
            next_preview_revision: Some(1),
            preview_owner: std::sync::Arc::new(()),
            staged_v2: None,
        }
    }

    /// 使当前 batch 借用终止；下次 publish 覆盖。
    pub(crate) fn invalidate(&mut self) {
        self.batch.invalidate();
        self.prebuilt_v2 = false;
    }

    /// 候选表失效时推进完整候选集身份；溢出后保持耗尽。
    pub(crate) fn bump_candidate_revision(&mut self) {
        self.invalidate_v2_preview();
        self.candidate_revision = self
            .candidate_revision
            .and_then(|value| value.checked_add(1));
    }

    pub(crate) fn allocate_preview_revision(&mut self) -> Option<u64> {
        let revision = self.next_preview_revision?;
        self.next_preview_revision = revision.checked_add(1);
        Some(revision)
    }

    pub(crate) fn invalidate_v2_preview(&mut self) {
        if let Some(stage) = self.staged_v2.as_mut() {
            stage.invalidate();
        }
    }

    /// 当前完整候选集身份；耗尽为 `None`。
    pub(crate) fn candidate_revision(&self) -> Option<u64> {
        self.candidate_revision
    }

    pub(crate) fn published_v2(&self) -> Option<TrackBCIdentity> {
        self.published_v2
    }

    /// wake 构造快照用的 stable ID 分配器。
    pub(crate) fn stable_ids_mut(&mut self) -> &mut wake::StableIds {
        &mut self.stable_ids
    }

    #[cfg(test)]
    pub(crate) fn frozen_v2_bytes(&self) -> usize {
        self.frozen_v2
            .as_ref()
            .map_or(0, ai::FullSnapshot::owned_bytes)
    }

    /// 记录 wake 结果：snapshot=Some 时保存全表连续 ID 与其候选集身份，否则清空。
    pub(crate) fn record_wake(&mut self, change: &ai::CandidateChanged) {
        // wake 是非按键维护入口；先释放上一版本的 staging，再接新 frozen。
        self.staged_v2 = None;
        self.frozen_v2 = self
            .runtime
            .track_b_v2_config()
            .and_then(|_| change.snapshot.clone());
        self.ranked = change.snapshot.as_ref().and_then(|snapshot| {
            Some(RankedIds {
                candidate_revision: change.candidate_revision,
                first: snapshot.candidates.first()?.stable_id,
                count: snapshot.candidates.len(),
            })
        });
    }

    /// 把完整 order 的 stable ID 换算为 display→base 映射；必须属于同一候选集身份、
    /// 恰好覆盖 wake 全表且无重复，否则 None（不安装）。
    pub(crate) fn display_bases(&self, candidate_revision: u64, ids: &[u64]) -> Option<Vec<u32>> {
        let ranked = self
            .ranked
            .filter(|ranked| ranked.candidate_revision == candidate_revision)?;
        if ids.len() != ranked.count {
            return None;
        }
        let mut seen = vec![false; ranked.count];
        let mut bases = Vec::with_capacity(ids.len());
        for id in ids {
            let base = usize::try_from(id.checked_sub(ranked.first)?).ok()?;
            let slot = seen.get_mut(base)?;
            if std::mem::replace(slot, true) {
                return None;
            }
            bases.push(u32::try_from(base).ok()?);
        }
        Some(bases)
    }

    /// 输入摄取事件（KeyInput/Delete）的 candidate_revision 归 host：Swift 必须送 0，
    /// 由此注入当前值（耗尽注入 0，使后续 Rank 校验拒绝）。`CandidateChanged` 只由
    /// host 在 Debounce wake 后构造，外部送入一律拒绝。其余事件回显 retained
    /// identity，原样通过。
    pub(crate) fn stamp_ingest(&self, mut event: TrackBCEvent) -> Result<TrackBCEvent, LxStatus> {
        if matches!(event.payload, TrackBCEventPayload::CandidateChanged(_)) {
            return Err(LxStatus::InvalidArgument);
        }
        if matches!(
            event.payload,
            TrackBCEventPayload::KeyInput { .. } | TrackBCEventPayload::Delete { .. }
        ) {
            if event.identity.candidate_revision != 0 {
                return Err(LxStatus::InvalidArgument);
            }
            event.identity.candidate_revision = self.candidate_revision.unwrap_or(0);
        }
        Ok(event)
    }

    pub(crate) fn last_input_frame_generation(&self) -> Option<u64> {
        self.last_input_frame_generation
    }

    pub(crate) fn record_input_frame_generation(&mut self, generation: u64) {
        self.last_input_frame_generation = Some(generation);
    }

    /// 记录最近一次调用的 identity。
    pub(crate) fn set_last_identity(&mut self, identity: LxAiIdentity) {
        self.last_identity = identity;
    }

    /// 取最近一次 identity（用于空 batch header）。
    pub(crate) fn last_identity(&self) -> LxAiIdentity {
        self.last_identity
    }
}

/// 默认 identity：fresh host 即可提供（session_id=1, activation_token=4, client_token=3）。
const fn default_identity() -> LxAiIdentity {
    LxAiIdentity {
        session_id: 1,
        generation: 0,
        request_id: 0,
        cohort_id: 0,
        client_token: 3,
        activation_token: 4,
        input_epoch: 0,
        composition_revision: 0,
        context_revision: 0,
        candidate_revision: 0,
        publication_revision: 0,
        anchor_revision: 0,
        frame_generation: 0,
        transaction_id: 0,
        apply_nonce: 0,
    }
}

/// `TrackBCIdentity` → `LxAiIdentity` 字段一一对应；与 `ai_wire::identity` 反向。
pub(crate) fn to_lx_identity(id: TrackBCIdentity) -> LxAiIdentity {
    LxAiIdentity {
        session_id: id.session_id,
        generation: id.generation,
        request_id: id.request_id,
        cohort_id: id.cohort_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch,
        composition_revision: id.composition_revision,
        context_revision: id.context_revision,
        candidate_revision: id.candidate_revision,
        publication_revision: id.publication_revision,
        anchor_revision: id.anchor_revision,
        frame_generation: id.frame_generation,
        transaction_id: id.transaction_id,
        apply_nonce: id.apply_nonce,
    }
}

/// native ABI 旧 identity 固定布局的逆转换；不改变任何字段宽度。
pub(crate) fn from_lx_identity(id: LxAiIdentity) -> TrackBCIdentity {
    TrackBCIdentity {
        session_id: id.session_id,
        generation: id.generation,
        request_id: id.request_id,
        cohort_id: id.cohort_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch,
        composition_revision: id.composition_revision,
        context_revision: id.context_revision,
        candidate_revision: id.candidate_revision,
        publication_revision: id.publication_revision,
        anchor_revision: id.anchor_revision,
        frame_generation: id.frame_generation,
        transaction_id: id.transaction_id,
        apply_nonce: id.apply_nonce,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ai::CandidateChangedRecord;

    fn identity() -> TrackBCIdentity {
        TrackBCIdentity {
            session_id: 1,
            generation: 1,
            request_id: 0,
            cohort_id: 1,
            client_token: 3,
            activation_token: 4,
            input_epoch: 1,
            composition_revision: 1,
            context_revision: 0,
            candidate_revision: 1,
            publication_revision: 1,
            anchor_revision: 1,
            frame_generation: 1,
            transaction_id: 0,
            apply_nonce: 0,
        }
    }

    /// 4b 裁决 A：完整候选快照只由 host 在 Debounce wake 后构造；Swift 直接送来的
    /// `CandidateChanged` 绕过 host 的 revision/stable ID 权威，必须拒绝。
    #[test]
    fn externally_sent_candidate_changed_is_rejected() {
        let state = AiHostState::new();
        let event = TrackBCEvent {
            identity: identity(),
            now_ms: 0,
            flags: 0,
            payload: TrackBCEventPayload::CandidateChanged(CandidateChangedRecord::capacity_skip(
                3, None,
            )),
        };
        assert_eq!(
            state.stamp_ingest(event).err(),
            Some(LxStatus::InvalidArgument)
        );
    }
}
