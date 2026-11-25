//! Bounded kind=27 input seam and atomic L2 publication. Never reads host documents.
use super::LxHostInner;
use crate::ai_host::contracts::{PublicationError, publish_l2};
use crate::ai_wire::l2_overlay::L2OverlayView;
use crate::{LxFrame, LxStatus};
use ai::l2_contract::{BoundedLocalCandidate, L2Result};
use ai::{
    CandidateId, CandidateItem, CandidateKind, CandidateSnapshot, CompositionRevision,
    ContextRevision, Generation, L2Overlay, L2OverlayAnchor, L2OverlayConfig, L2OverlayHighlight,
    L2RankingInput, SchedulerEffect,
};
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, digest};

/// Host-side promoted view handed to Swift so it can place the promoted word in
/// the first slot and commit it with Space. `token_id = 0` means "no L2 token"
/// (the promotion moves an existing L1 candidate); `l1_index = u32::MAX` means
/// "not an existing L1 candidate". Promotions are only present when the local
/// fail-closed policy granted them; see `ai::l2_promotion`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct PendingL2Claim {
    /// The exact stamp the claim arrived with; promotions need it to still be current.
    pub stamp: ai::l2_contract::L2RequestStamp,
    pub claim: ai::DecisionClaim,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct PromotedL2View {
    pub token_id: Option<u64>,
    pub l1_index: Option<u32>,
}

#[derive(Clone)]
pub(crate) struct L2Input {
    pub(crate) input: L2RankingInput,
    pub(super) frame_generation: u64,
    pub(super) deadline_ms: u64,
    pub(super) local_context: Option<super::local_context_score::PendingLocalContext>,
}

/// Sentence and expression-completion admissions grant a supplemental choice only,
/// never promotion into the L1 first slot.
fn promotion_target_is_supplement_only(candidate: &L2CandidateClaim, target: &str) -> bool {
    matches!(
        candidate.proof_kind,
        ProofKind::ContextSentence | ProofKind::ExpressionCompletion
    ) && candidate.text == target
}

