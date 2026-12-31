//! 本地可信目标解析；正常安装/原子发布由 Task4 接入。
use super::mixed_navigation;
use super::{LxFrame, LxHostInner, LxStatus};
use crate::abi::LxViewRequest;
use ai::SelectionRecordV2;
use ai::TrackBCEventPayload;
use engine::correction::CorrectionToken;

// Task4 才构造生产映射；Task3 通过模块内 helper 验证真实两类目标。
#[cfg_attr(not(test), allow(dead_code))]
#[derive(Clone, Copy)]
pub(super) enum TrustedTargetKind {
    L1(u32),
    Correction(CorrectionToken),
}

#[derive(Clone, Copy)]
pub(super) struct TrustedTarget {
    pub(super) identity: ai::TrackBCIdentity,
    pub(super) display_revision: u64,
    pub(super) geometry_revision: u64,
    pub(super) stable_id: u64,
    pub(super) target: TrustedTargetKind,
    personal_token: Option<u64>,
}

/// 已完成全部分配/真实 token 解析的 owned 视图；commit 只移动，不再构造目标。
pub(crate) struct PreparedV2View {
    bases: Vec<u32>,
    l1: Vec<engine::Candidate>,
    mixed: Vec<engine::Candidate>,
    targets: Vec<TrustedTarget>,
}

impl PreparedV2View {
    pub(crate) fn new(
        id: ai::TrackBCIdentity,
        order: &ai::DisplayOrderV2,
        bases: Vec<u32>,
        l1: Vec<engine::Candidate>,
        tokens: &[CorrectionToken],
        remaining_key_span: u16,
    ) -> Result<Self, LxStatus> {
        let mixed = order
            .candidates
            .iter()
            .map(|item| match item.target {
                ai::DisplayTarget::L1 { base_index } => bases
                    .iter()
                    .position(|base| *base == base_index)
                    .and_then(|index| l1.get(index).cloned())
                    .ok_or(LxStatus::Internal),
                ai::DisplayTarget::Correction { .. } => Ok(engine::Candidate {
                    text: engine::TextRef::Owned(item.text.clone()),
                    key_span: remaining_key_span,
                    kind: engine::CandidateKind::Word,
                }),
            })
            .collect::<Result<Vec<_>, LxStatus>>()?;
        let targets = order
            .candidates
            .iter()
            .map(|item| {
                let target = match item.target {
                    ai::DisplayTarget::L1 { base_index } => TrustedTargetKind::L1(base_index),
                    ai::DisplayTarget::Correction { token } => TrustedTargetKind::Correction(
                        tokens
                            .iter()
                            .copied()
                            .find(|t| t.id() == token)
                            .ok_or(LxStatus::Internal)?,
                    ),
                };
                Ok(TrustedTarget {
                    identity: id,
                    display_revision: order.display_revision,
                    geometry_revision: order.geometry_revision,
                    stable_id: item.stable_id,
                    target,
                    personal_token: match item.target {
                        ai::DisplayTarget::L1 { base_index } => bases
                            .iter()
                            .position(|base| *base == base_index)
                            .and_then(|index| l1.get(index))
                            .and_then(|candidate| match candidate.kind {
                                engine::CandidateKind::PersonalExpression { token_id } => {
                                    Some(token_id)
                                }
                                _ => None,
                            }),
                        _ => None,
                    },
                })
            })
            .collect::<Result<Vec<_>, LxStatus>>()?;
        Ok(Self {
            bases,
            l1,
            mixed,
            targets,
        })
    }
}

impl LxHostInner {
    /// Task36：stage pending authorization only after full mixed range validation.
    pub(crate) fn mixed_pending_for_view(
        &self,
        req: &LxViewRequest,
    ) -> Result<Option<mixed_navigation::PendingNavigation>, LxStatus> {
        if !self.mixed_v2_active {
            return Ok(None);
        }
        let target = self
            .trusted_targets
            .get(req.highlight as usize)
            .ok_or(LxStatus::StaleResult)?;
        if target.identity.frame_generation != self.generation
            || Some(target.identity.candidate_revision) != self.ai.candidate_revision()
        {
            return Err(LxStatus::StaleResult);
        }
        Ok(Some(mixed_navigation::PendingNavigation::new(
            target.identity,
            target.display_revision,
            target.geometry_revision,
            target.stable_id,
            req.start,
            req.highlight,
            self.generation,
        )))
    }

