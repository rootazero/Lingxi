//! L2 promotion 的授予/应用/选择执行体。
//!
//! 生命周期固定为：`record_l2_claim` → gate 判定 `Promote` → [`stage_promotion`] 登记
//! 待应用项 → [`apply_l2_promotion`] 安装投影表 → [`select_projection_target`] /
//! Space / 数字 / 鼠标统一上屏。
//!
//! 关键不变量：
//! * apply **不推进** input generation，因此同一 generation 的旧 payload 只能靠
//!   `display_revision` + `stable_id` 拒绝；
//! * 每个输入最多 apply 一次（pending 被 `take`）；
//! * 失败路径零改动：所有校验先于任何 mutator 执行；
//! * 投影安装不触碰 `display_to_base` / `mixed_v2_active`，所以 `l2_snapshot()` 与
//!   `lx_host_select_l2_candidate` 的原语义保持完整。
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

    /// 由 gate 的 `Promote` 结果登记待应用项。展示表保持不变（apply 之前不生效）。
    ///
    /// 返回 `false` = 目标无法映射到当前合法域（不许猜测，直接放弃）。
    pub(crate) fn stage_promotion(
        &mut self,
        grant: ai::PromotionGrant,
        current: &L2RequestStamp,
        expires_at_ms: u64,
    ) -> bool {
        let Some((target, _text)) = self.resolve_grant_target(&grant) else {
            return false;
        };
        self.stage_promotion_target(target, current, expires_at_ms);
        true
    }

    /// Shared execution seam; callers must authorize the target under their own policy.
    pub(super) fn stage_promotion_target(
        &mut self,
        target: SlotTarget,
        current: &L2RequestStamp,
        expires_at_ms: u64,
    ) {
        let display_revision = self.next_display_revision();
        let stable_id = self.next_stable_id();
        let frame_generation = self.generation;
        let navigation_epoch = self.navigation_epoch;
        self.l2_pending_promotion = Some(PendingPromotion {
            display_revision,
            stable_id,
            frame_generation,
            navigation_epoch,
            expires_at_ms,
            stamp: current.clone(),
            target,
        });
    }

    /// `l1_index` 指向**完整 L1 基线**的既有候选（文本必须仍然一致）；否则目标必须是
    /// 当前 overlay 里已注册的 L2 token。两者都不成立 = 不可执行的 grant。
    fn resolve_grant_target(&mut self, grant: &ai::PromotionGrant) -> Option<(SlotTarget, String)> {
        if let Some(index) = grant.l1_index {
            let base_index = u32::try_from(index).ok()?;
            self.ensure_candidates().ok()?;
            let baseline = self.cached_candidate_snapshot.as_ref()?;
            let candidate = baseline.get(index)?;
            let text = self.engine.resolve(&candidate.text).to_owned();
            if text != grant.target {
                return None;
            }
            return Some((SlotTarget::L1 { base_index }, text));
        }
        let token_id = self.token_for_text(&grant.target)?;
        Some((SlotTarget::L2Token { token_id }, grant.target.clone()))
    }

    /// 文本 → 当前已发布 L2 token（只认 overlay 自己的顺序，不重排）。
    fn token_for_text(&self, text: &str) -> Option<u64> {
        if let Some((id, target)) = &self.promotion_token
            && target == text
        {
            return Some(*id);
        }
        let view = self.l2_overlay.as_ref()?;
        let position = view
            .result
            .replacement_candidates
            .iter()
            .position(|candidate| candidate.text == text)?;
        view.token_ids.get(position).copied()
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
        if self.promotion_conflicts_with_selection_preference(&target) {
            return Some(PromotionRejection::HabitConflict);
        }
        None
    }

    /// 重建**主投影表**：`[promotion 目标（AI 已确认标记）] + 完整原 L1 基线`。
    ///
    /// 契约：
    /// * L1 目标：目标按**稳定**方式移到首槽并从原位去重（每个 L1 恰好一次，其余保持
    ///   原次序），主表长度 = 原 L1 基线长度 N，此时主表里**没有任何 L2 token**；
    /// * L2 token 目标：主表 = promoted token + 完整原 L1，长度 N+1，因此投影期间展示层
    ///   total 就是 N+1（`set_view`/slice/Select 都按它校验与寻址）；
    /// * 目标若是 L2 token，主表里也只有**它自己**一个 L2 token，其余 L2 token 一个都
    ///   不进主表 —— 它们仍留在 overlay 专属的 1–2 个「额外首行槽」里，由
    ///   `select_l2_candidate` 单独提交。它们在主表里根本不存在，因此
    ///   `select_projection_target` 找不到对应 `stable_id` 就会如实 `StaleResult`，
    ///   绝不会出现“同一 token 两个入口提交两次”；
    /// * 因此 Swift 侧只需按 snapshot 过滤掉已被 promote 的那个 token，其余额外槽照常
    ///   画，既不会与主表重复显示，也没有任何 token 被主表吞掉。
    ///
    /// 任一目标不可解析则整体失败，不安装半张表。
    fn plan_slots(
        &mut self,
        target: SlotTarget,
        promoted_id: u64,
    ) -> Result<Vec<ProjectionSlot>, LxStatus> {
        self.ensure_candidates()?;
        let baseline = self
            .cached_candidate_snapshot
            .clone()
            .ok_or(LxStatus::Internal)?;
        let mut slots = Vec::with_capacity(baseline.len());
        match target {
            SlotTarget::L1 { base_index } => {
                // 目标必须是**当前**基线里的候选，否则整张表不装（stale）。
                baseline
                    .get(base_index as usize)
                    .ok_or(LxStatus::StaleResult)?;
            }
            // L2 目标先解析一次：文本取不到就不装表。
            SlotTarget::L2Token { token_id } => {
                self.token_text(token_id)?;
            }
        }
        slots.push(ProjectionSlot {
            stable_id: promoted_id,
            target,
            ai_promoted: true,
        });
        for index in 0..baseline.len() {
            let base_index = u32::try_from(index).map_err(|_| LxStatus::Internal)?;
            if target.is_l1(base_index) {
                continue;
            }
            slots.push(ProjectionSlot {
                stable_id: self.next_stable_id(),
                target: SlotTarget::L1 { base_index },
                ai_promoted: false,
            });
        }
        // 这里**刻意不再**拼接任何 supplement token：把其余 L2 token 塞进普通 slots 会
        // 占掉普通 L1 分页的槽位（并和 overlay 专属额外槽双显）。未 promote 的 token 继续
        // 只走 overlay 专属槽 + `select_l2_candidate` 的单独 token 域。
        debug_assert_eq!(
            slots.len(),
            baseline.len() + usize::from(matches!(target, SlotTarget::L2Token { .. })),
            "主表长度只能是 N（L1 目标）或 N+1（L2 token 目标）"
        );
        Ok(slots)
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
        let expiry = pending.expires_at_ms;
        let revision = pending.display_revision;
        let stamp = pending.stamp.clone();
        let target = pending.target;
        let slots = match self.plan_slots(target, stable_id) {
            Ok(slots) => slots,
            Err(_) => {
                self.l2_pending_promotion = None;
                return Err(LxStatus::StaleResult);
            }
        };
        let Some(first_row_count) = self.reported_first_row_count() else {
            return Err(LxStatus::StaleResult);
        };
        self.l2_pending_promotion = None;
        self.l2_projection = Some(L2PromotionProjection {
            display_revision: revision,
            frame_generation: self.generation,
            stamp,
            expires_at_ms: expiry,
            slots,
            promoted_stable_id: stable_id,
            // Only locally authorized legacy or registered local-context targets reach staging.
            risk_verified: true,
        });
        // 首行是展示度量：把度量对齐到刚安装的投影，使 Swift 随后同帧上报的
        // first_row_count 走幂等分支，不会把刚安装的投影 / token 清掉。
        let displayed = self
            .l2_projection
            .as_ref()
            .map_or(0, |projection| projection.slots.len());
        let first_row =
            u32::try_from(first_row_count.min(displayed)).map_err(|_| LxStatus::Internal)?;
        self.reported_first_row = Some((self.generation, first_row));
        self.window_start = 0;
        self.highlight = 0;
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