impl LxHostInner {
    /// 唯一生产入口：Rust debounce 到期后取本地快照，不消费旧 Rank/Continuation。
    pub(crate) fn start_cloud_l2(
        &mut self,
        id: ai::TrackBCIdentity,
        now_ms: u64,
    ) -> Result<Vec<ai::SchedulerEffect>, LxStatus> {
        if self.is_wubi86() {
            return Ok(Vec::new());
        }
        use ai::l2_contract::{AssociationMode, L2ProviderRequest, L2RequestStamp, context_digest};
        let config = self
            .ai
            .runtime
            .track_b_v2_config()
            .cloned()
            .ok_or(LxStatus::StaleResult)?;
        if !config.ai_enabled {
            return Ok(Vec::new());
        }
        let normalized_pinyin = self
            .engine
            .l2_request_pinyin()
            .ok_or(LxStatus::StaleResult)?;
        let local = self.engine.l2_registration_stamp();
        // 生产不再有 `continuation_enabled` feature 开关：该 flag 恒为 false，会丢掉已授权的
        // L2 语义上下文。`l2_request_context()` 只返回经授权、有界的 overlay 上下文，
        // 不读文档、不落盘。
        let context = self.ai.runtime.l2_request_context();

        // AssociationMode 的语义：
        // - Enabled: context 存在
        // - DisabledWithoutContext: context 不存在；exact/correction 仍可用
        // 有界延续由独立 timing_eligible 控制，不能用 context 推断停顿资格。
        let mode = if context.is_some() {
            AssociationMode::Enabled
        } else {
            AssociationMode::DisabledWithoutContext
        };
        let stamp = L2RequestStamp {
            schema_version: 1,
            request_id: 1,
            session_id: id.session_id,
            activation_id: id.activation_token,
            generation: local.generation,
            config_revision: config.config_revision,
            privacy_revision: config.consent_revision,
            composition_revision: local.composition_revision,
            raw_key_digest: local.raw_key_digest,
            normalized_key_digest: local.normalized_key_digest,
            remaining_key_span: local.remaining_key_span,
            selected_prefix_digest: digest(b""),
            l1_revision: id.candidate_revision,
            l1_candidate_digest: [1; 32],
            engine_instance: local.engine_instance,
            dictionary_epoch: local.dictionary_epoch,
            scheme: local.scheme.clone(),
            association_mode: mode,
            context_revision: local.context_revision,
            context_digest: context_digest(context.as_ref())
                .map_err(|_| LxStatus::InvalidArgument)?,
        };
        let selected_prefix = self
            .engine
            .frame()
            .preedit
            .iter()
            .filter(|s| s.kind == engine::PreeditKind::Committed)
            .map(|s| s.text.as_str())
            .collect::<String>();
        // Timing eligibility is a scheduler decision, independent of context
        // capability. It is retained in the provider payload for validation.
        let decoded_syllables = normalized_pinyin.split_whitespace().count();
        let timing_eligible = now_ms.saturating_sub(
            self.ai
                .runtime
                .track_bc_cohort_created_ms()
                .unwrap_or(now_ms),
        ) >= ai::L2_FOLLOW_UP_WAKE_MS
            || decoded_syllables > ai::L2_SHORT_SYLLABLE_LIMIT;
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: local.scheme,
            normalized_pinyin,
            selected_prefix,
            remaining_key_digest: local.normalized_key_digest,
            association_mode: mode,
            context,
            l1_preview: Vec::new(),
            timing_eligible,
        };
        let privacy = if config.mode == ai::L2ProviderMode::Cloud {
            ai::L2Privacy::Cloud
        } else {
            ai::L2Privacy::Local
        };
        let input = self.bind_l2_dispatch(crate::ai_wire::L2DispatchEnvelope {
            privacy: if privacy == ai::L2Privacy::Cloud {
                1
            } else {
                0
            },
            stamp,
            payload,
        })?;
        let mut effects = self.ai.runtime.dispatch_l2_ready(now_ms, input, privacy);
        if effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::L2Request { .. }))
        {
            effects.extend(
                self.ai
                    .runtime
                    .consume_track_bc_wake(id, now_ms, !timing_eligible),
            );
        }
        Ok(effects)
    }

    /// 当前 Engine L2 注册 stamp 的 context revision（只读对账，不推进任何状态）。
    pub(crate) fn l2_context_revision(&self) -> u64 {
        self.engine.l2_registration_stamp().context_revision
    }

    /// wire `ContextChanged.fields.context_revision` 是否正好是当前 stamp 的下一版。
    /// 只读：校验失败时调用方必须 fail closed，旧 L2 与 stamp 都保持不变。
    pub(crate) fn accepts_l2_context_revision(&self, next: u64) -> bool {
        self.engine
            .l2_registration_stamp()
            .context_revision
            .checked_add(1)
            == Some(next)
    }

    /// 推进 Engine context revision；只接受已经 [`Self::accepts_l2_context_revision`] 放行的值。
    /// 必须在 `invalidate_l2` **之后**调用：先用旧 stamp 回滚旧 L2，再推进 revision，
    /// 否则旧 registry 条目会以旧 revision 存活，或在只推进不丢弃时允许旧请求在新 revision 下发布。
    pub(crate) fn advance_l2_context_revision(&mut self, next: u64) {
        debug_assert!(
            self.accepts_l2_context_revision(next),
            "context revision 必须严格等于当前 stamp + 1"
        );
        self.engine.set_l2_context_revision(next);
    }

    /// Navigation freezes pending inference, not already published canonical choices.
    pub(crate) fn freeze_pending_l2(&mut self) {
        self.l2_input = None;
        let _ = self.ai.runtime.cancel_l2();
    }

    pub(crate) fn invalidate_l2(&mut self) {
        if let Some(view) = self.l2_overlay.take() {
            let _ = self
                .engine
                .discard_l2_candidates(&view.result.request.registration_stamp());
        }
        self.l2_input = None;
        self.l2_claim = None;
        self.l2_decision_consumed = false;
        self.promoted_l2 = None;
        // 投影与待应用 promotion 同寿命：输入/隐私/焦点/排序任何变化都整体丢弃，
        // stable id 与 display revision 只增不减，旧 payload 不会命中新表。
        self.clear_l2_projection();
        let _ = self.ai.runtime.cancel_l2();
    }

    /// Record a provider decision claim **bound to the exact result stamp** it
    /// arrived with. A claim that is not bound to the current pending request and
    /// the current registration stamp is refused, so no decision can ever be
    /// acted on without a stamp.
    pub(crate) fn record_l2_claim(
        &mut self,
        stamp: &ai::l2_contract::L2RequestStamp,
        claim: ai::DecisionClaim,
    ) -> Result<(), LxStatus> {
        if self.l2_decision_consumed {
            return Err(LxStatus::StaleResult);
        }
        let pending_ok = self
            .l2_input
            .as_ref()
            .is_some_and(|pending| pending.input.request() == stamp);
        if !pending_ok || self.engine.l2_registration_stamp() != stamp.registration_stamp() {
            return Err(LxStatus::StaleResult);
        }
        self.l2_claim = Some(PendingL2Claim {
            stamp: stamp.clone(),
            claim,
        });
        Ok(())
    }

    /// Inject a calibrated promotion risk profile for the legacy short/context-dependent
    /// policy. Complete Exact promotion uses its separate local full-span policy and does
    /// not require this profile.
    /// 测试专用：在已注入 calibration 的前提下，显式构造「三个风险维度都已真实
    /// 测量且结论无冲突」的证据。
    ///
    /// 生产代码**没有任何**路径调用它（`cfg(test)`），所以生产恒为 `Unmeasured`
    /// = 拒绝旧 promotion；也不存在公开 ABI 能把风险维度放开。
    #[cfg(test)]
    pub(crate) fn set_promotion_risk_measured(&mut self) {
        self.promotion_risk_runner_up = ai::RiskSignal::MeasuredClear;
        self.promotion_risk_habit = ai::RiskSignal::MeasuredClear;
        self.promotion_risk_sensitive = ai::RiskSignal::MeasuredClear;
    }

    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn set_l2_promotion_calibration(
        &mut self,
        profile: ai::PromotionRiskProfile,
        budget: ai::PromotionBudget,
        rules: Vec<ai::DisambiguationRule>,
    ) {
        self.promotion_calibration = Some(profile);
        self.promotion_budget = budget;
        self.promotion_rules = rules;
    }

    /// 当前 generation 已由 UI 上报的真实首行条数。
    ///
    /// 没有真实测量时不能用 `page_size` 代替：分页容量可能包含多行，
    /// 用它去重会违反“只过滤首行”的 L2 契约。
    pub(crate) fn reported_first_row_count(&self) -> Option<usize> {
        match self.reported_first_row {
            Some((generation, count)) if generation == self.generation => Some(count as usize),
            _ => None,
        }
    }

    /// 当前首行度量是否真的来自 UI 上报。
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn first_row_count_is_reported(&self) -> bool {
        self.reported_first_row_count().is_some()
    }

    /// 上报 UI 首行候选数（纯展示度量）。
    ///
    /// 语义固定：
    /// * `expected_generation` 不匹配 → `StaleResult`；
    /// * `0` 或超过当前 L1 可见基线总数 → `InvalidArgument`；
    /// * 只记录“本 generation 的首行条数”，**不改 generation、不重排候选、不碰
    ///   组合/上屏状态**；
    /// * 已安装的 promotion 投影是完整的稳定表、不依赖几何：合法校验（stale / 0 /
    ///   越界）通过后只更新本度量，**不丢弃**已冻结的投影与 token，避免 Swift 在
    ///   apply 后的首次 render 回调里把刚安装的首词又清掉（违反一次置换/防闪烁）；
    /// * 只有未 installed 的 overlay/token/decision 是用旧度量算的过期产物，才安全
    ///   丢弃（不清掉即将发出的 L2 请求，也不取消 runtime）。
    pub(crate) fn set_first_row_count(
        &mut self,
        expected_generation: u64,
        first_row_count: u32,
    ) -> Result<(), LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        // 首行是**展示**度量：已安装投影时它的上界是投影槽位数，不是 L1 基线长度。
        let total = self.display_total()?;
        // 只有“当前可见基线里确实没有候选”时才允许上报 0；否则 0 条首行没有意义。
        if first_row_count as usize > total || (first_row_count == 0 && total > 0) {
            return Err(LxStatus::InvalidArgument);
        }
        // 同一 (generation, count) 的重复上报是幂等的：Swift 每次 render 都可能重报，
        // 不能让“没变”的度量把刚发布的 overlay 丢掉。
        if self.reported_first_row == Some((expected_generation, first_row_count)) {
            return Ok(());
        }
        // 已安装投影是完整稳定表，首行度量不参与它的内容/顺序。这里必须在
        // stale/publication 丢弃之前返回：合法校验已全部完成，度量更新是纯展示状态。
        if self.l2_projection.is_some() {
            self.reported_first_row = Some((expected_generation, first_row_count));
            return Ok(());
        }
        let stale_publication = self.l2_overlay.is_some()
            || self.l2_claim.is_some()
            || self.promoted_l2.is_some()
            || self.promotion_pending();
        if stale_publication {
            self.discard_l2_publication();
        }
        self.reported_first_row = Some((expected_generation, first_row_count));
        Ok(())
    }

    /// 丢弃用旧首行度量算出的 overlay/token/decision/promoted，但保留尚未返回的
    /// L2 请求与 runtime 调度（那是“即将发出的 input”，不能因度量更新被取消）。
    fn discard_l2_publication(&mut self) {
        if let Some(view) = self.l2_overlay.take() {
            let _ = self
                .engine
                .discard_l2_candidates(&view.result.request.registration_stamp());
        }
        self.l2_claim = None;
        self.l2_decision_consumed = false;
        self.promoted_l2 = None;
        self.clear_l2_projection();
        self.ai.batch.invalidate();
    }

    /// Read-only accessor for the promoted view of the current generation.
    pub(crate) fn promoted_l2(&self, expected_generation: u64) -> Result<PromotedL2View, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        Ok(self.promoted_l2.clone().unwrap_or_default())
    }

    pub(super) fn promotion_conflicts_with_selection_preference(&self, target: &str) -> bool {
        self.engine
            .current_selection_preference()
            .is_some_and(|preference| preference.target.text != target)
    }

    /// Resolve the recorded decision against local state. Fail-closed: any refusal
    /// clears the promoted view; the overlay/dedup path is unaffected.
    fn resolve_l2_promotion(
        &mut self,
        current: &ai::l2_contract::L2RequestStamp,
        candidates: &[format::ai_contract::ValidatedL2Candidate],
    ) -> ai::L2Resolution {
        let Some(pending_claim) = self.l2_claim.clone() else {
            return ai::L2Resolution::None;
        };
        // Stamp binding: the claim is only meaningful for the exact stamp it
        // arrived with. Anything else is dropped without a commit.
        if self.l2_decision_consumed || pending_claim.stamp != *current {
            self.l2_claim = None;
            return ai::L2Resolution::None;
        }
        // l1_index belongs to the complete native baseline, never the bounded AI window.
        // l2_snapshot already materialized this cache before entering publication.
        let baseline = self.cached_candidate_snapshot.as_deref().unwrap_or(&[]);
        let l1: Vec<String> = baseline
            .iter()
            .map(|c| self.engine.resolve(&c.text).to_owned())
            .collect();
        let l1_key_spans: Vec<u16> = baseline.iter().map(|c| c.key_span).collect();
        if self.promotion_conflicts_with_selection_preference(&pending_claim.claim.target)
            || (l1.first() == Some(&pending_claim.claim.target)
                && self.engine.current_selection_preference().is_some())
        {
            // A conflicting target is vetoed; an already leading habit needs no projection.
            // Only L2.B is declined. The normal supplemental admission below remains intact.
            self.l2_claim = None;
            return ai::L2Resolution::None;
        }
        // The quote must come from the local source text, never from the model.
        let source_text = self.engine.last_commit().map(|w| w.text.clone());
        let local_pinyin = self.engine.l2_request_pinyin();
        // Clues are derived *locally* from the claim's text; the wire never
        // supplies evidence families. An unsupported/over-reaching action
        // (e.g. a provider-side `correct`) refuses promotion here.
        let local = ai::LocalClueContext {
            source_text: source_text.as_deref(),
            l1: &l1,
            rules: &self.promotion_rules,
        };
        let Ok(decision) = pending_claim.claim.resolve(&local) else {
            self.l2_claim = None;
            return ai::L2Resolution::None;
        };
        let Some(first_row_count) = self.reported_first_row_count() else {
            self.l2_claim = None;
            return ai::L2Resolution::None;
        };
        let input = ai::PromotionGateInput {
            decision: &decision,
            stamp: current,
            current,
            source_text: source_text.as_deref(),
            l1: &l1,
            // L1 目标必须覆盖**完整剩余 raw span**：只覆盖部分前缀的同文候选不能当
            // promotion 目标（它会被降级为“无 L1 index”，host 只能走 L2 token 路径）。
            l1_key_spans: &l1_key_spans,
            first_row_count,
            local_pinyin: local_pinyin.as_deref(),
            exact_candidate: candidates
                .iter()
                .find(|candidate| {
                    candidate.proof_kind == ProofKind::Exact
                        && candidate.text == pending_claim.claim.target
                })
                .map(|candidate| &**candidate),
            // 导航后冻结：待处理导航存在即冻结（一次输入只允许一次）。
            navigation_frozen: self.pending_navigation.is_some(),
            already_acted: self.l2_decision_consumed,
            // 超时在 delivery 入口（`accepts_l2_delivery(now_ms)`）已经强制；
            // 这里没有可信时间戳，故不重复裁决，只对“已过期”保持不可达。
            elapsed_ms: 0,
            deadline_ms: u64::MAX,
            // The complete-expression policy uses re-proved Exact candidates.
            // These optional measurements remain relevant to the legacy short-word policy.
            runner_up: self.promotion_risk_runner_up,
            habit: self.promotion_risk_habit,
            sensitive: self.promotion_risk_sensitive,
            profile: self.promotion_calibration.as_ref(),
            budget: self.promotion_budget,
            rules: &self.promotion_rules,
        };
        let resolution = ai::evaluate_promotion(&input);
        self.l2_decision_consumed = true;
        self.l2_claim = None;
        resolution
    }

    /// 把 gate 的结论落成「只读 legacy 视图 + 待应用 projection」。
    ///
    /// * legacy `promoted_l2` 保持旧语义（只读信息，不授予执行权）；
    /// * `Promote` 同时登记一个待应用项，真正的展示顺序由
    ///   [`LxHostInner::apply_l2_promotion`] 安装的投影表决定。
    fn finish_l2_promotion(
        &mut self,
        resolution: ai::L2Resolution,
        current: &ai::l2_contract::L2RequestStamp,
        overlay: &L2Overlay,
    ) {
        let ai::L2Resolution::Promote(grant) = resolution else {
            self.promoted_l2 = None;
            return;
        };
        self.promoted_l2 = Some(match grant.l1_index {
            Some(index) => PromotedL2View {
                token_id: None,
                l1_index: u32::try_from(index).ok(),
            },
            None => PromotedL2View {
                token_id: self
                    .promotion_token
                    .as_ref()
                    .filter(|(_, text)| *text == grant.target)
                    .map(|(id, _)| *id)
                    .or_else(|| {
                        overlay
                            .l2_candidates()
                            .iter()
                            .position(|c| c.text() == grant.target)
                            .and_then(|position| {
                                self.l2_overlay
                                    .as_ref()
                                    .and_then(|view| view.token_ids.get(position).copied())
                            })
                    }),
                l1_index: None,
            },
        });
        // 超时窗口沿用本次 L2 投递的 deadline（`0` = 无约束）。
        let expires_at_ms = self.l2_input.as_ref().map_or(0, |p| p.deadline_ms);
        if !self.stage_promotion(grant, current, expires_at_ms) {
            self.promoted_l2 = None;
        }
    }

    fn l2_snapshot(&mut self) -> Result<CandidateSnapshot, LxStatus> {
        if self.has_installed_order() {
            return Err(LxStatus::StaleResult);
        }
        self.ensure_candidates()?;
        let all = self
            .cached_candidate_snapshot
            .as_ref()
            .ok_or(LxStatus::Internal)?;
        // Observation is bounded; native paging/selection retains every cached candidate.
        // The request's l1_revision binds the complete table, including unobserved tails.
        let mut items = Vec::with_capacity(all.len().min(ai::MAX_CANDIDATE_ITEMS));
        for (i, c) in all.iter().take(ai::MAX_CANDIDATE_ITEMS).enumerate() {
            let kind = Self::ai_candidate_kind(c.kind);
            items.push(CandidateItem::new(
                CandidateId::new(i as u64 + 1),
                self.engine.resolve(&c.text).to_owned(),
                c.key_span,
                kind,
                i as u16,
            ));
        }
        let s = self.engine.l2_registration_stamp();
        CandidateSnapshot::new(
            Generation::new(s.generation),
            CompositionRevision::new(s.composition_revision),
            ContextRevision::new(s.context_revision),
            String::new(),
            items,
        )
        .map_err(|_| LxStatus::StaleResult)
    }

    fn ai_candidate_kind(kind: engine::CandidateKind) -> CandidateKind {
        match kind {
            engine::CandidateKind::Sentence | engine::CandidateKind::PersonalExpression { .. } => {
                CandidateKind::Sentence
            }
            engine::CandidateKind::Word => CandidateKind::Word,
            engine::CandidateKind::Char => CandidateKind::Char,
            engine::CandidateKind::Raw | engine::CandidateKind::Wubi86 => CandidateKind::Raw,
            // Preserve the full L1 baseline so ranks, page boundaries and promotion indexes stay aligned.
            engine::CandidateKind::English => CandidateKind::Raw,
            // Emoji is never Chinese reading evidence; Raw keeps the baseline index.
            engine::CandidateKind::Emoji | engine::CandidateKind::Utility { .. } => {
                CandidateKind::Raw
            }
            engine::CandidateKind::Completion => CandidateKind::Completion,
        }
    }

    /// Normalized pinyin/context come ONLY from the existing bounded dispatch payload.
    /// Engine-owned stamp fields and the bounded L1 preview are authored locally.
    /// The preview includes only full-span non-raw candidates: partial/raw/completion
    /// readings cannot be inferred from the provider's whole remaining-key pinyin.
    pub(crate) fn bind_l2_dispatch(
        &mut self,
        envelope: crate::ai_wire::L2DispatchEnvelope,
    ) -> Result<L2RankingInput, LxStatus> {
        if self.engine.auxiliary_snapshot().active {
            return Err(LxStatus::StaleResult);
        }
        let snapshot = self.l2_snapshot()?;
        let local = self.engine.l2_registration_stamp();
        let preview_limit = match envelope.privacy {
            crate::ai_wire::l2_codec::PRIVACY_LOCAL => format::constants::L1_PREVIEW_MAX_ITEMS,
            crate::ai_wire::l2_codec::PRIVACY_CLOUD => {
                format::constants::L1_CLOUD_PREVIEW_MAX_ITEMS
            }
            _ => return Err(LxStatus::InvalidArgument),
        };
        let mut stamp = envelope.stamp;
        stamp.generation = local.generation;
        stamp.composition_revision = local.composition_revision;
        stamp.context_revision = local.context_revision;
        stamp.engine_instance = local.engine_instance;
        stamp.dictionary_epoch = local.dictionary_epoch;
        stamp.scheme = local.scheme;
        stamp.raw_key_digest = local.raw_key_digest;
        stamp.normalized_key_digest = local.normalized_key_digest;
        stamp.remaining_key_span = local.remaining_key_span;
        stamp.l1_revision = self.ai.candidate_revision().ok_or(LxStatus::StaleResult)?;
        stamp.l1_candidate_digest = snapshot_digest(&snapshot);
        let mut payload = envelope.payload;
        stamp.selected_prefix_digest = digest(payload.selected_prefix.as_bytes());
        // Never trust wire l1_preview, including its text, span or source digest.
        // The pinyin is a bounded request hint, not an Engine registration proof.
        let syllables: Vec<String> = payload
            .normalized_pinyin
            .split(' ')
            .map(str::to_owned)
            .collect();
        payload.l1_preview = snapshot
            .candidates()
            .iter()
            .filter_map(|candidate| bounded_l2_preview(candidate, &stamp, &syllables))
            .take(preview_limit)
            .collect();
        let local_context =
            self.prepare_local_context(envelope.privacy, &stamp, &mut payload, &snapshot);
        let input = L2RankingInput::new(stamp, payload);
        input.validate().map_err(|_| LxStatus::InvalidArgument)?;
        self.invalidate_l2();
        self.l2_input = Some(L2Input {
            input: input.clone(),
            frame_generation: self.generation,
            deadline_ms: 0,
            local_context,
        });
        Ok(input)
    }

    pub(crate) fn l2_pending_generation(&self) -> Option<u64> {
        self.l2_input.as_ref().map(|p| p.input.request().generation)
    }

    pub(crate) fn record_l2_request(&mut self, input: &L2RankingInput, deadline_ms: u64) {
        if let Some(pending) = self.l2_input.as_mut() {
            pending.input = input.clone();
            pending.deadline_ms = deadline_ms;
        }
    }

    pub(crate) fn accepts_l2_delivery(
        &self,
        id: crate::ai_abi::LxAiIdentity,
        stamp: &ai::l2_contract::L2RequestStamp,
        now_ms: u64,
    ) -> bool {
        let current = self.ai.last_identity();
        !self.engine.auxiliary_snapshot().active
            && self.l2_input.as_ref().is_some_and(|p| {
                p.input.request() == stamp
                    && p.frame_generation == self.generation
                    && now_ms < p.deadline_ms
                    && id.request_id == stamp.request_id
                    && id.session_id == current.session_id
                    && id.activation_token == current.activation_token
                    && id.client_token == current.client_token
                    && id.generation == current.generation
                    && id.input_epoch == current.input_epoch
                    && id.composition_revision == current.composition_revision
            })
    }

    pub(crate) fn reject_current_l2_delivery(&mut self, stamp: &ai::l2_contract::L2RequestStamp) {
        if self
            .l2_input
            .as_ref()
            .is_some_and(|p| p.input.request() == stamp)
        {
            self.invalidate_l2();
        }
    }

    /// Prepare the full bounded batch before making Engine tokens selectable.
    /// Failure clears L2 state while preserving the original publishable L1 batch.
    pub(crate) fn publish_l2_result(&mut self, result: L2Result) -> Result<(), LxStatus> {
        if self.engine.auxiliary_snapshot().active {
            self.invalidate_l2();
            return Err(LxStatus::StaleResult);
        }
        // The decision is transported on the result wire. It is accepted only when
        // it is bound to this result's stamp (pending request + registration
        // stamp); an unbound/mismatched claim simply yields no promotion.
        self.l2_claim = None;
        if let Some(claim) = result.decision.clone() {
            let _ = self.record_l2_claim(&result.request, claim);
        }
        let outcome = self.prepare_l2_publication(result);
        if outcome.is_err() {
            self.invalidate_l2();
        }
        outcome
    }

    fn build_l2_continuation_candidate(
        &self,
        current: &ai::l2_contract::L2RequestStamp,
        snapshot: &CandidateSnapshot,
        decision: &ai::DecisionClaim,
        normalized_pinyin: &str,
        first_row_count: usize,
        context: Option<&ai::ContextRecord>,
    ) -> Option<L2CandidateClaim> {
        if decision.action != ai::DECISION_ACTION_SUPPLEMENT
            || decision.quote.is_empty()
            || context.is_none_or(|c| !c.segments.iter().any(|s| s.text.contains(&decision.quote)))
        {
            return None;
        }
        let base_syllables: Vec<String> = normalized_pinyin
            .split_whitespace()
            .map(str::to_owned)
            .collect();
        let full_syllables: Vec<String> = decision
            .pinyin
            .split_whitespace()
            .map(str::to_owned)
            .collect();
        if base_syllables.is_empty()
            || full_syllables.len() <= base_syllables.len()
            || full_syllables[..base_syllables.len()] != base_syllables
            || full_syllables
                .iter()
                .any(|s| !format::ai_contract::canonical_syllable(s))
        {
            return None;
        }
        let base_len = base_syllables.len();
        let suffix_syllables = full_syllables[base_len..].to_vec();
        let base = snapshot
            .candidates()
            .iter()
            .take(first_row_count.min(snapshot.candidates().len()))
            .find(|candidate| {
                candidate.key_span() as u64
                    == current.remaining_key_span.end - current.remaining_key_span.start
                    && decision.target.starts_with(candidate.text())
                    && decision.target.chars().count() > candidate.text().chars().count()
                    && candidate.text().chars().count() == base_len
            })?;
        let suffix_text = decision
            .target
            .chars()
            .skip(base.text().chars().count())
            .collect::<String>();
        self.engine
            .validate_l2_continuation_suffix(&suffix_text, &suffix_syllables)
            .ok()?;
        let mut claim = L2CandidateClaim {
            text: decision.target.clone(),
            typed_syllables: base_syllables.clone(), // Phase 2: Supplement uses exact match for now
            normalized_syllables: full_syllables,
            continuation_syllables: suffix_syllables,
            key_span: current.remaining_key_span,
            proof_digest: [1; 32],
            proof_kind: ProofKind::BoundedContinuation,
            source: CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&current.registration_stamp());
        claim.validate().ok()?;
        Some(claim)
    }

    fn prepare_l2_publication(&mut self, mut result: L2Result) -> Result<(), LxStatus> {
        let pending = self.l2_input.clone().ok_or_else(|| {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "stale_pending_missing",
                0,
                self.generation,
                0,
                0,
                result.replacement_candidates.len(),
                0,
                result.replacement_candidates.len(),
            );
            LxStatus::StaleResult
        })?;
        let current = pending.input.request();
        let snapshot = self.l2_snapshot()?;
        let baseline_count = self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
        if pending.frame_generation != self.generation
            || self.window_start != 0
            || self.ai.candidate_revision() != Some(current.l1_revision)
            || self.engine.l2_registration_stamp() != current.registration_stamp()
            || snapshot_digest(&snapshot) != current.l1_candidate_digest
        {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "stale_gate",
                current.request_id,
                current.generation,
                current.composition_revision,
                current.l1_revision,
                result.replacement_candidates.len(),
                0,
                result.replacement_candidates.len(),
            );
            return Err(LxStatus::StaleResult);
        }
        let Some(first_row_count) = self.reported_first_row_count() else {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "first_row_unmeasured",
                current.request_id,
                current.generation,
                current.composition_revision,
                current.l1_revision,
                result.replacement_candidates.len(),
                0,
                result.replacement_candidates.len(),
            );
            return Err(LxStatus::StaleResult);
        };
        if result.sentence_candidate.as_ref().is_some_and(|sentence| {
            !pending.input.payload().timing_eligible
                || sentence.typed_syllables.join(" ") != pending.input.payload().normalized_pinyin
        }) {
            result.sentence_candidate = None;
            result
                .replacement_candidates
                .retain(|candidate| candidate.proof_kind != ProofKind::ContextSentence);
        }
        let continuation = result.decision.as_ref().and_then(|decision| {
            self.build_l2_continuation_candidate(
                current,
                &snapshot,
                decision,
                &pending.input.payload().normalized_pinyin,
                first_row_count,
                pending.input.payload().context.as_ref(),
            )
        });
        // The binary decoder preserves the claim metadata. Re-prove those
        // claims directly so typed/normalized/continuation readings survive
        // the local publication boundary.
        let validated = result
            .revalidate_locally(
                current,
                pending.input.payload().context.as_ref(),
                continuation,
                |c, s| match self.engine.prove_l2_candidate(c, s) {
                    Ok(proof) => Some(proof),
                    Err(_error) => {
                        crate::ai_host::exports::l2_diagnostic(
                            "prepare",
                            "candidate_validation",
                            current.request_id,
                            current.generation,
                            current.composition_revision,
                            current.l1_revision,
                            result.replacement_candidates.len(),
                            0,
                            result.replacement_candidates.len(),
                        );
                        None
                    }
                },
            )
            .map_err(|_error| {
                crate::ai_host::exports::l2_diagnostic(
                    "prepare",
                    "candidate_validation",
                    current.request_id,
                    current.generation,
                    current.composition_revision,
                    current.l1_revision,
                    result.replacement_candidates.len(),
                    0,
                    result.replacement_candidates.len(),
                );
                LxStatus::StaleResult
            })?;
        let candidate_count = validated.as_result().replacement_candidates.len();
        let first_row_deduped_count = validated
            .as_result()
            .replacement_candidates
            .iter()
            .filter(|candidate| {
                snapshot
                    .candidates()
                    .iter()
                    .take(first_row_count)
                    .any(|l1| l1.text() == candidate.text)
            })
            .count();
        if first_row_deduped_count > 0 {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "first_row_deduped",
                current.request_id,
                current.generation,
                current.composition_revision,
                current.l1_revision,
                result.replacement_candidates.len(),
                candidate_count.saturating_sub(first_row_deduped_count),
                first_row_deduped_count,
            );
        }
        crate::ai_host::exports::l2_diagnostic(
            "prepare",
            if candidate_count == 0 {
                "legal_zero_candidates"
            } else {
                "candidates_validated"
            },
            current.request_id,
            current.generation,
            current.composition_revision,
            current.l1_revision,
            result.replacement_candidates.len(),
            candidate_count,
            result
                .replacement_candidates
                .len()
                .saturating_sub(candidate_count),
        );
        let highlight = snapshot
            .candidates()
            .get(self.highlight as usize)
            .map_or(L2OverlayHighlight::None, |c| L2OverlayHighlight::L1(c.id()));
        if self.l2_claim.as_ref().is_some_and(|claim| {
            validated
                .as_result()
                .replacement_candidates
                .iter()
                .any(|candidate| {
                    promotion_target_is_supplement_only(candidate, &claim.claim.target)
                })
        }) {
            self.l2_claim = None;
        }
        let resolution =
            self.resolve_l2_promotion(current, &validated.as_result().replacement_candidates);
        let promoted = match &resolution {
            ai::L2Resolution::Promote(grant) if grant.calibration.is_none() => {
                Some(grant.target.as_str())
            }
            _ => None,
        };
        let supplements = validated.excluding_text(promoted);
        let overlay = L2Overlay::install_with_first_row(
            &snapshot,
            &supplements,
            L2OverlayAnchor::new(current.clone()),
            ai::L2OverlayWindow {
                page_capacity: self.page_size as usize,
                // 去重只限当前 L1 首行：`window_limit` 是展示窗宽，不等于 UI 首行。
                // 首行条数必须来自当前 generation 的真实 UI 测量。
                first_row_count,
                page_index: 0,
            },
            highlight,
            L2OverlayConfig::new(
                self.ai
                    .runtime
                    .track_b_v2_config()
                    .map_or(2, |c| c.tail_slots) as u8,
            )
            .map_err(|_| LxStatus::InvalidArgument)?,
        )
        .map_err(|_error| {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "overlay_install",
                current.request_id,
                current.generation,
                current.composition_revision,
                current.l1_revision,
                result.replacement_candidates.len(),
                candidate_count,
                result
                    .replacement_candidates
                    .len()
                    .saturating_sub(candidate_count),
            );
            LxStatus::StaleResult
        })?;
        if overlay.l1_prefix().len() != snapshot.candidates().len()
            || !overlay.displaced_l1().is_empty()
        {
            crate::ai_host::exports::l2_diagnostic(
                "prepare",
                "overlay_invariant",
                current.request_id,
                current.generation,
                current.composition_revision,
                current.l1_revision,
                result.replacement_candidates.len(),
                candidate_count,
                result
                    .replacement_candidates
                    .len()
                    .saturating_sub(candidate_count),
            );
            return Err(LxStatus::Internal);
        }
        let has_l2 = overlay.has_l2();
        crate::ai_host::exports::l2_diagnostic(
            "prepare",
            if has_l2 {
                "publication_ready"
            } else {
                "legal_zero_candidates"
            },
            current.request_id,
            current.generation,
            current.composition_revision,
            current.l1_revision,
            result.replacement_candidates.len(),
            candidate_count,
            result
                .replacement_candidates
                .len()
                .saturating_sub(candidate_count),
        );
        let identity = self.ai.last_identity();
        // 发布 L2 批次与解析 promotion 是**两件独立**的事（A/B 独立）：
        // provider 没有给出任何 supplement（合法零候选）**不能**让 promote-only 的
        // claim 被提前丢弃。所以 `has_l2()` 只决定“要不要注册 token/发 overlay effect”，
        // 绝不短路后面的 gate。
        let promotion_candidate = match &resolution {
            ai::L2Resolution::Promote(grant)
                if grant.l1_index.is_none()
                    && !overlay
                        .l2_candidates()
                        .iter()
                        .any(|candidate| candidate.text() == grant.target) =>
            {
                validated
                    .as_result()
                    .replacement_candidates
                    .iter()
                    .find(|candidate| candidate.text == grant.target)
                    .cloned()
            }
            _ => None,
        };
        if overlay.has_l2() || promotion_candidate.is_some() {
            let (candidates, _) = overlay.registration_input();
            let mut publication = validated.as_result().clone();
            publication.replacement_candidates = candidates.clone();
            publication
                .replacement_candidates
                .extend(promotion_candidate.clone());
            let supplement_count = candidates.len();
            let mut registered_promotion = None;
            let mut prepared = None;
            let mut staged = None;
            publish_l2(
                &mut self.engine,
                &publication,
                current,
                |ids| {
                    registered_promotion = promotion_candidate.as_ref().and_then(|candidate| {
                        ids.get(supplement_count)
                            .map(|id| (*id, candidate.text.clone()))
                    });
                    let mut visible = publication.clone();
                    visible.replacement_candidates.truncate(supplement_count);
                    let view = L2OverlayView::from_installed(
                        &overlay,
                        visible,
                        ids[..supplement_count].to_vec(),
                        pending.frame_generation,
                        baseline_count,
                    )
                    .map_err(|_| PublicationError::Install)?;
                    staged = Some(
                        self.ai
                            .batch
                            .with_l2_overlay(
                                crate::ai_host::L2ResultBatchEffect { view: view.clone() },
                                identity,
                            )
                            .map_err(|_| PublicationError::Publish)?,
                    );
                    prepared = Some(view);
                    Ok(())
                },
                || Ok(()),
            )
            .map_err(|error| {
                crate::ai_host::exports::l2_diagnostic(
                    "publish",
                    match error {
                        PublicationError::Contract => "publication_contract",
                        PublicationError::Engine => "publication_engine",
                        PublicationError::Install => "publication_install",
                        PublicationError::Publish => "publication_publish",
                    },
                    current.request_id,
                    current.generation,
                    current.composition_revision,
                    current.l1_revision,
                    result.replacement_candidates.len(),
                    candidate_count,
                    result
                        .replacement_candidates
                        .len()
                        .saturating_sub(candidate_count),
                );
                LxStatus::StaleResult
            })?;
            if let Some(staged) = staged {
                self.ai.batch = staged;
            }
            self.promotion_token = registered_promotion;
            self.l2_overlay = prepared;
        }
        self.finish_l2_promotion(resolution, current, &overlay);
        // 无 supplement 的成功投递也须终结宿主 pending；复用 kind28 空 overlay，
        // 不注册 token、不挪动 L1。若有 promotion，宿主随后读 readiness。
        if self.l2_overlay.is_none() {
            let mut terminal = supplements.as_result().clone();
            terminal.replacement_candidates.clear();
            let view = L2OverlayView::from_installed(
                &overlay,
                terminal,
                Vec::new(),
                pending.frame_generation,
                baseline_count,
            )
            .map_err(|_| LxStatus::StaleResult)?;
            let staged = self
                .ai
                .batch
                .with_l2_overlay(crate::ai_host::L2ResultBatchEffect { view }, identity)
                .map_err(|_| {
                    // 无法把 pending 告知宿主 = 不可执行：失败闭合，一起丢弃。
                    self.clear_l2_projection();
                    LxStatus::StaleResult
                })?;
            self.ai.batch = staged;
        }
        // 合法 none / 零候选只确认终结，不造 token，保留完整 L1。
        self.l2_input = None;
        Ok(())
    }

    /// 选择一枚已发布 L2 token 上屏。
    ///
    /// 顺序固定：generation → 与 mixed_v2/已安装排序互斥 → overlay 持有 token →
    /// Engine 本地重证明并选择（消费 token）。**只有 Engine 成功之后**才于失效
    /// host 侧 registry/overlay 并发布新帧，禁止先 invalidate 导致 token 失效。
    pub(crate) fn select_l2_candidate_with_intent(
        &mut self,
        token_id: u64,
        expected_generation: u64,
        intent: engine::SelectionIntent,
    ) -> Result<*const LxFrame, LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        // 与 mixed_v2 活动/已安装展示排序互斥：那时 L2 token 映射不可解析，失败闭合。
        if self.has_installed_order() {
            return Err(LxStatus::StaleResult);
        }
        let view = self.l2_overlay.as_ref().ok_or(LxStatus::StaleResult)?;
        if view.frame_generation != self.generation || !view.token_ids.contains(&token_id) {
            return Err(LxStatus::StaleResult);
        }
        self.commit_published_token_with_intent(token_id, intent)
    }

    /// 上屏一枚已注册并 published 的 L2 token（Engine 侧一次性消费，并按当前学习开关记录）。
    ///
    /// 调用者必须先完成自己的语义校验；本函数只负责「Engine 成功之后」的宿主收尾，
    /// 因此 Engine 失败时 host 侧 registry/overlay 保持不变（不会先 invalidate 再说）。
    pub(crate) fn commit_published_token_with_intent(
        &mut self,
        token_id: u64,
        intent: engine::SelectionIntent,
    ) -> Result<*const LxFrame, LxStatus> {
        let learn = self.engine.learning_enabled();
        let engine_frame = self
            .engine
            .select_l2_candidate_with_intent(token_id, learn, intent)
            .map_err(|_| LxStatus::StaleResult)?;
        // Engine 已消费 token；此后才失效 host 侧 registry/overlay 并推进 generation。
        self.invalidate_candidates();
        self.generation = self.generation.wrapping_add(1);
        self.preedit.clone_from(&engine_frame.preedit);
        self.truncated = engine_frame.truncated;
        self.window_start = 0;
        self.highlight = 0;
        self.view_limit = 0;
        self.publish_frame(&engine_frame, self.window_limit())
    }

    /// 展示拼音（remaining keys 标准拼音，无空格）的 owned 借用缓冲。
    ///
    /// 只在 `expected_generation` 与当前 generation 相等时返回；同一 generation 复用
    /// scratch（不重复计算），generation 进位则重算。不改 `LxPreedit` 也不改任何 ABI 尺寸。
    pub(crate) fn display_pinyin(&mut self, expected_generation: u64) -> Result<&[u8], LxStatus> {
        if expected_generation != self.generation {
            return Err(LxStatus::StaleResult);
        }
        if self.display_pinyin_generation != Some(self.generation) {
            self.display_pinyin_scratch = self.engine.display_pinyin().into_bytes();
            self.display_pinyin_generation = Some(self.generation);
        }
        Ok(&self.display_pinyin_scratch)
    }
}