    pub(crate) fn validate_mixed_navigation(
        &self,
        event: &ai::TrackBCEvent,
    ) -> Result<ai::TrackBCIdentity, LxStatus> {
        let pending = self
            .pending_navigation
            .as_ref()
            .ok_or(LxStatus::StaleResult)?;
        if !self.mixed_v2_active
            || self.generation != pending.frame_generation
            || self.window_start != pending.window_start
            || self.highlight != pending.highlight
            || self.ai.published_v2() != Some(pending.identity)
            || self.ai.candidate_revision() != Some(pending.identity.candidate_revision)
        {
            return Err(LxStatus::StaleResult);
        }
        // display/geometry revisions must still match the current installed mixed
        // publication; a re-install revokes the previous table and pending would otherwise
        // be silently honored against a different order.
        let Some(current) = self.trusted_targets.first() else {
            return Err(LxStatus::StaleResult);
        };
        if current.display_revision != pending.display_revision
            || current.geometry_revision != pending.geometry_revision
        {
            return Err(LxStatus::StaleResult);
        }
        let TrackBCEventPayload::UserNavigate {
            display_index,
            stable_id: Some(stable_id),
            ..
        } = event.payload
        else {
            return Err(LxStatus::StaleResult);
        };
        if display_index != pending.highlight || stable_id != pending.stable_id {
            return Err(LxStatus::StaleResult);
        }
        let mut next = pending.identity;
        next.generation = next
            .generation
            .checked_add(1)
            .ok_or(LxStatus::StaleResult)?;
        next.input_epoch = next
            .input_epoch
            .checked_add(1)
            .ok_or(LxStatus::StaleResult)?;
        next.frame_generation = self.generation;
        // UserNavigate 是 idle 生命周期事件：已安装 publication identity 仍由
        // host 保存，runtime 不接收 request/cohort/transaction/nonce 字段。
        let mut event_identity = next;
        event_identity.request_id = 0;
        event_identity.cohort_id = 0;
        event_identity.transaction_id = 0;
        event_identity.apply_nonce = 0;
        if event.identity != event_identity
            || !self.ai.runtime.accepts_track_bc_event(event, event.now_ms)
        {
            return Err(LxStatus::StaleResult);
        }
        Ok(next)
    }

    pub(crate) fn complete_mixed_navigation(&mut self, next: ai::TrackBCIdentity) {
        for target in &mut self.trusted_targets {
            target.identity = next;
        }
        self.pending_navigation = None;
    }

    pub(crate) fn prepare_keyboard_correction(
        &self,
        proposal: &ai::KeyboardCorrectionProposal,
    ) -> Result<engine::correction::PreparedCorrection, engine::correction::CorrectionError> {
        use engine::correction::{CorrectionError, CorrectionProposal, KeyboardEdit};
        proposal
            .validate_shape()
            .map_err(|_| CorrectionError::Capacity)?;
        proposal.validate().map_err(|_| CorrectionError::Edit)?;
        let edits = proposal
            .edits
            .iter()
            .map(|edit| {
                Ok(KeyboardEdit {
                    at: u16::try_from(edit.at).map_err(|_| CorrectionError::Capacity)?,
                    from: edit
                        .from
                        .map(u8::try_from)
                        .transpose()
                        .map_err(|_| CorrectionError::Capacity)?,
                    to: edit
                        .to
                        .map(u8::try_from)
                        .transpose()
                        .map_err(|_| CorrectionError::Capacity)?,
                })
            })
            .collect::<Result<Vec<_>, CorrectionError>>()?;
        self.engine.prepare_correction(&CorrectionProposal {
            original_keys: proposal.original_keys.clone(),
            corrected_keys: proposal.corrected_keys.clone(),
            text: proposal.text.clone(),
            syllables: proposal.syllables.clone(),
            edits,
        })
    }

    /// 不从 wire 的 token 数字重建对象；只消费 Rust 持有的真实 Engine 凭据。
    pub(crate) fn select_trusted_with_intent(
        &mut self,
        selection: SelectionRecordV2,
        intent: engine::SelectionIntent,
    ) -> Result<*const LxFrame, LxStatus> {
        let target = self
            .trusted_targets
            .iter()
            .find(|target| {
                target.identity == selection.identity
                    && target.identity.frame_generation == self.generation
                    && Some(target.identity.candidate_revision) == self.ai.candidate_revision()
                    && target.display_revision == selection.display_revision
                    && target.geometry_revision == selection.geometry_revision
                    && target.stable_id == selection.stable_id
            })
            .copied()
            .ok_or(LxStatus::StaleResult)?;
        match target.target {
            TrustedTargetKind::L1(base) => {
                // Keep the published local identity across the generation/index boundary.
                // A field or learner epoch change can revoke it without changing its text.
                if let Some(token) = target.personal_token {
                    let current = self.engine.candidates(base as usize, 1);
                    if !current.first().is_some_and(|candidate| {
                        matches!(candidate.kind,
                        engine::CandidateKind::PersonalExpression { token_id } if token_id == token)
                    }) {
                        return Err(LxStatus::StaleResult);
                    }
                }
                self.handle_key_with_intent(engine::KeyEvent::Select(base), false, intent)
                    .map(|(frame, _)| frame)
            }
            TrustedTargetKind::Correction(token) => {
                self.invalidate_candidates();
                self.generation = self.generation.wrapping_add(1);
                let frame = self.engine.select_correction_with_intent(token, intent);
                self.preedit.clone_from(&frame.preedit);
                self.truncated = frame.truncated;
                self.window_start = 0;
                self.highlight = 0;
                if self.engine.keys().is_empty() {
                    self.view_limit = 0;
                }
                self.publish_frame(&frame, self.window_limit())
            }
        }
    }

