//! L2 promotion 的 Rust 独占**执行层**：统一展示投影表。
//!
//! 设计约束（不可放宽）：
//!
//! * 投影表是**唯一**展示顺序权威。frame/count/window/highlight/导航/Space/数字/鼠标
//!   选择全部读它；不允许宿主本地再排一次序。
//! * 投影自带 opaque stable id、槽位目标域（`L1 { base_index }` / `L2Token { token_id }`）、
//!   AI 首槽确认标记、非零单调递增的 `display_revision` 和**完整原始 L2 stamp**。
//! * 它**不**设置 `display_to_base` / `mixed_v2_active`：`l2_snapshot()` 的
//!   `has_installed_order()` 闸门与 `lx_host_select_l2_candidate` 的互斥语义保持不变。
//! * 投影自身不授予执行权：只读 snapshot 只描述现状；真正选择前必须重新校验
//!   risk 已验证、未冻结、未超时、完整 stamp 一致、无 legacy V2 排序冲突。
//! * 每输入最多 apply 一次；apply 不推进 input generation，因此同一 generation 的旧
//!   payload 只能靠 `display_revision` + `stable_id` 拒绝。
use super::LxHostInner;
use crate::{LxFrame, LxStatus};
use ai::l2_contract::L2RequestStamp;
use engine::{Candidate, CandidateKind, KeyEvent, TextRef};

/// 一个展示槽位指向什么。两个域永不互相别名：L1 用**原始基线下标**，L2 用 token id。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SlotTarget {
    /// 完整 L1 基线（`cached_candidate_snapshot`）里的既有候选。
    L1 { base_index: u32 },
    /// 当前 generation 已注册并 published 的 L2 token。
    L2Token { token_id: u64 },
}

impl SlotTarget {
    /// wire 上的稳定 kind：1 = L1，2 = L2 token。
    pub(crate) const fn kind_code(self) -> u32 {
        match self {
            Self::L1 { .. } => 1,
            Self::L2Token { .. } => 2,
        }
    }

    pub(crate) const fn reference(self) -> u64 {
        match self {
            Self::L1 { base_index } => base_index as u64,
            Self::L2Token { token_id } => token_id,
        }
    }

    pub(crate) const fn is_l1(self, base_index: u32) -> bool {
        matches!(self, Self::L1 { base_index: b } if b == base_index)
    }

    /// 是否是 L2 token 槽位（与具体 token id 无关）。
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) const fn is_token_slot(self) -> bool {
        matches!(self, Self::L2Token { .. })
    }

    pub(crate) const fn is_token(self, token_id: u64) -> bool {
        matches!(self, Self::L2Token { token_id: t } if t == token_id)
    }
}

/// 一个展示槽位：opaque 稳定 id + 目标域 + AI 首槽确认标记。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ProjectionSlot {
    pub stable_id: u64,
    pub target: SlotTarget,
    pub ai_promoted: bool,
}

/// 已安装的投影表。
#[derive(Clone, Debug)]
pub(crate) struct L2PromotionProjection {
    /// 非零、单调递增；同一 generation 内唯一标识这份表。
    pub display_revision: u64,
    pub frame_generation: u64,
    /// 完整原始 L2 stamp（candidateSnapshot 的 digest 永远来自原始基线，不来自本表）。
    pub stamp: L2RequestStamp,
    /// `0` = 无超时约束；否则 `last_event_ms >= expires_at_ms` 即失效。
    pub expires_at_ms: u64,
    pub slots: Vec<ProjectionSlot>,
    /// 首槽（AI 已确认）的 stable id。
    pub promoted_stable_id: u64,
    /// 该 promotion 是经本机 fail-closed gate 判定 risk 已验证后才安装的。
    pub risk_verified: bool,
}

impl L2PromotionProjection {
    pub(crate) fn slot(&self, index: usize) -> Option<ProjectionSlot> {
        self.slots.get(index).copied()
    }

    pub(crate) fn find(&self, stable_id: u64) -> Option<ProjectionSlot> {
        self.slots
            .iter()
            .find(|slot| slot.stable_id == stable_id)
            .copied()
    }
}

