//! Apply same-position L1 markers once, with generation, navigation and deadline checks.
//! The existing revision and stable-ID ABI remains authoritative for marked frames.
use super::LxHostInner;
use super::l2_promotion::{
    L2PromotionProjection, PendingPromotion, ProjectionSlot, PromotionReadiness,
    PromotionSnapshotView, SlotTarget,
};
use crate::LxStatus;
use ai::PromotionRejection;
use ai::l2_contract::L2RequestStamp;

impl LxHostInner {
    /// Whether the legacy calibrated policy is configured. Complete Exact promotion has
    /// its own local policy; callers must use pending/projection IDs and `canApply` for
    /// actual readiness rather than this cosmetic flag.
    pub(crate) fn promotion_gate_configured(&self) -> bool {
        self.promotion_calibration.is_some()
    }

    /// Shared execution seam; callers must authorize the target under their own policy.
    pub(super) fn stage_promotion_target(
        &mut self,
        target: SlotTarget,
        current: &L2RequestStamp,
        expires_at_ms: u64,
        marked_indices: Vec<u32>,
    ) {
        let display_revision = self.next_display_revision();
        let stable_id = self.next_stable_id();
        let frame_generation = self.generation;
        let navigation_epoch = self.navigation_epoch;
        self.l2_pending_promotion = Some(PendingPromotion {
            marked_indices,
            display_revision,
            stable_id,
            frame_generation,
            navigation_epoch,
            expires_at_ms,
            stamp: current.clone(),
            target,
        });
    }

    /// 待应用项此刻能否执行：risk 已验证（隐含于 grant）、未冻结、未超时、完整 stamp
    /// 一致、无 legacy V2 排序冲突。返回**类型化**拒绝原因供 readiness 上报。
    fn apply_refusal(&self, pending: &PendingPromotion) -> Option<PromotionRejection> {
        if pending.frame_generation != self.generation {
            return Some(PromotionRejection::Stale);
        }
        // 任意导航（即使没有改变高亮）都冻结迟到的 apply。
        if pending.navigation_epoch != self.navigation_epoch {
            return Some(PromotionRejection::Frozen);
        }
        if self.has_installed_order() {
            return Some(PromotionRejection::Stale);
        }
        if pending.expires_at_ms != 0 && self.last_event_ms >= pending.expires_at_ms {
            return Some(PromotionRejection::Timeout);
        }
        if self.engine.l2_registration_stamp() != pending.stamp.registration_stamp()
            || self.ai.candidate_revision() != Some(pending.stamp.l1_revision)
        {
            return Some(PromotionRejection::Stale);
        }
        let target = match pending.target {
            SlotTarget::L1 { base_index } => self
                .cached_candidate_snapshot
                .as_ref()
                .and_then(|baseline| baseline.get(base_index as usize))
                .map(|candidate| self.engine.resolve(&candidate.text).to_owned()),
            SlotTarget::L2Token { token_id } => self.token_text(token_id).ok(),
        };
        let Some(target) = target else {
            return Some(PromotionRejection::Stale);
        };
        // A verified duplicate merely decorates L1. Independently scored targets still
        // need the preference gate at apply time as well as at admission.
        let duplicate = matches!(pending.target, SlotTarget::L1 { base_index } if pending.marked_indices.contains(&base_index));
        if !duplicate && self.promotion_conflicts_with_selection_preference(&target) {
            return Some(PromotionRejection::HabitConflict);
        }
        None
    }

    /// A projection is a one-to-one view of L1. Never put a token in a numbered slot.
    fn plan_slots(&mut self, pending: &PendingPromotion) -> Result<Vec<ProjectionSlot>, LxStatus> {
        let SlotTarget::L1 { base_index: marked } = pending.target else {
            return Err(LxStatus::StaleResult);
        };
        self.ensure_candidates()?;
        let count = self
            .cached_candidate_snapshot
            .as_ref()
            .ok_or(LxStatus::Internal)?
            .len();
        if marked as usize >= count {
            return Err(LxStatus::StaleResult);
        }
        Ok((0..count as u32)
            .map(|base_index| ProjectionSlot {
                stable_id: if base_index == marked {
                    pending.stable_id
                } else {
                    self.next_stable_id()
                },
                target: SlotTarget::L1 { base_index },
                ai_promoted: base_index == marked || pending.marked_indices.contains(&base_index),
            })
            .collect())
    }

    /// 当前 overlay 的 token 顺序（不含任何重排）。仅供测试观察。
    #[cfg(test)]
    pub(crate) fn overlay_token_ids(&self) -> Vec<u64> {
        self.l2_overlay
            .as_ref()
            .map_or_else(Vec::new, |view| view.token_ids.clone())
    }