    /// wake 的键入证据只能取自当前 Engine 与其 committed preedit。
    pub(crate) fn keyboard_witness(&self) -> ai::KeyboardWitness {
        ai::KeyboardWitness {
            original_keys: self.engine.keys().to_vec(),
            selected_prefix: self
                .preedit
                .iter()
                .filter(|s| s.kind == engine::PreeditKind::Committed)
                .map(|s| s.text.as_str())
                .collect(),
            scheme: u32::from(self.engine.config().scheme.protocol_key() != "quanpin"),
        }
    }

    /// 先克隆完整 L1 表，失败不改缓存；V2 mixed view 与旧 Track A 表分开。
    pub(crate) fn prepare_v2_l1(&self, bases: &[u32]) -> Option<Vec<engine::Candidate>> {
        if self.is_wubi86() || self.display_to_base.is_some() {
            return None;
        }
        let all = self.cached_candidate_snapshot.as_ref()?;
        if all.len() != bases.len() {
            return None;
        }
        bases
            .iter()
            .map(|b| all.get(*b as usize).cloned())
            .collect()
    }

    /// Engine 在整个批次新鲜且有容量时才签发真实令牌，wire 数字不能走此入口。
    #[cfg(test)]
    pub(crate) fn install_v2_tokens(
        &mut self,
        prepared: Vec<engine::correction::PreparedCorrection>,
    ) -> Result<Vec<CorrectionToken>, LxStatus> {
        self.engine
            .install_corrections(prepared)
            .map_err(|_| LxStatus::StaleResult)
    }