/// Full-span source identity is shared by generic and strictly proven local previews.
pub(super) fn bounded_l2_preview(
    candidate: &CandidateItem,
    stamp: &ai::l2_contract::L2RequestStamp,
    syllables: &[String],
) -> Option<BoundedLocalCandidate> {
    let span = format::ai_contract::ByteSpan {
        start: stamp.remaining_key_span.start,
        end: stamp
            .remaining_key_span
            .start
            .checked_add(u64::from(candidate.key_span()))?,
    };
    if span != stamp.remaining_key_span
        || matches!(
            candidate.kind(),
            CandidateKind::Raw | CandidateKind::Completion
        )
    {
        return None;
    }
    let mut binding = stamp.l1_candidate_digest.to_vec();
    binding.extend_from_slice(&candidate.base_rank().to_le_bytes());
    binding.extend_from_slice(&span.start.to_le_bytes());
    binding.extend_from_slice(&span.end.to_le_bytes());
    binding.extend_from_slice(candidate.text().as_bytes());
    let preview = BoundedLocalCandidate {
        text: candidate.text().to_owned(),
        normalized_syllables: syllables.to_vec(),
        key_span: span,
        source_digest: digest(&binding),
    };
    preview.validate().ok().map(|()| preview)
}

fn snapshot_digest(snapshot: &CandidateSnapshot) -> [u8; 32] {
    digest(&snapshot.digest().get().to_le_bytes())
}

#[cfg(test)]
impl LxHostInner {
    /// 测试专用：注入 calibration **并且**声明三个风险维度已真实测量且无冲突。
    ///
    /// 生产代码没有等价路径（`set_promotion_risk_measured` 是 `cfg(test)`），
    /// 因此生产的风险维度恒为 `Unmeasured` ⇒ promotion 一律被 gate 拒绝。
    pub(crate) fn set_l2_promotion_calibration_measured(
        &mut self,
        profile: ai::PromotionRiskProfile,
        budget: ai::PromotionBudget,
        rules: Vec<ai::DisambiguationRule>,
    ) {
        self.set_l2_promotion_calibration(profile, budget, rules);
        self.set_promotion_risk_measured();
    }
}

#[cfg(test)]
mod tests;
