//! Bounded kind=27 input seam and atomic L2 publication. Never reads host documents.
use super::LxHostInner;
use crate::LxStatus;
use crate::ai_host::contracts::{PublicationError, publish_l2};
use crate::ai_wire::l2_overlay::L2OverlayView;
use ai::l2_contract::{
    BoundedLocalCandidate, L2ProviderAssociation, L2ProviderResponse, L2ProviderWord, L2Result,
};
use ai::{
    CandidateId, CandidateItem, CandidateKind, CandidateSnapshot, CompositionRevision,
    ContextRevision, Generation, L2Overlay, L2OverlayAnchor, L2OverlayConfig, L2OverlayHighlight,
    L2RankingInput,
};
use format::ai_contract::digest;

#[derive(Clone)]
pub(crate) struct L2Input {
    pub(crate) input: L2RankingInput,
    frame_generation: u64,
    deadline_ms: u64,
}

impl LxHostInner {
    /// 唯一生产入口：Rust debounce 到期后取本地快照，不消费旧 Rank/Continuation。
    pub(crate) fn start_cloud_l2(
        &mut self,
        id: ai::TrackBCIdentity,
        now_ms: u64,
    ) -> Result<Vec<ai::SchedulerEffect>, LxStatus> {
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
        let context = if config.continuation_enabled {
            self.ai.runtime.l2_request_context()
        } else {
            None
        };
        let mode = if config.continuation_enabled && context.is_some() {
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
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: local.scheme,
            normalized_pinyin,
            selected_prefix,
            remaining_key_digest: local.normalized_key_digest,
            association_mode: mode,
            context,
            l1_preview: Vec::new(),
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
        Ok(self.ai.runtime.dispatch_l2_ready(now_ms, input, privacy))
    }

    pub(crate) fn invalidate_l2(&mut self) {
        if let Some(view) = self.l2_overlay.take() {
            let _ = self
                .engine
                .discard_l2_candidates(&view.result.request.registration_stamp());
        }
        self.l2_input = None;
        let _ = self.ai.runtime.cancel_l2();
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
        if all.len() > ai::MAX_CANDIDATE_ITEMS {
            return Err(LxStatus::StaleResult);
        }
        let mut items = Vec::with_capacity(all.len());
        for (i, c) in all.iter().enumerate() {
            let kind = match c.kind {
                engine::CandidateKind::Sentence => CandidateKind::Sentence,
                engine::CandidateKind::Word => CandidateKind::Word,
                engine::CandidateKind::Char => CandidateKind::Char,
                engine::CandidateKind::Raw => CandidateKind::Raw,
                engine::CandidateKind::Completion => CandidateKind::Completion,
            };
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

    /// Normalized pinyin/context come ONLY from the existing bounded dispatch payload.
    /// Engine-owned stamp fields and the bounded L1 preview are authored locally.
    /// The preview includes only full-span non-raw candidates: partial/raw/completion
    /// readings cannot be inferred from the provider's whole remaining-key pinyin.
    pub(crate) fn bind_l2_dispatch(
        &mut self,
        envelope: crate::ai_wire::L2DispatchEnvelope,
    ) -> Result<L2RankingInput, LxStatus> {
        let snapshot = self.l2_snapshot()?;
        let local = self.engine.l2_registration_stamp();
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
            .filter_map(|candidate| {
                let span = format::ai_contract::ByteSpan {
                    start: local.remaining_key_span.start,
                    end: local
                        .remaining_key_span
                        .start
                        .checked_add(u64::from(candidate.key_span()))?,
                };
                if span != local.remaining_key_span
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
                    normalized_syllables: syllables.clone(),
                    key_span: span,
                    source_digest: digest(&binding),
                };
                preview.validate().ok().map(|()| preview)
            })
            .take(format::constants::L1_PREVIEW_MAX_ITEMS)
            .collect();
        let input = L2RankingInput::new(stamp, payload);
        input.validate().map_err(|_| LxStatus::InvalidArgument)?;
        self.invalidate_l2();
        self.l2_input = Some(L2Input {
            input: input.clone(),
            frame_generation: self.generation,
            deadline_ms: 0,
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
        self.l2_input.as_ref().is_some_and(|p| {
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
        let outcome = self.prepare_l2_publication(result);
        if outcome.is_err() {
            self.invalidate_l2();
        }
        outcome
    }

    fn prepare_l2_publication(&mut self, result: L2Result) -> Result<(), LxStatus> {
        let pending = self.l2_input.clone().ok_or(LxStatus::StaleResult)?;
        let current = pending.input.request();
        let snapshot = self.l2_snapshot()?;
        if pending.frame_generation != self.generation
            || self.window_start != 0
            || self.ai.candidate_revision() != Some(current.l1_revision)
            || self.engine.l2_registration_stamp() != current.registration_stamp()
            || snapshot_digest(&snapshot) != current.l1_candidate_digest
        {
            return Err(LxStatus::StaleResult);
        }
        // The compatibility carrier has no trusted proof-bearing fields. The
        // request identity was checked above; reconstruct candidates and
        // association anchors through the raw validator and Engine prover.
        let raw = L2ProviderResponse {
            words: result
                .replacement_candidates
                .iter()
                .map(|c| L2ProviderWord {
                    text: c.text.clone(),
                    pinyin: c.normalized_syllables.join(" "),
                    evidence: None,
                })
                .collect(),
            associations: result
                .associations
                .iter()
                .map(|a| L2ProviderAssociation {
                    text: a.text.clone(),
                    kind: ai::l2_contract::AssociationKind::Association,
                })
                .collect(),
        };
        let validated = raw
            .validate_locally(
                current,
                current,
                pending.input.payload().context.as_ref(),
                &[],
                |c, s| self.engine.prove_l2_candidate(c, s).ok(),
            )
            .map_err(|_| LxStatus::StaleResult)?;
        let highlight = snapshot
            .candidates()
            .get(self.highlight as usize)
            .map_or(L2OverlayHighlight::None, |c| L2OverlayHighlight::L1(c.id()));
        let overlay = L2Overlay::install(
            &snapshot,
            &validated,
            L2OverlayAnchor::new(current.clone()),
            self.page_size as usize,
            0,
            highlight,
            L2OverlayConfig::new(
                self.ai
                    .runtime
                    .track_b_v2_config()
                    .map_or(2, |c| c.tail_slots) as u8,
            )
            .map_err(|_| LxStatus::InvalidArgument)?,
        )
        .map_err(|_| LxStatus::StaleResult)?;
        if !overlay.has_l2() && !overlay.has_associations() {
            return Err(LxStatus::StaleResult);
        }
        let (candidates, _) = overlay.registration_input();
        let mut publication = validated.as_result().clone();
        publication.replacement_candidates = candidates;
        let identity = self.ai.last_identity();
        let mut prepared = None;
        let mut staged = None;
        publish_l2(
            &mut self.engine,
            &publication,
            current,
            |ids| {
                let view = L2OverlayView::from_installed(
                    &overlay,
                    publication.clone(),
                    ids.to_vec(),
                    pending.frame_generation,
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
        .map_err(|_| LxStatus::StaleResult)?;
        self.l2_overlay = prepared;
        if let Some(staged) = staged {
            self.ai.batch = staged;
        }
        self.l2_input = None;
        Ok(())
    }
}

fn snapshot_digest(snapshot: &CandidateSnapshot) -> [u8; 32] {
    digest(&snapshot.digest().get().to_le_bytes())
}

#[cfg(test)]
mod tests;