    /// runtime 与 Engine 的借用横跨闭包；编码/容量/目标分配失败时均不登记 token。
    pub(crate) fn register_v2_install<T>(
        &mut self,
        id: ai::TrackBCIdentity,
        install: &ai::OrderInstallV2,
        now: u64,
        prepared: Vec<engine::correction::PreparedCorrection>,
        prepare: impl FnOnce(&mut engine::engine::CorrectionInstall<'_>) -> Result<T, LxStatus>,
    ) -> Result<T, LxStatus> {
        let engine = &mut self.engine;
        self.ai
            .runtime
            .with_track_b_v2_install(id, install, now, || {
                let mut transaction = engine
                    .stage_corrections(prepared)
                    .map_err(|_| LxStatus::StaleResult)?;
                let output = prepare(&mut transaction)?;
                transaction.commit();
                Ok(output)
            })
            .ok_or(LxStatus::StaleResult)?
    }

    /// 所有可失败核验及 batch 编码完成后，只移动 owned 视图与真实可信凭据。
    pub(crate) fn commit_v2_view(&mut self, view: PreparedV2View) {
        let mixed = view
            .targets
            .iter()
            .any(|target| matches!(target.target, TrustedTargetKind::Correction(_)));
        self.cached_candidate_snapshot = Some(if mixed { view.mixed } else { view.l1 });
        self.display_to_base = if mixed { None } else { Some(view.bases) };
        self.mixed_v2_active = mixed;
        self.trusted_targets = view.targets;
        self.slicestore.clear();
        self.pending_navigation = None;
        self.window_start = 0;
        self.highlight = 0;
        self.view_limit = super::EXACT_VIEW_LIMIT;
    }

    /// 生命周期撤销必须同时移除 V2 的可信选择表。
    pub(crate) fn revoke_v2_view(&mut self) {
        self.ai.invalidate_v2_preview();
        self.trusted_targets.clear();
        self.discard_installed_order();
    }

    /// 仅供模块单测装入本地目标；没有公开注册/文本注入 API。
    #[cfg(test)]
    fn install_trusted_for_test(
        &mut self,
        selection: SelectionRecordV2,
        target: TrustedTargetKind,
    ) {
        self.trusted_targets.push(TrustedTarget {
            identity: selection.identity,
            display_revision: selection.display_revision,
            geometry_revision: selection.geometry_revision,
            stable_id: selection.stable_id,
            target,
            personal_token: match target {
                TrustedTargetKind::L1(base) => self
                    .engine
                    .candidates(base as usize, 1)
                    .first()
                    .and_then(|candidate| match candidate.kind {
                        engine::CandidateKind::PersonalExpression { token_id } => Some(token_id),
                        _ => None,
                    }),
                _ => None,
            },
        });
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod personal_expression_tests {
    use super::*;
    use crate::abi::LxBytes;
    use crate::ai_abi::{LxAiEvent, LxAiIdentity, lx_host_select_candidate_v2};
    use crate::host::{LxHost, lx_host_destroy};

    #[test]
    fn published_personal_selection_rejects_field_change_at_unchanged_host_generation() {
        for changed_field in [false, true] {
            let directory = tempfile::tempdir().unwrap();
            std::fs::write(
                directory.path().join("expressions-v1.tsv"),
                "# learning v1 tick=1\nhao hao\t好好\t1\t1\n",
            )
            .unwrap();
            let (host, _) = tests::setup();
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.engine = engine::Engine::new(
                engine::Base::from_dictionary(
                    dict::Dictionary::parse_tsv("号\thao\t100\n").unwrap(),
                ),
                engine::EngineConfig::default(),
            )
            .with_learner(Box::new(learning::FileLearner::open(
                directory.path(),
                learning::LearnerConfig::default(),
            )));
            for byte in b"haohao" {
                inner
                    .handle_key(engine::KeyEvent::Char(*byte), false)
                    .unwrap();
            }
            inner.ensure_candidates().unwrap();
            let base = inner
                .engine
                .candidates(0, 100)
                .iter()
                .position(|candidate| {
                    matches!(
                        candidate.kind,
                        engine::CandidateKind::PersonalExpression { .. }
                    )
                })
                .unwrap() as u32;
            let identity = LxAiIdentity {
                session_id: 1,
                generation: 1,
                request_id: 1,
                cohort_id: 1,
                client_token: 1,
                activation_token: 1,
                input_epoch: 1,
                composition_revision: 1,
                context_revision: 1,
                candidate_revision: inner.ai.candidate_revision().unwrap(),
                publication_revision: 7,
                anchor_revision: 1,
                frame_generation: inner.generation,
                transaction_id: 0,
                apply_nonce: 0,
            };
            inner.ai.set_last_identity(identity);
            let selection = SelectionRecordV2 {
                identity: crate::ai_host::from_lx_identity(identity),
                display_revision: 7,
                geometry_revision: 9,
                stable_id: 1001,
            };
            inner.install_trusted_for_test(selection, TrustedTargetKind::L1(base));
            let generation = inner.generation;
            if changed_field {
                // The production context/field lifecycle invalidates Engine identities even
                // when the same keys and candidate text remain on the host frame.
                inner.invalidate_l2();
                inner.advance_l2_context_revision(inner.l2_context_revision() + 1);
            }
            assert_eq!(inner.generation, generation);
            let payload = crate::ai_wire::encode_selection_v2(&selection).unwrap();
            let event = LxAiEvent {
                size: size_of::<LxAiEvent>() as u32,
                version: 1,
                identity,
                kind: 24,
                flags: 0,
                now_ms: 0,
                payload: LxBytes {
                    ptr: payload.as_ptr(),
                    len: payload.len() as u32,
                    _pad: 0,
                },
                reserved0: 0,
                reserved1: 0,
            };
            let mut output = unsafe { *inner.publish_frame(&inner.engine.frame(), 9).unwrap() };
            let status = unsafe { lx_host_select_candidate_v2(host, &event, &mut output) };
            assert_eq!(
                status,
                if changed_field {
                    LxStatus::StaleResult
                } else {
                    LxStatus::Ok
                }
            );
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            if changed_field {
                assert_eq!(inner.engine.keys(), b"haohao");
                assert_eq!(inner.engine.learning_statistics().tick, 1);
                assert_eq!(inner.generation, generation);
            } else {
                assert_eq!(
                    unsafe {
                        core::slice::from_raw_parts(output.commit.ptr, output.commit.len as usize)
                    },
                    "好好".as_bytes()
                );
                assert_eq!(inner.engine.learning_statistics().tick, 2);
            }
            unsafe { lx_host_destroy(host.cast::<LxHost>()) };
        }
    }
}