/// 已授予、尚未 apply 的 promotion。
#[derive(Clone, Debug)]
pub(crate) struct PendingPromotion {
    /// 即将生效的 `display_revision`（apply 成功后成为投影表的值）。
    pub display_revision: u64,
    /// 首槽即将使用的 stable id。
    pub stable_id: u64,
    pub frame_generation: u64,
    /// 授予时的导航 epoch：任何后续导航都会让 apply 失败（freeze 迟到）。
    pub navigation_epoch: u64,
    pub expires_at_ms: u64,
    pub stamp: L2RequestStamp,
    pub target: SlotTarget,
}

/// `readiness` 的只读视图（wire 编码前）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct PromotionReadiness {
    pub flags: u32,
    pub rejection: u32,
    pub dimension: u32,
    pub reserved: u32,
    pub frame_generation: u64,
    pub display_revision: u64,
    pub stable_id: u64,
    pub target: Option<SlotTarget>,
}

/// `snapshot` 的 owned 视图。
#[derive(Clone, Debug)]
pub(crate) struct PromotionSnapshotView {
    pub frame_generation: u64,
    pub display_revision: u64,
    pub promoted_stable_id: u64,
    pub stamp: L2RequestStamp,
    pub slots: Vec<ProjectionSlot>,
}

impl LxHostInner {
    /// 投影是否已安装。
    pub(crate) fn projection_active(&self) -> bool {
        self.l2_projection.is_some()
    }

    /// 是否已有 grant 在等待 apply。
    pub(crate) fn promotion_pending(&self) -> bool {
        self.l2_pending_promotion.is_some()
    }

    /// 把一段 owned wire 挂到宿主借用缓冲上，返回指向它的 `LxBytes`。
    ///
    /// 借用有效期与既有规范一致：下一次同 handle 调用前有效。空负载给
    /// `ptr = null, len = 0`，调用者不得解引用。
    pub(crate) fn stage_projection_wire(
        &mut self,
        bytes: Vec<u8>,
    ) -> Result<crate::LxBytes, LxStatus> {
        self.projection_scratch = bytes;
        if self.projection_scratch.is_empty() {
            return Ok(crate::LxBytes {
                ptr: core::ptr::null(),
                len: 0,
                _pad: 0,
            });
        }
        let len = u32::try_from(self.projection_scratch.len()).map_err(|_| LxStatus::Internal)?;
        Ok(crate::LxBytes {
            ptr: self.projection_scratch.as_ptr(),
            len,
            _pad: 0,
        })
    }

    /// 分配永不复用的 opaque stable id（0 保留 = 无 id）。
    pub(crate) fn next_stable_id(&mut self) -> u64 {
        self.projection_stable_id_floor = self.projection_stable_id_floor.wrapping_add(1).max(1);
        self.projection_stable_id_floor
    }

    /// 分配非零单调递增的 `display_revision`。
    pub(crate) fn next_display_revision(&mut self) -> u64 {
        self.projection_revision_floor = self.projection_revision_floor.wrapping_add(1).max(1);
        self.projection_revision_floor
    }

    /// 清投影与待应用 grant（输入修改、隐藏、scheme/context/privacy/focus 变化都走这里）。
    /// revision/id 计数器只增不减，因此旧 payload 永远不会与新 id 撞上。
    pub(crate) fn clear_l2_projection(&mut self) {
        if let Some(projection) = self.l2_projection.take() {
            self.highlight = match projection.slot(self.highlight as usize) {
                Some(ProjectionSlot {
                    target: SlotTarget::L1 { base_index },
                    ai_promoted: false,
                    ..
                }) => base_index,
                _ => 0,
            };
            // 撤销首槽插入或前移只会让其他候选左移，仍在窗口内时保留起点。
            self.window_start = self.window_start.min(self.highlight);
        }
        self.l2_pending_promotion = None;
        self.promotion_token = None;
    }

