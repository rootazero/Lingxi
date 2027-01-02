#![allow(clippy::unwrap_used, clippy::expect_used)]
mod routing;
mod strict_reading;
use super::super::*;
use crate::abi::{LX_HOST_CONFIG_VERSION, LxBytes, LxHostConfig};
use crate::ai_abi::{LxAiBatch, LxAiIdentity, LxAiResult, lx_host_ai_deliver};
use crate::ai_wire::local_context_score::{
    LocalCandidateScore, LocalContextScoreResult, encode_local_context_score,
};
use ai::{L2ConfigV2, L2ProviderMode, ModelIdentity, TrackBCEvent, TrackBCEventPayload};
use core::{mem::size_of, ptr};
use format::ai_contract::digest;

const MODEL: &str = "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f";
const MODEL_DIGEST: [u8; 32] = [
    0x82, 0x7d, 0x9e, 0xca, 0xe4, 0xfd, 0xfb, 0x8a, 0xc0, 0x6d, 0x15, 0xfb, 0xce, 0xf8, 0x27, 0x70,
    0x5a, 0x55, 0xf7, 0x2e, 0xa5, 0xe3, 0x9c, 0x96, 0xf8, 0x05, 0xf2, 0xf1, 0x35, 0x0e, 0xe5, 0x8f,
];