    /// 只读 readiness：告诉宿主“有没有可应用的 promotion、被什么拒绝、要用的
    /// `display_revision` + `stable_id`”。不改任何状态。
    pub(crate) fn l2_promotion_readiness(
        &self,
        expected_generation: u64,
    ) -> Result<PromotionReadiness, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        let mut readiness = PromotionReadiness {
            frame_generation: self.generation,
            ..PromotionReadiness::default()
        };
        if self.promotion_gate_configured() {
            readiness.flags |= crate::ai_wire::l2_promotion_wire::FLAG_GATE_CONFIGURED;
        }
        if let Some(projection) = self.l2_projection.as_ref() {
            readiness.flags |= crate::ai_wire::l2_promotion_wire::FLAG_INSTALLED;
            readiness.display_revision = projection.display_revision;
            readiness.stable_id = projection.promoted_stable_id;
            readiness.target = projection
                .find(projection.promoted_stable_id)
                .map(|slot| slot.target);
            return Ok(readiness);
        }
        let Some(pending) = self.l2_pending_promotion.as_ref() else {
            return Ok(readiness);
        };
        readiness.flags |= crate::ai_wire::l2_promotion_wire::FLAG_PENDING;
        readiness.display_revision = pending.display_revision;
        readiness.stable_id = pending.stable_id;
        readiness.target = Some(pending.target);
        if let Some(rejection) = self.apply_refusal(pending) {
            readiness.rejection = rejection.code();
            readiness.dimension = rejection
                .unmeasured_dimension()
                .map_or(0, |dimension| dimension.code());
        }
        Ok(readiness)
    }

    /// 安装投影表。**每输入至多一次**：pending 在成功后即被消费，重复 apply 返回
    /// `StaleResult` 且零副作用。
    pub(crate) fn apply_l2_promotion(
        &mut self,
        expected_generation: u64,
        display_revision: u64,
        stable_id: u64,
    ) -> Result<*const crate::LxFrame, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        let Some(pending) = self.l2_pending_promotion.as_ref() else {
            return Err(LxStatus::StaleResult);
        };
        if pending.display_revision != display_revision || pending.stable_id != stable_id {
            return Err(LxStatus::StaleResult);
        }
        if self.apply_refusal(pending).is_some() {
            return Err(LxStatus::StaleResult);
        }
        self.reported_first_row_count()
            .ok_or(LxStatus::StaleResult)?;
        let pending = self
            .l2_pending_promotion
            .take()
            .ok_or(LxStatus::StaleResult)?;
        let slots = self.plan_slots(&pending)?;
        self.l2_projection = Some(L2PromotionProjection {
            display_revision,
            frame_generation: self.generation,
            stamp: pending.stamp,
            expires_at_ms: pending.expires_at_ms,
            slots,
            promoted_stable_id: stable_id,
            // Only locally authorized legacy or registered local-context targets reach staging.
            risk_verified: true,
        });
        self.publish()
    }

    /// 只读 owned snapshot（槽位表 + 完整原 stamp 身份）。它本身**不授予**执行权。
    pub(crate) fn l2_promotion_snapshot(
        &self,
        expected_generation: u64,
    ) -> Result<PromotionSnapshotView, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        let projection = self.l2_projection.as_ref().ok_or(LxStatus::StaleResult)?;
        Ok(PromotionSnapshotView {
            frame_generation: projection.frame_generation,
            display_revision: projection.display_revision,
            promoted_stable_id: projection.promoted_stable_id,
            stamp: projection.stamp.clone(),
            slots: projection.slots.clone(),
        })
    }

    /// 按 `(display_revision, stable_id)` 选择投影槽位上屏。
    ///
    /// 执行权判定（全部通过才允许上屏）：投影存在、revision 匹配、risk 已验证、
    /// 无 legacy V2 排序冲突、未超时、frame generation 一致、完整 stamp 一致。
    pub(crate) fn select_projection_target_with_intent(
        &mut self,
        expected_generation: u64,
        display_revision: u64,
        stable_id: u64,
        intent: engine::SelectionIntent,
    ) -> Result<*const crate::LxFrame, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        let projection = self.l2_projection.as_ref().ok_or(LxStatus::StaleResult)?;
        if projection.display_revision != display_revision || !projection.risk_verified {
            return Err(LxStatus::StaleResult);
        }
        if self.has_installed_order() || projection.frame_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        if projection.expires_at_ms != 0 && self.last_event_ms >= projection.expires_at_ms {
            return Err(LxStatus::StaleResult);
        }
        if self.engine.l2_registration_stamp() != projection.stamp.registration_stamp() {
            return Err(LxStatus::StaleResult);
        }
        let slot = projection.find(stable_id).ok_or(LxStatus::StaleResult)?;
        self.commit_target_with_intent(slot.target, intent)
    }

    /// 导航（翻页/移高亮）后把投影与 overlay 重新绑定到新 generation。
    ///
    /// 导航本身不改变投影内容：唯一展示表继续有效，只是它的 generation 随宿主推进。
    pub(crate) fn rebind_projection_generation(&mut self) {
        let generation = self.generation;
        // The measured row has not changed merely because the highlight moved. Rebind
        // that fact too, so an identical render report cannot discard the retained overlay.
        // A genuinely different count still follows set_first_row_count's invalidation gate.
        if let Some((_, count)) = self.reported_first_row {
            self.reported_first_row = Some((generation, count));
        }
        if let Some(projection) = self.l2_projection.as_mut() {
            projection.frame_generation = generation;
        }
        if let Some(view) = self.l2_overlay.as_mut() {
            view.frame_generation = generation;
        }
    }
}