    /// 展示表总条数（有投影时 = 投影槽位数，否则 = 原始 L1 基线长度）。
    pub(crate) fn display_total(&mut self) -> Result<usize, LxStatus> {
        self.ensure_candidates()?;
        if let Some(projection) = self.l2_projection.as_ref() {
            return Ok(projection.slots.len());
        }
        Ok(self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len))
    }

    /// 展示下标 `[start, end)` 的候选（导航/publish/slice 共用同一来源）。
    pub(crate) fn display_window(
        &mut self,
        start: usize,
        end: usize,
    ) -> Result<Vec<Candidate>, LxStatus> {
        self.ensure_candidates()?;
        let Some(baseline) = self.cached_candidate_snapshot.as_ref() else {
            return Err(LxStatus::Internal);
        };
        let Some(projection) = self.l2_projection.as_ref() else {
            return Ok(baseline
                .get(start..end)
                .map_or_else(Vec::new, <[Candidate]>::to_vec));
        };
        let slots = projection.slots.get(start..end).unwrap_or(&[]);
        let mut out = Vec::with_capacity(slots.len());
        for slot in slots {
            out.push(self.projection_candidate(slot.target)?);
        }
        Ok(out)
    }

    /// 槽位 → 展示候选。L1 直接复用基线候选（文本与 key_span 原样），L2 token 用已
    /// 注册的 overlay 文本与完整剩余跨度。
    fn projection_candidate(&self, target: SlotTarget) -> Result<Candidate, LxStatus> {
        match target {
            SlotTarget::L1 { base_index } => self
                .cached_candidate_snapshot
                .as_ref()
                .and_then(|items| items.get(base_index as usize))
                .cloned()
                .ok_or(LxStatus::StaleResult),
            SlotTarget::L2Token { token_id } => Ok(Candidate {
                text: TextRef::Owned(self.token_text(token_id)?),
                key_span: self.remaining_key_span(),
                kind: CandidateKind::Word,
            }),
        }
    }

    /// 已注册 L2 token 的本地文本（只认 overlay 当前持有的 token，不信任任何外部输入）。
    pub(crate) fn token_text(&self, token_id: u64) -> Result<String, LxStatus> {
        if let Some((id, text)) = &self.promotion_token
            && *id == token_id
        {
            return Ok(text.clone());
        }
        let view = self.l2_overlay.as_ref().ok_or(LxStatus::StaleResult)?;
        let position = view
            .token_ids
            .iter()
            .position(|token| *token == token_id)
            .ok_or(LxStatus::StaleResult)?;
        view.result
            .replacement_candidates
            .get(position)
            .map(|candidate| candidate.text.clone())
            .ok_or(LxStatus::StaleResult)
    }

    /// Space / 数字 / 鼠标 / trusted select 共用的唯一映射：展示下标 → 上屏目标。
    ///
    /// 投影存在时下标必须落在投影槽位里（越界 = `InvalidArgument`，绝不回落到基线，
    /// 否则展示顺序与实际上屏内容会分叉）；无投影时保持 legacy `display_to_base` 语义。
    pub(crate) fn selection_target(&mut self, display_index: u32) -> Result<SlotTarget, LxStatus> {
        if let Some(projection) = self.l2_projection.as_ref() {
            return projection
                .slot(display_index as usize)
                .map(|slot| slot.target)
                .ok_or(LxStatus::InvalidArgument);
        }
        Ok(SlotTarget::L1 {
            base_index: self.base_index(display_index),
        })
    }

    /// 按目标域真正上屏：L1 走正常 `Select`（学习层照常记录），L2 token 走 Engine 的
    /// 一次性 token 选择（`learning = false`：promote 后不学习）。
    pub(crate) fn commit_target_with_intent(
        &mut self,
        target: SlotTarget,
        intent: engine::SelectionIntent,
    ) -> Result<*const LxFrame, LxStatus> {
        match target {
            SlotTarget::L1 { base_index } => self
                .handle_key_with_intent(KeyEvent::Select(base_index), false, intent)
                .map(|(frame, _)| frame),
            SlotTarget::L2Token { token_id } => {
                // 投影必须是这份 token 的唯一权威，且 Engine 仍持有同一份注册。
                let projection = self.l2_projection.as_ref().ok_or(LxStatus::StaleResult)?;
                let held = projection
                    .slots
                    .iter()
                    .any(|slot| slot.target.is_token(token_id));
                if !held
                    || self.engine.l2_registration_stamp() != projection.stamp.registration_stamp()
                {
                    return Err(LxStatus::StaleResult);
                }
                self.commit_published_token_with_intent(token_id, intent)
            }
        }
    }
}