struct Fixture {
    host: *mut LxHost,
    _dir: tempfile::TempDir,
}
impl Fixture {
    fn new() -> Self {
        Self::with_votes(0)
    }
    fn with_votes(votes: usize) -> Self {
        Self::with_dictionary(votes, "hao", engine::testkit::SAMPLE_TSV)
    }
    fn with_dictionary(votes: usize, keys: &str, dictionary: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.tsv");
        std::fs::write(&path, dictionary).unwrap();
        let learn_dir = dir.path().join("learning");
        std::fs::create_dir(&learn_dir).unwrap();
        let cfg = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(path.to_str().unwrap().as_bytes()),
            learn_dir: bytes(learn_dir.to_str().unwrap().as_bytes()),
            page_size: 5,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: 64,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: bytes(&[]),
            emoji_path: bytes(&[]),
            english_candidates_enabled: 0,
            emoji_candidates_enabled: 0,
        };
        let mut host = Self {
            host: unsafe { create_impl(&cfg).unwrap() },
            _dir: dir,
        };
        for _ in 0..votes {
            for key in keys.as_bytes() {
                host.inner().engine.handle(engine::KeyEvent::Char(*key));
            }
            host.inner().engine.handle_with_selection_intent(
                engine::KeyEvent::Select(0),
                engine::SelectionIntent::Explicit,
            );
        }
        host.inner().engine.reset();
        for key in keys.as_bytes() {
            host.inner().engine.handle(engine::KeyEvent::Char(*key));
        }
        host.candidates(&[
            ("好", 3, engine::CandidateKind::Char),
            ("raw", 3, engine::CandidateKind::Raw),
            ("号", 3, engine::CandidateKind::Char),
            ("豪", 3, engine::CandidateKind::Char),
        ]);
        let inner = host.inner();
        let mut id = inner.ai.last_identity();
        id.session_id = 1;
        id.client_token = 3;
        id.activation_token = 1;
        id.input_epoch = 1;
        id.generation = inner.engine.l2_registration_stamp().generation;
        inner.ai.set_last_identity(id);
        let identity = track_id(id);
        event(
            inner,
            identity,
            TrackBCEventPayload::Activate {
                activation_token: 1,
                client_token: 3,
                session_id: 1,
            },
        );
        inner.ai.runtime.process_track_b_v2(
            identity,
            ai::TrackBEventV2::ConfigChanged(config()),
            0,
        );
        event(
            inner,
            identity,
            TrackBCEventPayload::L1Commit {
                kind: ai::CommitKind::OwnCommit,
                outcome: ai::CommitOutcome::Success,
                segment_id: 1,
                proof: Some(ai::CommitProof {
                    segment_id: 1,
                    source: ai::ProofSource::OwnCommit,
                    range: ai::Utf16Span {
                        location: 0,
                        length: 1,
                    },
                    original: "好".into(),
                    expected_replacement_range: ai::Utf16Span {
                        location: 0,
                        length: 1,
                    },
                }),
            },
        );
        event(
            inner,
            ai::TrackBCIdentity {
                context_revision: 1,
                ..identity
            },
            TrackBCEventPayload::ContextChanged {
                context_revision: 1,
                context: ai::ContextRecord {
                    segments: vec![ai::TrackBCContextSegment {
                        segment_id: 1,
                        text: "已确认，好。".into(),
                    }],
                },
            },
        );
        inner.local_context_profile_approved = Some(true);
        let generation = inner.generation;
        inner.set_first_row_count(generation, 3).unwrap();
        host
    }
    fn inner(&mut self) -> &mut LxHostInner {
        unsafe { &mut *self.host.cast::<LxHostInner>() }
    }
    fn candidates(&mut self, rows: &[(&str, u16, engine::CandidateKind)]) {
        self.inner().override_candidates_for_test(
            rows.iter()
                .map(|(text, span, kind)| engine::Candidate {
                    text: engine::TextRef::Owned((*text).into()),
                    key_span: *span,
                    kind: *kind,
                })
                .collect(),
        );
        self.inner().ensure_candidates().unwrap();
        let generation = self.inner().generation;
        self.inner()
            .set_first_row_count(generation, rows.len().min(3) as u32)
            .unwrap();
    }
    fn request(&mut self) -> LocalContextScoreResult {
        self.request_with_payload().1
    }
    /// The request payload carries the windowed context, so an offline replay can be compared
    /// against the exact bytes the provider was asked to score.
    fn request_with_payload(&mut self) -> (ai::L2RankingInput, LocalContextScoreResult) {
        let id = track_id(self.inner().ai.last_identity());
        let effects = self.inner().start_cloud_l2(id, 200).unwrap();
        let (input, deadline_ms, privacy) = effects
            .into_iter()
            .find_map(|e| match e {
                ai::SchedulerEffect::L2Request {
                    payload,
                    deadline_ms,
                    privacy,
                    ..
                } => Some((payload, deadline_ms, privacy)),
                _ => None,
            })
            .expect("local scheduler issued");
        self.inner().record_l2_request(&input, deadline_ms);
        self.inner().record_local_context_request(privacy);
        // The digest the provider must answer with is the digest of the frozen window the
        // production path handed to it, so the replay compares the very same bytes.
        let context_digest = self
            .inner()
            .l2_input
            .as_ref()
            .and_then(|input| input.local_context.as_ref())
            .map(|pending| pending.context_digest)
            .unwrap_or_else(|| digest(b""));
        let scores = LocalContextScoreResult {
            request: input.request().clone(),
            model_digest: MODEL_DIGEST,
            policy_version: 1,
            context_digest,
            scores: input
                .payload()
                .l1_preview
                .iter()
                .enumerate()
                .map(|(i, c)| LocalCandidateScore {
                    source_digest: c.source_digest,
                    with_context: if i == 1 { -1.0 } else { -5.0 },
                    without_context: -2.0,
                })
                .collect(),
        };
        (input, scores)
    }
    fn deliver(&mut self, scores: &LocalContextScoreResult) -> (LxStatus, *const LxAiBatch) {
        let payload = encode_local_context_score(scores).unwrap();
        self.deliver_bytes(scores, &payload, 6, 210)
    }
    fn deliver_bytes(
        &mut self,
        scores: &LocalContextScoreResult,
        payload: &[u8],
        kind: u32,
        now: u64,
    ) -> (LxStatus, *const LxAiBatch) {
        let mut identity = self.inner().ai.last_identity();
        identity.request_id = scores.request.request_id;
        self.deliver_identity(payload, kind, now, identity)
    }
    fn deliver_identity(
        &mut self,
        payload: &[u8],
        kind: u32,
        now: u64,
        identity: LxAiIdentity,
    ) -> (LxStatus, *const LxAiBatch) {
        let result = LxAiResult {
            size: size_of::<LxAiResult>() as u32,
            version: 1,
            identity,
            status: 0,
            kind,
            error_code: 0,
            payload: bytes(payload),
            proof: bytes(&[]),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        let status = unsafe { lx_host_ai_deliver(self.host, &result, now, &mut batch) };
        (status, batch)
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        unsafe { drop(Box::from_raw(self.host.cast::<LxHostInner>())) };
    }
}
fn bytes(b: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if b.is_empty() {
            ptr::null()
        } else {
            b.as_ptr()
        },
        len: b.len() as u32,
        _pad: 0,
    }
}
fn config() -> L2ConfigV2 {
    L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 1,
        consent_revision: 1,
        cloud_ready: false,
        local_model_identity: Some(ModelIdentity {
            provider_revision: "onnxruntime-1.24.2-cpu-3ba85bd".into(),
            model_revision: MODEL.into(),
            prompt_revision: "local-context-v1".into(),
        }),
    }
}
fn track_id(id: LxAiIdentity) -> ai::TrackBCIdentity {
    ai::TrackBCIdentity {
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
fn event(inner: &mut LxHostInner, identity: ai::TrackBCIdentity, payload: TrackBCEventPayload) {
    let event = TrackBCEvent {
        identity,
        now_ms: 0,
        flags: 0,
        payload,
    };
    event.validate().unwrap();
    inner.ai.runtime.process_track_bc(event, 0);
}

#[test]
fn approved_local_scores_stage_full_l1_index_and_stably_apply_without_tokens() {
    let mut f = Fixture::new();
    let scores = f.request();
    let (status, batch) = f.deliver(&scores);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(unsafe { (*batch).effect_count }, 1);
    assert_eq!(
        unsafe { (*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>()).kind },
        28
    );
    let inner = f.inner();
    let ready = inner.l2_promotion_readiness(inner.generation).unwrap();
    assert_ne!(
        ready.flags & crate::ai_wire::l2_promotion_wire::FLAG_PENDING,
        0
    );
    assert_eq!(ready.rejection, 0);
    assert_eq!(
        ready.target,
        Some(l2_promotion::SlotTarget::L1 { base_index: 2 })
    );
    inner
        .apply_l2_promotion(inner.generation, ready.display_revision, ready.stable_id)
        .unwrap();
    let projection = inner.l2_promotion_snapshot(inner.generation).unwrap();
    assert!(projection.slots[2].ai_promoted);
    assert_eq!(
        projection
            .slots
            .iter()
            .map(|s| s.target)
            .collect::<Vec<_>>(),
        vec![
            l2_promotion::SlotTarget::L1 { base_index: 0 },
            l2_promotion::SlotTarget::L1 { base_index: 1 },
            l2_promotion::SlotTarget::L1 { base_index: 2 },
            l2_promotion::SlotTarget::L1 { base_index: 3 },
        ]
    );
    assert!(inner.overlay_token_ids().is_empty());
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
}

#[test]
fn accurate_none_consumes_request_and_emits_empty_terminal_ack() {
    let mut f = Fixture::new();
    let mut scores = f.request();
    scores.scores[0].with_context = 0.0;
    let (status, batch) = f.deliver(&scores);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(unsafe { (*batch).effect_count }, 1);
    assert!(f.inner().l2_input.is_none());
    assert!(!f.inner().promotion_pending());
    assert!(f.inner().overlay_token_ids().is_empty());
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
}

#[test]
fn every_full_native_identity_field_is_bound() {
    let mutations: [fn(&mut LxAiIdentity); 15] = [
        |i| i.session_id += 1,
        |i| i.generation += 1,
        |i| i.request_id += 1,
        |i| i.cohort_id += 1,
        |i| i.client_token += 1,
        |i| i.activation_token += 1,
        |i| i.input_epoch += 1,
        |i| i.composition_revision += 1,
        |i| i.context_revision += 1,
        |i| i.candidate_revision += 1,
        |i| i.publication_revision += 1,
        |i| i.anchor_revision += 1,
        |i| i.frame_generation += 1,
        |i| i.transaction_id += 1,
        |i| i.apply_nonce += 1,
    ];
    for (index, mutate) in mutations.iter().enumerate() {
        let mut f = Fixture::new();
        let scores = f.request();
        let payload = encode_local_context_score(&scores).unwrap();
        let mut identity = f.inner().ai.last_identity();
        identity.request_id = scores.request.request_id;
        mutate(&mut identity);
        assert_eq!(
            f.deliver_identity(&payload, 6, 210, identity).0,
            LxStatus::StaleResult,
            "field {index}"
        );
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn every_request_stamp_binding_is_required() {
    use ai::l2_contract::L2RequestStamp;
    let mutations: [fn(&mut L2RequestStamp); 20] = [
        |s| s.request_id += 1,
        |s| s.session_id += 1,
        |s| s.activation_id += 1,
        |s| s.generation += 1,
        |s| s.config_revision += 1,
        |s| s.privacy_revision += 1,
        |s| s.composition_revision += 1,
        |s| s.raw_key_digest[0] ^= 1,
        |s| s.normalized_key_digest[0] ^= 1,
        |s| s.remaining_key_span.end += 1,
        |s| s.selected_prefix_digest[0] ^= 1,
        |s| s.l1_revision += 1,
        |s| s.l1_candidate_digest[0] ^= 1,
        |s| s.engine_instance += 1,
        |s| s.dictionary_epoch += 1,
        |s| s.scheme = "xiaohe".into(),
        |s| s.context_revision += 1,
        |s| s.context_digest[0] ^= 1,
        |s| s.remaining_key_span.start += 1,
        |s| s.association_mode = ai::l2_contract::AssociationMode::DisabledWithoutContext,
    ];
    for (index, mutate) in mutations.iter().enumerate() {
        let mut f = Fixture::new();
        let mut scores = f.request();
        mutate(&mut scores.request);
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult, "stamp {index}");
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn incomplete_reordered_or_unknown_score_sources_are_rejected() {
    for mutation in 0..4 {
        let mut f = Fixture::new();
        let mut scores = f.request();
        match mutation {
            0 => {
                scores.scores.pop();
            }
            1 => scores.scores.swap(0, 1),
            2 => scores.scores[1].source_digest[0] ^= 1,
            _ => scores.context_digest[0] ^= 1,
        }
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn unknown_numeric_model_or_policy_is_rejected() {
    for model in [false, true] {
        let mut f = Fixture::new();
        let mut scores = f.request();
        if model {
            scores.model_digest[0] ^= 1;
        } else {
            scores.policy_version = 2;
        }
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn native_and_inner_kinds_must_agree_and_fm_cannot_supply_scores() {
    for (outer, inner) in [(5u32, 6u32), (6, 5)] {
        let mut f = Fixture::new();
        let scores = f.request();
        let mut payload = encode_local_context_score(&scores).unwrap();
        payload[4..8].copy_from_slice(&inner.to_le_bytes());
        assert_eq!(
            f.deliver_bytes(&scores, &payload, outer, 210).0,
            LxStatus::InvalidArgument
        );
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn changed_current_config_or_model_registration_refuses_scores() {
    let mutations: [fn(&mut L2ConfigV2); 8] = [
        |c| c.config_revision += 1,
        |c| c.consent_revision += 1,
        |c| c.capability_revision += 1,
        |c| c.ai_enabled = false,
        |c| c.local_model_identity = None,
        |c| {
            c.local_model_identity.as_mut().unwrap().provider_revision = "onnxruntime-1.24.2".into()
        },
        |c| c.local_model_identity.as_mut().unwrap().model_revision = "unknown".into(),
        |c| c.local_model_identity.as_mut().unwrap().prompt_revision = "local-context-v2".into(),
    ];
    for mutate in mutations {
        let mut f = Fixture::new();
        let scores = f.request();
        let id = track_id(f.inner().ai.last_identity());
        let mut config = config();
        mutate(&mut config);
        f.inner()
            .ai
            .runtime
            .process_track_b_v2(id, ai::TrackBEventV2::ConfigChanged(config), 210);
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn cloud_pending_with_the_same_registered_model_has_no_native_authority() {
    let mut f = Fixture::new();
    let id = track_id(f.inner().ai.last_identity());
    let mut config = config();
    config.config_revision = 2;
    config.mode = L2ProviderMode::Cloud;
    config.cloud_ready = true;
    config.cloud_policy = 2;
    f.inner().ai.runtime.update_privacy(ai::PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    });
    f.inner().ai.runtime.process_track_b_v2(
        id,
        ai::TrackBEventV2::ConfigChanged(config.clone()),
        0,
    );
    assert_eq!(f.inner().ai.runtime.track_b_v2_config(), Some(&config));
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
}

#[test]
fn deadline_navigation_unmeasured_row_and_current_privacy_fail_closed() {
    for mutation in 0..5 {
        let mut f = Fixture::new();
        let scores = f.request();
        match mutation {
            0 => {
                f.inner().reported_first_row = None;
            }
            1 => f.inner().freeze_pending_l2(),
            2 => {
                f.inner().ai.runtime.update_privacy(ai::PrivacyContext {
                    allow_cloud: false,
                    secure_input: true,
                    full_access: false,
                });
            }
            3 => {
                f.inner().generation += 1;
            }
            _ => {
                f.inner().engine.handle(engine::KeyEvent::Char(b'a'));
            }
        }
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
    let mut f = Fixture::new();
    let scores = f.request();
    let deadline = f.inner().l2_input.as_ref().unwrap().deadline_ms;
    let payload = encode_local_context_score(&scores).unwrap();
    assert_eq!(
        f.deliver_bytes(&scores, &payload, 6, deadline).0,
        LxStatus::StaleResult
    );
}

#[test]
fn changed_owned_context_is_rejected_even_without_engine_revision_advance() {
    let mut f = Fixture::new();
    let scores = f.request();
    let mut id = track_id(f.inner().ai.last_identity());
    id.context_revision = 2;
    event(
        f.inner(),
        id,
        TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ai::ContextRecord {
                segments: vec![ai::TrackBCContextSegment {
                    segment_id: 2,
                    text: "另一次自产上下文。".into(),
                }],
            },
        },
    );
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
}

#[test]
fn partial_and_wrong_reading_candidates_do_not_enter_native_preview() {
    let mut f = Fixture::new();
    f.candidates(&[
        ("好", 3, engine::CandidateKind::Char),
        ("号", 2, engine::CandidateKind::Char),
        ("你", 3, engine::CandidateKind::Char),
        ("豪", 3, engine::CandidateKind::Char),
        ("浩", 3, engine::CandidateKind::Completion),
    ]);
    let scores = f.request();
    assert_eq!(scores.scores.len(), 2);
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    let inner = f.inner();
    assert_eq!(
        inner
            .l2_promotion_readiness(inner.generation)
            .unwrap()
            .target,
        Some(l2_promotion::SlotTarget::L1 { base_index: 3 })
    );
}

#[test]
fn ineligible_original_first_cannot_be_replaced_by_a_later_valid_item() {
    for (text, span, kind) in [
        ("hao", 3, engine::CandidateKind::Raw),
        ("好", 2, engine::CandidateKind::Char),
        ("你", 3, engine::CandidateKind::Char),
    ] {
        let mut f = Fixture::new();
        f.candidates(&[
            (text, span, kind),
            ("号", 3, engine::CandidateKind::Char),
            ("豪", 3, engine::CandidateKind::Char),
        ]);
        let scores = f.request();
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn explicit_selection_preference_vetoes_a_conflicting_native_winner() {
    let mut f = Fixture::with_votes(2);
    assert!(f.inner().engine.current_selection_preference().is_some());
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    assert!(!f.inner().promotion_pending());
    assert!(f.inner().l2_input.is_none());
}

#[test]
fn staged_native_target_still_uses_navigation_and_deadline_apply_guards() {
    for navigation in [false, true] {
        let mut f = Fixture::new();
        let scores = f.request();
        assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
        let inner = f.inner();
        let ready = inner.l2_promotion_readiness(inner.generation).unwrap();
        if navigation {
            inner.navigation_epoch += 1;
        } else {
            inner.last_event_ms = inner.l2_pending_promotion.as_ref().unwrap().expires_at_ms;
        }
        assert_eq!(
            inner.apply_l2_promotion(inner.generation, ready.display_revision, ready.stable_id),
            Err(LxStatus::StaleResult)
        );
        assert!(!inner.projection_active());
    }
}

#[test]
fn local_window_takes_twelve_eligible_items_not_twelve_raw_baseline_slots() {
    let dictionary = format!(
        "{}皓\thao\t1\n昊\thao\t1\n郝\thao\t1\n蒿\thao\t1\n镐\thao\t1\n嚎\thao\t1\n濠\thao\t1\n蚝\thao\t1\n",
        engine::testkit::SAMPLE_TSV
    );
    let mut f = Fixture::with_dictionary(0, "hao", &dictionary);
    let mut rows = vec![
        ("好", 3, engine::CandidateKind::Char),
        ("你", 3, engine::CandidateKind::Char),
        ("raw", 3, engine::CandidateKind::Raw),
    ];
    rows.extend(
        [
            "号", "豪", "浩", "耗", "皓", "昊", "郝", "蒿", "镐", "嚎", "濠", "蚝",
        ]
        .map(|text| (text, 3, engine::CandidateKind::Char)),
    );
    f.candidates(&rows);
    let scores = f.request();
    let pending = f
        .inner()
        .l2_input
        .as_ref()
        .unwrap()
        .local_context
        .as_ref()
        .unwrap();
    assert_eq!(
        pending
            .preview
            .iter()
            .map(|(index, _)| *index)
            .collect::<Vec<_>>(),
        vec![0, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]
    );
    assert_eq!(scores.scores.len(), 12);
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
}

#[test]
fn model_context_keeps_punctuation_and_last_sixty_four_unicode_scalars() {
    let mut f = Fixture::new();
    let mut id = track_id(f.inner().ai.last_identity());
    id.context_revision = 2;
    event(
        f.inner(),
        id,
        TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ai::ContextRecord {
                segments: vec![ai::TrackBCContextSegment {
                    segment_id: 2,
                    text: format!("{}，😀！", "甲".repeat(70)),
                }],
            },
        },
    );
    let mut scores = f.request();
    let expected = format!("{}，😀！", "甲".repeat(61));
    scores.context_digest = digest(expected.as_bytes());
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
}

#[test]
fn absent_owned_context_cannot_authorize_native_scores() {
    let mut f = Fixture::new();
    let mut id = track_id(f.inner().ai.last_identity());
    id.context_revision = 2;
    event(
        f.inner(),
        id,
        TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ai::ContextRecord {
                segments: Vec::new(),
            },
        },
    );
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
}

#[test]
fn source_revision_change_and_unissued_local_pending_cannot_gain_authority() {
    for unissued in [false, true] {
        let mut f = Fixture::new();
        let scores = f.request();
        if unissued {
            f.inner()
                .l2_input
                .as_mut()
                .unwrap()
                .local_context
                .as_mut()
                .unwrap()
                .identity = None;
        } else {
            f.candidates(&[
                ("好", 3, engine::CandidateKind::Char),
                ("豪", 3, engine::CandidateKind::Char),
            ]);
        }
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
#[ignore = "explicit offline timing output; not IMK performance"]
fn offline_local_validation_and_apply_distribution() {
    let output = std::env::var("LINGXI_LOCAL_CONTEXT_RUST_PERF_OUTPUT").unwrap();
    let mut validation = Vec::new();
    let mut application = Vec::new();
    for _ in 0..200 {
        let mut fixture = Fixture::new();
        let scores = fixture.request();
        let start = std::time::Instant::now();
        assert_eq!(fixture.deliver(&scores).0, LxStatus::Ok);
        validation.push(start.elapsed().as_nanos() as u64);
        let inner = fixture.inner();
        let ready = inner.l2_promotion_readiness(inner.generation).unwrap();
        let start = std::time::Instant::now();
        inner
            .apply_l2_promotion(inner.generation, ready.display_revision, ready.stable_id)
            .unwrap();
        application.push(start.elapsed().as_nanos() as u64);
    }
    std::fs::write(output, serde_json::to_vec(&serde_json::json!({
        "validation_delivery_ns": validation, "application_ns": application,
        "scope": "original toy fixture, real kind6 validation/staging and stable apply; test-only approved profile"
    })).unwrap()).unwrap();
}

#[test]
fn production_profile_defaults_to_admitted_after_sealed_final() {
    let mut f = Fixture::new();
    f.inner().local_context_profile_approved = None;
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    assert!(f.inner().promotion_pending());
}

#[test]
fn production_unapproved_profile_cannot_stage_even_registered_scores() {
    let mut f = Fixture::new();
    f.inner().local_context_profile_approved = Some(false);
    let scores = f.request();
    assert_ne!(f.deliver(&scores).0, LxStatus::Ok);
    assert!(!f.inner().promotion_pending());
}

/// Rebuilds the frozen model window from the request context and the committed prefix, so the
/// production path and the offline replay harness are compared on the same bytes.
fn frozen_window(inner: &mut LxHostInner) -> Option<String> {
    let context = inner.ai.runtime.l2_request_context()?;
    let prefix: String = inner
        .engine
        .frame()
        .preedit
        .iter()
        .filter(|s| s.kind == engine::PreeditKind::Committed)
        .map(|s| s.text.as_str())
        .collect();
    ai::local_context_model_input(&context, &prefix)
}

/// Replaces the owned context under a fresh context revision.
fn set_context(inner: &mut LxHostInner, revision: u64, segments: &[(u64, &str)]) {
    let mut id = track_id(inner.ai.last_identity());
    id.context_revision = revision;
    event(
        inner,
        id,
        TrackBCEventPayload::ContextChanged {
            context_revision: revision,
            context: ai::ContextRecord {
                segments: segments
                    .iter()
                    .map(|(segment_id, text)| ai::TrackBCContextSegment {
                        segment_id: *segment_id,
                        text: (*text).to_string(),
                    })
                    .collect(),
            },
        },
    );
}

/// The last `count` Unicode scalars of `text`, mirroring the model window rule.
fn tail_scalars(text: &str, count: usize) -> String {
    text.chars()
        .rev()
        .take(count)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect()
}

#[test]
fn model_context_replay_matches_request_after_target_or_provider_change() {
    // The frozen window replays byte-for-byte from the request context and the committed prefix.
    let mut f = Fixture::new();
    let (input, scores) = f.request_with_payload();
    let window = frozen_window(f.inner()).expect("context window");
    assert_eq!(window, "已确认，好。");
    assert_eq!(digest(window.as_bytes()), scores.context_digest);
    assert_eq!(
        input.payload().context.as_ref().map(|c| c.segments.len()),
        Some(1)
    );
    assert_eq!(input.payload().selected_prefix, "");
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    assert!(f.inner().promotion_pending());

    // A changed target revokes the old result, and the next request replays the new window.
    let mut f = Fixture::new();
    let scores = f.request();
    set_context(f.inner(), 2, &[(2, "另一次自产上下文。")]);
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
    let (input, scores) = f.request_with_payload();
    assert_eq!(
        frozen_window(f.inner()).as_deref(),
        Some("另一次自产上下文。")
    );
    assert_eq!(
        input.payload().context.as_ref().map(|c| c.segments.len()),
        Some(1)
    );
    assert_eq!(
        digest("另一次自产上下文。".as_bytes()),
        scores.context_digest
    );
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);

    // A changed provider registration revokes the old result as well.
    for mutate in [0_u8, 1_u8] {
        let mut f = Fixture::new();
        let scores = f.request();
        let id = track_id(f.inner().ai.last_identity());
        let mut changed = config();
        if mutate == 0 {
            changed
                .local_model_identity
                .as_mut()
                .unwrap()
                .provider_revision = "onnxruntime-1.25.0-cpu".into();
        } else {
            changed
                .local_model_identity
                .as_mut()
                .unwrap()
                .model_revision = "unknown".into();
        }
        f.inner()
            .ai
            .runtime
            .process_track_b_v2(id, ai::TrackBEventV2::ConfigChanged(changed), 210);
        assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
        assert!(!f.inner().promotion_pending());
    }
}

#[test]
fn model_context_replay_window_respects_segment_and_byte_budget() {
    // Nine segments of 59 bytes each: the request keeps the newest eight within 512 bytes.
    let segments: Vec<(u64, String)> = (1..=9_u64)
        .map(|i| (i, format!("s{i:02}{}", "x".repeat(56))))
        .collect();
    let borrowed: Vec<(u64, &str)> = segments
        .iter()
        .map(|(id, text)| (*id, text.as_str()))
        .collect();
    let mut f = Fixture::new();
    set_context(f.inner(), 2, &borrowed);
    let (input, mut scores) = f.request_with_payload();
    let request_context = input.payload().context.as_ref().expect("windowed context");
    assert_eq!(request_context.segments.len(), 8);
    assert_eq!(request_context.segments[0].text, segments[1].1);
    let joined: String = segments[1..].iter().map(|(_, t)| t.as_str()).collect();
    let expected = tail_scalars(&joined, 64);
    assert_eq!(expected.chars().count(), 64);
    assert_eq!(frozen_window(f.inner()).as_deref(), Some(expected.as_str()));
    scores.context_digest = digest(expected.as_bytes());
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);

    // A single segment above the byte budget leaves the request without any context window.
    let mut f = Fixture::new();
    let oversized = "y".repeat(600);
    set_context(f.inner(), 2, &[(2, oversized.as_str())]);
    let (input, scores) = f.request_with_payload();
    assert!(input.payload().context.is_none());
    assert!(frozen_window(f.inner()).is_none());
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());

    // Without any owned context the provider has no context authority at all.
    let mut f = Fixture::new();
    set_context(f.inner(), 2, &[]);
    let (input, scores) = f.request_with_payload();
    assert!(input.payload().context.is_none());
    assert!(frozen_window(f.inner()).is_none());
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
}

#[test]
fn model_context_rejects_duplicate_ids_over_budget_and_forged_payloads() {
    // Duplicate segment ids never reach the runtime.
    let mut f = Fixture::new();
    let mut raw = f.inner().ai.last_identity();
    raw.context_revision = 2;
    let id = track_id(raw);
    let duplicate = TrackBCEvent {
        identity: id,
        now_ms: 0,
        flags: 0,
        payload: TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ai::ContextRecord {
                segments: vec![
                    ai::TrackBCContextSegment {
                        segment_id: 7,
                        text: "甲".into(),
                    },
                    ai::TrackBCContextSegment {
                        segment_id: 7,
                        text: "乙".into(),
                    },
                ],
            },
        },
    };
    assert!(duplicate.validate().is_err());

    // A context above the byte budget never reaches the runtime either.
    let over_budget = TrackBCEvent {
        identity: id,
        now_ms: 0,
        flags: 0,
        payload: TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ai::ContextRecord {
                segments: vec![ai::TrackBCContextSegment {
                    segment_id: 8,
                    text: "z".repeat(5000),
                }],
            },
        },
    };
    assert!(over_budget.validate().is_err());

    // A digest that does not match the replayed window cannot score.
    let mut f = Fixture::new();
    let mut scores = f.request();
    scores.context_digest = digest(b"not the frozen window");
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());

    // A forged candidate source cannot score.
    let mut f = Fixture::new();
    let mut scores = f.request();
    scores.scores[0].source_digest = [0; 32];
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());

    // An untrusted payload never enters scoring.
    let mut f = Fixture::new();
    let scores = f.request();
    let payload = encode_local_context_score(&scores).unwrap();
    let mut corrupted = payload.clone();
    corrupted[0] ^= 0xff;
    assert_ne!(f.deliver_bytes(&scores, &corrupted, 6, 210).0, LxStatus::Ok);
    assert!(!f.inner().promotion_pending());
    assert_ne!(
        f.deliver_bytes(&scores, b"{\"kind\":\"gate\"}", 5, 210).0,
        LxStatus::Ok
    );
    assert!(!f.inner().promotion_pending());
}

#[test]
fn stale_timer_preserves_local_score_request_identity() {
    use crate::ai_abi::{LxAiEvent, lx_host_ai_process};
    let mut f = Fixture::new();
    let scores = f.request();
    let mut identity = f.inner().ai.last_identity();
    identity.request_id = scores.request.request_id;
    let mut old = identity;
    old.request_id = 0;
    old.generation -= 1;
    old.cohort_id = 1;
    // Wire schema 1, debounce timer 1, deadline 100 ms, token 1.
    let timer = [
        1u32.to_le_bytes().as_slice(),
        &1u32.to_le_bytes(),
        &100u64.to_le_bytes(),
        &1u64.to_le_bytes(),
    ]
    .concat();
    let event = LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: old,
        kind: 7,
        flags: 0,
        now_ms: 205,
        payload: bytes(&timer),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(f.host, &event, &mut batch) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { (*batch).effect_count }, 0);
    let payload = encode_local_context_score(&scores).unwrap();
    let (status, batch) = f.deliver_identity(&payload, 6, 210, identity);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(unsafe { (*batch).effect_count }, 1);
}

#[test]
fn decoder_stages_until_score_and_deduplicates_visible_l1() {
    for with_winner in [false, true] {
        verify_decoder_markers(with_winner);
    }
}

fn verify_decoder_markers(with_winner: bool) {
    use crate::ai_wire::local_decode::{LOCAL_DECODE_RESULT_KIND, encode_local_decode};
    use ai::l2_contract::{L2DecodeCandidate, L2DecodeResult};
    let mut f = Fixture::new();
    let mut scores = f.request();
    if !with_winner {
        scores.scores[0].with_context = 0.0;
    }
    let decoded = L2DecodeResult {
        schema_version: format::constants::AI_CONTRACT_SCHEMA,
        request: scores.request.clone(),
        model_digest: local_decode::LOCAL_DECODE_MODEL_DIGEST,
        policy_version: local_decode::LOCAL_DECODE_POLICY_VERSION,
        candidates: vec![
            L2DecodeCandidate {
                text: "好".into(),
                score: 0.8,
            },
            L2DecodeCandidate {
                text: "浩".into(),
                score: 0.6,
            },
        ],
    };
    let bytes = encode_local_decode(&decoded).unwrap();
    let (status, batch) = f.deliver_bytes(&scores, &bytes, LOCAL_DECODE_RESULT_KIND, 205);
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: the successful delivery owns the batch until the next host call.
    assert_eq!(unsafe { (*batch).effect_count }, 0);
    assert!(f.inner().overlay_token_ids().is_empty());
    assert_eq!(
        f.deliver_bytes(&scores, &bytes, LOCAL_DECODE_RESULT_KIND, 206)
            .0,
        LxStatus::StaleResult
    );
    use crate::ai_host::exports::L2_DIAGNOSTICS;
    L2_DIAGNOSTICS.with_borrow_mut(Vec::clear);
    let (status, batch) = f.deliver(&scores);
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: the terminal batch and its one effect live until the next host call.
    let effect = unsafe {
        assert_eq!((*batch).effect_count, 1);
        &*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>()
    };
    // SAFETY: effect is backed by the current batch's host-owned payload.
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let overlay = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    let words: Vec<_> = overlay
        .result
        .replacement_candidates
        .iter()
        .map(|c| c.text.as_str())
        .collect();
    assert_eq!(words, ["浩"]);
    let inner = f.inner();
    let ready = inner.l2_promotion_readiness(inner.generation).unwrap();
    inner
        .apply_l2_promotion(inner.generation, ready.display_revision, ready.stable_id)
        .unwrap();
    let slots = inner.l2_promotion_snapshot(inner.generation).unwrap().slots;
    assert!(slots[0].ai_promoted);
    assert_eq!(slots[2].ai_promoted, with_winner);
    assert_eq!(f.inner().overlay_token_ids().len(), 1);
    let diagnostics = L2_DIAGNOSTICS.take();
    assert!(
        !diagnostics
            .iter()
            .any(|line| line.contains("reason=legal_zero_candidates")),
        "{diagnostics:?}"
    );
    for reason in ["native_l1_deduped", "publication_ready"] {
        assert!(
            diagnostics.iter().any(|line| {
                line.contains(&format!("event=prepare reason={reason} "))
                    && line.ends_with("response_count=2 accepted_count=1 rejected_count=1")
            }),
            "{diagnostics:?}"
        );
    }
}
