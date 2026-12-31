//! Focused production delivery tests; no baseline Cloud tests are modified.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use super::*;
mod decoder;
mod exact_promotion;
mod fallback_gates;
mod large_baseline;
mod mixed_input;
mod navigation_stability;
mod revoked_projection;
mod selection_intent_tests;
mod selection_preference;
use crate::abi::{LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxHostConfig};
use crate::ai_abi::{
    LxAiBatch, LxAiEvent, LxAiIdentity, LxAiResult, lx_host_ai_deliver, lx_host_ai_process,
};
use crate::host::{LxHost, create_impl};
use ai::l2_contract::{
    AssociationMode, L2ProviderRequest, L2ProviderResponse, L2ProviderWord, L2RequestStamp,
    context_digest,
};
use core::{mem::size_of, ptr};

/// Engine-provable `hao` reading that the fixture deliberately keeps out of L1.
const L2_ONLY_WORD: &str = "浩";
/// 第二个「L1 有界页里没有、但引擎能证明」的候选：overlay 的第二个额外槽。
const SECOND_L2_ONLY_WORD: &str = "耗";

#[test]
fn l2_kind_projection_and_snapshot_identity_are_explicit() {
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Sentence),
        CandidateKind::Sentence
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Word),
        CandidateKind::Word
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Char),
        CandidateKind::Char
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Raw),
        CandidateKind::Raw
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::English),
        CandidateKind::Raw
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Emoji),
        CandidateKind::Raw
    );
    assert_eq!(
        LxHostInner::ai_candidate_kind(engine::CandidateKind::Completion),
        CandidateKind::Completion
    );

    let host = Host::new();
    let candidates = [
        ("整句", engine::CandidateKind::Sentence),
        ("词", engine::CandidateKind::Word),
        ("字", engine::CandidateKind::Char),
        ("raw", engine::CandidateKind::Raw),
        ("english", engine::CandidateKind::English),
        ("😀", engine::CandidateKind::Emoji),
        ("补全", engine::CandidateKind::Completion),
    ]
    .into_iter()
    .map(|(text, kind)| engine::Candidate {
        text: engine::TextRef::Owned(text.to_owned()),
        key_span: 2,
        kind,
    })
    .collect();
    host.inner().override_candidates_for_test(candidates);
    let snapshot = host.inner().l2_snapshot().unwrap();

    let projected: Vec<_> = snapshot
        .candidates()
        .iter()
        .map(|candidate| {
            (
                candidate.id().get(),
                candidate.text(),
                candidate.key_span(),
                candidate.kind(),
                candidate.base_rank(),
            )
        })
        .collect();
    assert_eq!(
        projected,
        vec![
            (1, "整句", 2, CandidateKind::Sentence, 0),
            (2, "词", 2, CandidateKind::Word, 1),
            (3, "字", 2, CandidateKind::Char, 2),
            (4, "raw", 2, CandidateKind::Raw, 3),
            (5, "english", 2, CandidateKind::Raw, 4),
            (6, "😀", 2, CandidateKind::Raw, 5),
            (7, "补全", 2, CandidateKind::Completion, 6),
        ]
    );
}

struct Host(*mut LxHost);

impl Host {
    fn new() -> Self {
        Self::with_keys("hao")
    }
    fn with_keys(keys: &str) -> Self {
        Self::with_dictionary(keys, engine::testkit::SAMPLE_TSV)
    }
    fn with_dictionary(keys: &str, dictionary: &str) -> Self {
        Self::with_dictionary_inner(keys, dictionary, false).0
    }
    fn with_learning(keys: &str) -> (Self, tempfile::TempDir) {
        Self::with_dictionary_inner(keys, engine::testkit::SAMPLE_TSV, true)
    }
    fn with_dictionary_inner(
        keys: &str,
        dictionary: &str,
        learning: bool,
    ) -> (Self, tempfile::TempDir) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.tsv");
        std::fs::write(&path, dictionary).unwrap();
        let path = path.to_str().unwrap();
        let learn_dir = dir.path().join("learning");
        if learning {
            std::fs::create_dir(&learn_dir).unwrap();
        }
        let learn_dir_bytes = if learning {
            bytes(learn_dir.to_str().unwrap().as_bytes())
        } else {
            bytes(&[])
        };
        let cfg = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(path.as_bytes()),
            learn_dir: learn_dir_bytes,
            page_size: 2,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: bytes(&[]),
            emoji_path: bytes(&[]),
            english_candidates_enabled: 1,
            emoji_candidates_enabled: 1,
        };
        let host = Self(unsafe { create_impl(&cfg).unwrap() });
        let inner = host.inner();
        // These fixtures exercise the two-vote preference round explicitly.
        inner
            .engine
            .set_selection_threshold(engine::SelectionThreshold::try_from(2).unwrap());
        inner.engine.set_commit_target(
            format::commit_contract::DocumentAnchor {
                document_id: digest(b"document"),
                document_revision: 1,
                target_prefix_utf8_digest: digest(b"prefix"),
                target_suffix_utf8_digest: digest(b"suffix"),
            },
            format::commit_contract::CursorAnchor {
                document_id: digest(b"document"),
                utf16_offset: 0,
                selection_empty: true,
                surrounding_utf8_digest: digest(b"surrounding"),
            },
        );
        for key in keys.bytes() {
            inner.engine.handle(engine::KeyEvent::Char(key));
        }
        // The append-only L2 contract deduplicates published candidates against the
        // L1 snapshot by text. Every full-span `hao` reading in sample.tsv is also an
        // L1 candidate, so the fixture hides L2_ONLY_WORD from L1 (while the Engine can
        // still prove it from the real dictionary) to model an L1 whose bounded page
        // does not already contain the provider candidate.
        let all = inner.engine.candidates(0, usize::MAX);
        let l1: Vec<engine::Candidate> = all
            .iter()
            .filter(|candidate| inner.engine.resolve(&candidate.text) != L2_ONLY_WORD)
            .cloned()
            .collect();
        inner.override_candidates_for_test(l1);
        inner.ensure_candidates().unwrap();
        (host, dir)
    }
    #[allow(clippy::mut_from_ref)]
    fn inner(&self) -> &mut LxHostInner {
        // Test fixture exclusively owns the handle and never retains this borrow across ABI calls.
        unsafe { &mut *self.0.cast::<LxHostInner>() }
    }
    fn envelope(&self) -> crate::ai_wire::L2DispatchEnvelope {
        let inner = self.inner();
        let local = inner.engine.l2_registration_stamp();
        let stamp = L2RequestStamp {
            schema_version: 1,
            request_id: 1,
            session_id: 1,
            activation_id: 1,
            generation: local.generation,
            config_revision: 1,
            privacy_revision: 1,
            composition_revision: local.composition_revision,
            raw_key_digest: local.raw_key_digest,
            normalized_key_digest: local.normalized_key_digest,
            remaining_key_span: local.remaining_key_span,
            selected_prefix_digest: digest(b""),
            l1_revision: 1,
            l1_candidate_digest: [1; 32],
            engine_instance: local.engine_instance,
            dictionary_epoch: local.dictionary_epoch,
            scheme: local.scheme.clone(),
            association_mode: AssociationMode::DisabledWithoutContext,
            context_revision: local.context_revision,
            context_digest: context_digest(None).unwrap(),
        };
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: local.scheme,
            normalized_pinyin: "hao".into(),
            selected_prefix: String::new(),
            remaining_key_digest: local.normalized_key_digest,
            association_mode: AssociationMode::DisabledWithoutContext,
            context: None,
            l1_preview: vec![],
            timing_eligible: false,
        };
        crate::ai_wire::L2DispatchEnvelope {
            privacy: 0,
            stamp,
            payload,
        }
    }
    fn prepare(&self) -> L2RequestStamp {
        let stamp = self.prepare_without_first_row_count();
        let generation = self.inner().generation;
        self.inner().set_first_row_count(generation, 2).unwrap();
        stamp
    }
    fn prepare_without_first_row_count(&self) -> L2RequestStamp {
        self.dispatch(self.envelope()).stamp
    }
    fn dispatch(
        &self,
        envelope: crate::ai_wire::L2DispatchEnvelope,
    ) -> crate::ai_wire::L2RequestEnvelope {
        let payload = crate::ai_wire::encode_l2_dispatch(&envelope).unwrap();
        let mut event = LxAiEvent {
            size: size_of::<LxAiEvent>() as u32,
            version: 1,
            identity: self.inner().ai.last_identity(),
            kind: 27,
            flags: 0,
            now_ms: 0,
            payload: bytes(&payload),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_process(self.0, &event, &mut batch) },
            LxStatus::Ok
        );
        assert!(!batch.is_null());
        assert!(
            unsafe { (*batch).effect_count } > 0,
            "missing Scheduler wake"
        );
        let effect = unsafe { &*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
        assert_eq!(effect.kind, crate::ai_wire::l2_timer::L2_WAKE_KIND);
        let wake_bytes =
            unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) }
                .to_vec();
        let wake = crate::ai_wire::l2_timer::decode_l2_wake(&wake_bytes).unwrap();
        event.kind = crate::ai_wire::l2_timer::L2_TIMER_KIND;
        event.identity.generation = wake.generation;
        event.now_ms = wake.deadline_ms;
        event.payload = bytes(&wake_bytes);
        assert_eq!(
            unsafe { lx_host_ai_process(self.0, &event, &mut batch) },
            LxStatus::Ok
        );
        assert!(!batch.is_null());
        assert_eq!(unsafe { (*batch).effect_count }, 1);
        let effect = unsafe { &*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
        assert_eq!(effect.kind, 27);
        let request =
            unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
        crate::ai_wire::decode_l2_request(request).unwrap()
    }
    fn result(&self, stamp: &L2RequestStamp, word: &str) -> L2Result {
        self.result_with(stamp, word, None)
    }
    /// Full production shape: the provider decision rides the same result wire.
    fn result_with(
        &self,
        stamp: &L2RequestStamp,
        word: &str,
        decision: Option<ai::DecisionClaim>,
    ) -> L2Result {
        let raw = L2ProviderResponse {
            words: vec![L2ProviderWord {
                text: word.into(),
                pinyin: "hao".into(),
                model_confidence_bps: 0,
                evidence: None,
            }],
            associations: vec![],
            sentence_candidate: None,
            decision,
        };
        raw.validate_locally(stamp, stamp, None, &[], |c, s| {
            self.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap()
        .as_result()
        .clone()
    }
    /// 多候选 result：overlay 的 1–2 个额外槽都从这里来。
    fn result_with_words(
        &self,
        stamp: &L2RequestStamp,
        words: &[&str],
        decision: Option<ai::DecisionClaim>,
    ) -> L2Result {
        let raw = L2ProviderResponse {
            words: words
                .iter()
                .map(|word| L2ProviderWord {
                    text: (*word).into(),
                    pinyin: "hao".into(),
                    model_confidence_bps: 0,
                    evidence: None,
                })
                .collect(),
            associations: vec![],
            sentence_candidate: None,
            decision,
        };
        raw.validate_locally(stamp, stamp, None, &[], |c, s| {
            self.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap()
        .as_result()
        .clone()
    }
    /// 零 supplement 的 result：只有 provider decision，一个 replacement 候选都没有。
    ///
    /// 「给出补充候选」与「要求 promote 某个既有 L1 候选」是**两件独立的事**
    /// （A/B 独立），所以这个形状是合法且必须被处理的。
    fn empty_result_with(
        &self,
        stamp: &L2RequestStamp,
        decision: Option<ai::DecisionClaim>,
    ) -> L2Result {
        let raw = L2ProviderResponse {
            words: vec![],
            associations: vec![],
            sentence_candidate: None,
            decision,
        };
        raw.validate_locally(stamp, stamp, None, &[], |c, s| {
            self.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap()
        .as_result()
        .clone()
    }
    fn deliver(&self, result: &L2Result) -> (LxStatus, *const LxAiBatch) {
        self.deliver_at(result, 110)
    }
    fn deliver_at(&self, result: &L2Result, now_ms: u64) -> (LxStatus, *const LxAiBatch) {
        let mut identity = self.inner().ai.last_identity();
        identity.generation = result.request.generation;
        identity.request_id = result.request.request_id;
        self.deliver_with_identity_at(result, identity, now_ms)
    }
    fn deliver_with_identity_at(
        &self,
        result: &L2Result,
        identity: LxAiIdentity,
        now_ms: u64,
    ) -> (LxStatus, *const LxAiBatch) {
        let payload = crate::ai_wire::encode_l2_result(result).unwrap();
        let result = LxAiResult {
            size: size_of::<LxAiResult>() as u32,
            version: 1,
            identity,
            status: 0,
            kind: 5,
            error_code: 0,
            payload: bytes(&payload),
            proof: bytes(&[]),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        let status = unsafe { lx_host_ai_deliver(self.0, &result, now_ms, &mut batch) };
        (status, batch)
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        // create_impl bypasses the public ABI live-handle counter.
        unsafe { drop(Box::from_raw(self.0.cast::<LxHostInner>())) };
    }
}
fn bytes(value: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if value.is_empty() {
            ptr::null()
        } else {
            value.as_ptr()
        },
        len: value.len() as u32,
        _pad: 0,
    }
}

/// 通过公开 ABI（`lx_host_ai_process`）发送一个 Track B/C 事件（kind 1..=20）。
///
/// 与 `process_track_bc_event` 不同，这条路径会经过 `run_event` 的宿主闸门，
/// 因而能覆盖「wire revision 与 Engine stamp 的对账」。
fn process_wire_event(
    host: &Host,
    identity: crate::ai_abi::LxAiIdentity,
    kind: u32,
    now_ms: u64,
    payload: &[u8],
) -> LxStatus {
    process_wire_effects(host, identity, kind, now_ms, payload).0
}

/// 生产 batch 的借用快照，供超出单 effect 的断言使用。
#[derive(Debug)]
struct WireEffect {
    kind: u32,
    identity: crate::ai_abi::LxAiIdentity,
    arg0: u32,
    arg1: u64,
    payload: Vec<u8>,
}

fn process_wire_effects(
    host: &Host,
    identity: crate::ai_abi::LxAiIdentity,
    kind: u32,
    now_ms: u64,
    payload: &[u8],
) -> (LxStatus, Vec<WireEffect>) {
    let event = LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: 1,
        identity,
        kind,
        flags: 0,
        now_ms,
        payload: bytes(payload),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    let status = unsafe { lx_host_ai_process(host.0, &event, &mut batch) };
    if status != LxStatus::Ok || batch.is_null() {
        return (status, Vec::new());
    }
    // SAFETY: The successful process call returned this batch and no ABI call intervened.
    (status, unsafe { copy_wire_effects(batch) })
}

/// The batch and its effect/payload borrows must still be live (no intervening ABI call).
unsafe fn copy_wire_effects(batch: *const LxAiBatch) -> Vec<WireEffect> {
    let batch = unsafe { batch.as_ref() }.expect("successful call returns an ABI batch");
    let effects = batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>();
    assert!(batch.effect_count == 0 || !effects.is_null());
    (0..batch.effect_count as usize)
        .map(|index| {
            let effect = unsafe { &*effects.add(index) };
            let payload = if effect.payload.len == 0 {
                Vec::new()
            } else {
                unsafe {
                    core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize)
                }
                .to_vec()
            };
            WireEffect {
                kind: effect.kind,
                identity: effect.identity,
                arg0: effect.arg0,
                arg1: effect.arg1,
                payload,
            }
        })
        .collect()
}

fn wire_key_input_payload(metadata_generation: u64) -> Vec<u8> {
    let mut out = 1u32.to_le_bytes().to_vec();
    out.extend_from_slice(&1u32.to_le_bytes());
    out.extend_from_slice(&metadata_generation.to_le_bytes());
    out
}

fn wire_debounce_payload(deadline_ms: u64, timer_token: u64) -> Vec<u8> {
    let mut out = 1u32.to_le_bytes().to_vec();
    out.extend_from_slice(&1u32.to_le_bytes());
    out.extend_from_slice(&deadline_ms.to_le_bytes());
    out.extend_from_slice(&timer_token.to_le_bytes());
    out
}

fn wire_secure_payload() -> Vec<u8> {
    let mut out = 1u32.to_le_bytes().to_vec();
    out.push(1);
    out
}

fn wire_timer_token(payload: &[u8]) -> u64 {
    u64::from_le_bytes(payload[4..12].try_into().unwrap())
}

/// `LxBytes` 编码的 UTF-8 字符串：u32 字节长度 + 内容 + 4 字节对齐补零。
fn wire_string(value: &str) -> Vec<u8> {
    let mut out = (value.len() as u32).to_le_bytes().to_vec();
    out.extend_from_slice(value.as_bytes());
    out.resize(out.len() + (4 - value.len() % 4) % 4, 0);
    out
}

fn activate_payload(identity: crate::ai_abi::LxAiIdentity) -> Vec<u8> {
    let mut out = 1u32.to_le_bytes().to_vec();
    out.extend_from_slice(&identity.activation_token.to_le_bytes());
    out.extend_from_slice(&identity.client_token.to_le_bytes());
    out.extend_from_slice(&identity.session_id.to_le_bytes());
    out
}

/// `ContextChanged`（kind 6）payload：schema + revision + 段数 + (segment_id, text)*。
fn context_changed_payload(revision: u64, segments: &[(u64, &str)]) -> Vec<u8> {
    let mut out = 1u32.to_le_bytes().to_vec();
    out.extend_from_slice(&revision.to_le_bytes());
    out.extend_from_slice(&(segments.len() as u32).to_le_bytes());
    for (segment_id, text) in segments {
        out.extend_from_slice(&segment_id.to_le_bytes());
        out.extend_from_slice(&wire_string(text));
    }
    out
}

/// 一个已 Activate 的空闲宿主身份：`generation` 取当前 Engine stamp，
/// `context_revision` 由调用方按被测顺序显式给出。
fn activated_identity(host: &Host) -> crate::ai_abi::LxAiIdentity {
    let generation = host.inner().engine.l2_registration_stamp().generation;
    let mut identity = host.inner().ai.last_identity();
    identity.session_id = 1;
    identity.generation = generation;
    identity.client_token = 3;
    identity.activation_token = 4;
    identity.input_epoch = 1;
    identity.context_revision = 0;
    assert_eq!(
        process_wire_event(host, identity, 9, 0, &activate_payload(identity)),
        LxStatus::Ok,
        "Activate 必须被接受（否则后续 same_host 闸门全拒）"
    );
    identity
}

#[test]
fn context_changed_wire_revision_must_be_exactly_next_and_advances_stamp() {
    let host = Host::new();
    let identity = activated_identity(&host);
    let before = host.inner().engine.l2_registration_stamp();
    assert_eq!(before.context_revision, 0, "fresh host 从 0 开始");

    let mut first = identity;
    first.context_revision = 1;
    assert_eq!(
        process_wire_event(
            &host,
            first,
            6,
            1,
            &context_changed_payload(1, &[(31, "明天开会")]),
        ),
        LxStatus::Ok,
        "首次 ContextChanged revision=1 必须被接受"
    );
    let after_first = host.inner().engine.l2_registration_stamp();
    assert_eq!(after_first.context_revision, 1);
    assert_ne!(
        after_first.generation, before.generation,
        "推进 revision 必须同时推进 generation，旧 L2 请求才整体过期"
    );

    // 重复同一 revision：拒绝且不推进本地 stamp。
    assert_eq!(
        process_wire_event(
            &host,
            first,
            6,
            2,
            &context_changed_payload(1, &[(31, "明天开会")]),
        ),
        LxStatus::StaleResult,
        "重复 revision 必须 fail closed"
    );
    assert_eq!(
        host.inner().engine.l2_registration_stamp().context_revision,
        1,
        "被拒事件不得推进 stamp"
    );

    // 跳号（1 -> 3）：拒绝。
    let mut jump = identity;
    jump.context_revision = 3;
    assert_eq!(
        process_wire_event(
            &host,
            jump,
            6,
            3,
            &context_changed_payload(3, &[(32, "后天评审")]),
        ),
        LxStatus::StaleResult,
        "跳号 revision 必须 fail closed"
    );
    assert_eq!(
        host.inner().engine.l2_registration_stamp().context_revision,
        1
    );

    // 正确的下一版：接受。
    let mut second = identity;
    second.context_revision = 2;
    assert_eq!(
        process_wire_event(
            &host,
            second,
            6,
            4,
            &context_changed_payload(2, &[(32, "后天评审")]),
        ),
        LxStatus::Ok
    );
    assert_eq!(
        host.inner().engine.l2_registration_stamp().context_revision,
        2
    );
}

#[test]
fn context_changed_zero_revision_is_rejected_at_the_wire() {
    let host = Host::new();
    let identity = activated_identity(&host);
    // revision=0 在 `TrackBCEvent::validate` 阶段就被拒（wire 非法），
    // 因此连宿主闸门都到不了，也不会推进 stamp。
    assert_eq!(
        process_wire_event(
            &host,
            identity,
            6,
            1,
            &context_changed_payload(0, &[(31, "明天开会")]),
        ),
        LxStatus::InvalidArgument
    );
    assert_eq!(
        host.inner().engine.l2_registration_stamp().context_revision,
        0
    );
}

#[test]
fn context_revision_change_discards_published_l2_and_blocks_old_tokens() {
    let host = Host::new();
    let identity = activated_identity(&host);
    let stamp = host.prepare();
    assert_eq!(stamp.context_revision, 0);
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());

    let mut next = identity;
    next.context_revision = 1;
    assert_eq!(
        process_wire_event(
            &host,
            next,
            6,
            1,
            &context_changed_payload(1, &[(31, "明天开会")]),
        ),
        LxStatus::Ok
    );

    assert!(
        host.inner().l2_overlay.is_none(),
        "revision 变化必须整体丢弃旧 L2 overlay"
    );
    assert!(
        host.inner().engine.preview_l2_candidate(token).is_err(),
        "旧 token 在 revision 变化后不可选"
    );
    // 旧结果即使被重新送达也不能发布（pending 已清、stamp 也对不上）。
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::StaleResult
    );
    assert!(host.inner().l2_overlay.is_none());
}

#[test]
fn context_revision_change_clears_pending_request_before_stamp_advance() {
    let host = Host::new();
    let identity = activated_identity(&host);
    let pending = host.prepare();
    assert_eq!(pending.context_revision, 0);
    let old_result = host.result(&pending, L2_ONLY_WORD);

    let mut next = identity;
    next.context_revision = 1;
    assert_eq!(
        process_wire_event(
            &host,
            next,
            6,
            1,
            &context_changed_payload(1, &[(31, "明天开会")]),
        ),
        LxStatus::Ok
    );
    assert!(
        host.inner().l2_input.is_none(),
        "invalidate 必须先于 stamp 推进清掉旧 pending"
    );
    // 旧 generation 的响应一律过期：新鲜结果不能绑定到新 revision 上发布。
    assert_eq!(host.deliver(&old_result).0, LxStatus::StaleResult);
    assert!(host.inner().l2_overlay.is_none());
    assert_eq!(
        host.inner().engine.l2_registration_stamp().context_revision,
        1
    );
}

#[test]
fn valid_delivery_publishes_owned_overlay_and_selectable_engine_token() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(result.replacement_candidates.len(), 1);
    let (status, batch) = host.deliver(&result);
    assert_eq!(status, LxStatus::Ok);
    let batch = unsafe { &*batch };
    assert_eq!(batch.effect_count, 1);
    let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    assert_eq!(effect.kind, crate::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    let l1_len = host.inner().l2_snapshot().unwrap().candidates().len();
    assert_eq!(view.l1_prefix, (0..l1_len as u32).collect::<Vec<_>>());
    assert_eq!(
        view.displaced_l1,
        Vec::<u32>::new(),
        "L1 is never displaced"
    );
    assert_eq!(view.append_index, l1_len as u32);
    assert_eq!(view.result.replacement_candidates[0].text, L2_ONLY_WORD);
    assert_eq!(view.token_ids.len(), 1);
    assert!(
        host.inner()
            .engine
            .preview_l2_candidate(view.token_ids[0])
            .is_ok()
    );
    assert_eq!(host.inner().l2_overlay.as_ref(), Some(&view));
    assert_eq!(
        host.deliver(&result).0,
        LxStatus::StaleResult,
        "callback is consume-once"
    );
    // 重放只丢弃回调，不得撤销已经发布的合法 L2。
    assert_eq!(host.inner().l2_overlay.as_ref(), Some(&view));
    assert!(
        host.inner()
            .engine
            .preview_l2_candidate(view.token_ids[0])
            .is_ok()
    );
}

#[test]
fn empty_or_wrong_reading_l2_result_preserves_pure_l1() {
    for wrong_reading in [false, true] {
        let host = Host::new();
        let stamp = host.prepare();
        let baseline = baseline_texts(&host);
        let mut result = host.result(&stamp, L2_ONLY_WORD);
        if wrong_reading {
            let mut claim = (*result.replacement_candidates[0]).clone();
            claim.typed_syllables = vec!["mai".into()];
            claim.normalized_syllables = claim.typed_syllables.clone();
            claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
            assert!(
                host.inner()
                    .engine
                    .prove_l2_candidate(&claim, &stamp.registration_stamp())
                    .is_err()
            );
            result.replacement_candidates[0] =
                format::ValidatedL2Candidate::from_wire(claim).unwrap();
            assert!(
                result.validate_against(&stamp).is_ok(),
                "structurally valid but wrong reading"
            );
            assert!(
                result.decision.is_none(),
                "ordinary supplement, not a promotion"
            );
        } else {
            result.replacement_candidates.clear();
        }
        assert!(result.associations.is_empty());
        let (status, batch) = host.deliver(&result);
        assert_eq!(
            status,
            LxStatus::Ok,
            "no admissible supplement is not a delivery error"
        );
        let batch = unsafe { &*batch };
        assert_eq!(batch.effect_count, 1, "success must acknowledge completion");
        let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
        assert_eq!(effect.kind, crate::ai_wire::l2_overlay::L2_OVERLAY_KIND);
        let payload =
            unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
        let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
        assert!(view.token_ids.is_empty());
        assert!(view.result.replacement_candidates.is_empty());
        assert_eq!(
            view.l1_prefix,
            (0..baseline.len() as u32).collect::<Vec<_>>()
        );
        assert!(view.displaced_l1.is_empty());
        assert!(!host.inner().promotion_pending());
        assert_eq!(projected_texts(&host), baseline);
        assert!(host.inner().l2_overlay.is_none(), "no overlay is published");
        assert!(
            host.inner().l2_input.is_none(),
            "pending request is cleared"
        );
        let frame = host.inner().publish().unwrap();
        assert!(
            unsafe { (*frame).candidate_count } > 0,
            "L1 remains publishable"
        );
    }
}

#[test]
fn stale_state_fails_closed_but_l1_remains_publishable() {
    for failure in 0..4 {
        let host = Host::new();
        let stamp = host.prepare();
        let result = host.result(&stamp, L2_ONLY_WORD);
        match failure {
            0 => {
                host.inner().generation += 1;
            }
            1 => {
                // Delivery without a pending request is stale, not a highlight failure.
                host.inner().l2_input = None;
            }
            2 => {
                host.inner().page_size = 0;
            }
            _ => {
                host.inner().window_start = 2;
            }
        }
        let (status, _) = host.deliver(&result);
        assert_eq!(status, LxStatus::StaleResult, "L2 failure falls back to L1");
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().l2_input.is_none());
        host.inner().page_size = 2;
        host.inner().window_start = 0;
        let frame = host.inner().publish().unwrap();
        assert!(unsafe { (*frame).candidate_count } > 0);
    }
}

#[test]
fn out_of_dictionary_wire_value_enters_l2_when_key_coverage_matches() {
    let host = Host::new();
    let stamp = host.prepare();
    let mut result = host.result(&stamp, L2_ONLY_WORD);
    let mut claim = (*result.replacement_candidates[0]).clone();
    // 「猫」不在本地候选/词库，但它仍是合法 Han L2 文本；准入只绑定当前完整 hao 输入。
    claim.text = "猫".into();
    claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
    result.replacement_candidates[0] = format::ValidatedL2Candidate::from_wire(claim).unwrap();
    assert!(result.validate_against(&stamp).is_ok());

    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let overlay = host
        .inner()
        .l2_overlay
        .as_ref()
        .expect("OOV L2 is published");
    assert_eq!(overlay.result.replacement_candidates.len(), 1);
    assert_eq!(overlay.result.replacement_candidates[0].text, "猫");
    assert!(
        host.inner()
            .engine
            .preview_l2_candidate(overlay.token_ids[0])
            .is_ok()
    );
}

#[test]
fn local_preview_binds_twelve_and_cloud_preview_one_full_row() {
    let host = Host::new();
    let texts = [
        "你", "我", "他", "好", "是", "的", "在", "不", "人", "有", "这", "中",
    ];
    let candidates = texts
        .iter()
        .map(|text| engine::Candidate {
            text: engine::TextRef::Owned((*text).to_owned()),
            key_span: 3,
            kind: engine::CandidateKind::Word,
        })
        .collect();
    host.inner().override_candidates_for_test(candidates);
    host.inner().ensure_candidates().unwrap();

    let local = host.inner().bind_l2_dispatch(host.envelope()).unwrap();
    assert_eq!(local.payload().l1_preview.len(), 12);

    let mut cloud_envelope = host.envelope();
    cloud_envelope.privacy = crate::ai_wire::l2_codec::PRIVACY_CLOUD;
    let cloud = host.inner().bind_l2_dispatch(cloud_envelope).unwrap();
    // The largest page (8) is one full first row: the provider must see every visible L1 word.
    assert_eq!(cloud.payload().l1_preview.len(), 8);
}

#[test]
fn dispatch_rebuilds_preview_from_local_l1_not_wire_values() {
    let host = Host::new();
    let mut envelope = host.envelope();
    let forged = BoundedLocalCandidate {
        text: "猫".into(),
        normalized_syllables: vec!["mao".into()],
        key_span: envelope.stamp.remaining_key_span,
        source_digest: [7; 32],
    };
    envelope.payload.l1_preview = vec![forged.clone()];
    let provider_pinyin = envelope.payload.normalized_pinyin.clone();
    let expected: Vec<String> = host
        .inner()
        .l2_snapshot()
        .unwrap()
        .candidates()
        .iter()
        .take(format::constants::L1_PREVIEW_MAX_ITEMS)
        .map(|c| c.text().to_owned())
        .collect();
    let request = host.dispatch(envelope);
    assert_eq!(request.payload.normalized_pinyin, provider_pinyin);
    assert_eq!(request.payload.context, None);
    let preview = request.payload.l1_preview;
    assert!(!preview.is_empty());
    assert!(preview.len() <= format::constants::L1_PREVIEW_MAX_ITEMS);
    for local in preview {
        assert_ne!(local, forged);
        assert!(expected.contains(&local.text));
        assert_eq!(local.key_span, request.stamp.remaining_key_span);
        assert_eq!(local.normalized_syllables, vec!["hao"]);
        assert_ne!(local.source_digest, [7; 32]);
        assert_ne!(local.source_digest, [0; 32]);
    }
}

#[test]
fn bounded_batch_failure_discards_registration_and_keeps_l1_batch() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    let identity = host.inner().ai.last_identity();
    let mut effect_identity = crate::ai_host::from_lx_identity(identity);
    effect_identity.session_id = 1;
    effect_identity.generation = 1;
    effect_identity.client_token = 3;
    effect_identity.activation_token = 4;
    effect_identity.input_epoch = 5;
    effect_identity.anchor_revision = 1;
    let effect = ai::TrackBCEffect {
        identity: effect_identity,
        payload: ai::TrackBCEffectPayload::HideContinuation {
            reason: ai::Reason::Stale,
            anchor_revision: 1,
        },
    };
    host.inner()
        .ai
        .batch
        .publish(vec![effect.clone(); ai::TRACK_BC_EFFECT_COUNT], identity)
        .unwrap();
    assert!(host.inner().publish_l2_result(result).is_err());
    assert!(host.inner().l2_input.is_none());
    assert!(host.inner().l2_overlay.is_none());
    let batch = unsafe { &*host.inner().ai.batch.snapshot(identity) };
    assert_eq!(batch.effect_count as usize, ai::TRACK_BC_EFFECT_COUNT);
    assert!(host.inner().publish().is_ok());

    // A later small batch retains owned L1 payloads when a valid overlay is appended.
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    let expected = crate::ai_wire::encode_track_bc_effect(&effect).unwrap();
    host.inner()
        .ai
        .batch
        .publish(vec![effect], identity)
        .unwrap();
    assert!(host.inner().publish_l2_result(result).is_ok());
    let batch = unsafe { &*host.inner().ai.batch.snapshot(identity) };
    assert_eq!(batch.effect_count, 2);
    let first = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    let preserved =
        unsafe { core::slice::from_raw_parts(first.payload.ptr, first.payload.len as usize) };
    assert_eq!(preserved, expected.as_slice());
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());
}

#[test]
fn install_and_publish_errors_discard_all_new_engine_tokens() {
    for fail_install in [true, false] {
        let host = Host::new();
        let stamp = host.prepare();
        let result = host.result(&stamp, L2_ONLY_WORD);
        let registered = std::cell::RefCell::new(Vec::new());
        let outcome = publish_l2(
            &mut host.inner().engine,
            &result,
            &stamp,
            |ids| {
                registered.replace(ids.to_vec());
                if fail_install {
                    Err(PublicationError::Install)
                } else {
                    Ok(())
                }
            },
            || Err(PublicationError::Publish),
        );
        assert!(outcome.is_err());
        assert!(!registered.borrow().is_empty());
        for token in registered.borrow().iter() {
            assert!(host.inner().engine.preview_l2_candidate(*token).is_err());
        }
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().publish().is_ok());
    }
}

#[test]
fn overlay_codec_rejects_bad_tokens_indices_and_unbounded_or_trailing_data() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let view = host.inner().l2_overlay.clone().unwrap();
    use crate::ai_wire::l2_overlay::{decode_l2_overlay, encode_l2_overlay};
    let encoded = encode_l2_overlay(&view).unwrap();
    assert!(decode_l2_overlay(&encoded[..encoded.len() - 1]).is_err());
    let mut trailing = encoded;
    trailing.extend_from_slice(&[0; 4]);
    assert!(decode_l2_overlay(&trailing).is_err());
    for failure in 0..5 {
        let mut invalid = view.clone();
        match failure {
            0 => invalid.token_ids[0] = 0,
            1 => invalid.token_ids = vec![1, 1, 2],
            2 => invalid.displaced_l1 = vec![1],
            3 => invalid.append_index = 0,
            _ => invalid.l1_prefix = vec![0; ai::MAX_CANDIDATE_ITEMS + 1],
        }
        assert!(encode_l2_overlay(&invalid).is_err());
    }
}

#[test]
fn input_changes_revoke_tokens_but_view_navigation_retains_published_choices() {
    use crate::abi::*;
    for kind in [
        LX_EV_CHAR,
        LX_EV_RESET,
        LX_EV_MOVE_SELECTION,
        LX_EV_MOVE_PAGE,
        0,
    ] {
        let host = Host::new();
        let stamp = host.prepare();
        assert_eq!(
            host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
            LxStatus::Ok
        );
        let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
        let mut frame = ptr::null();
        let status = if kind == 0 {
            let view = LxViewRequest {
                size: size_of::<LxViewRequest>() as u32,
                version: LX_ABI_VERSION,
                expected_generation: host.inner().generation,
                start: 0,
                highlight: 1,
                flags: 0,
                reserved0: 0,
            };
            unsafe { crate::host::lx_host_set_view(host.0, &view, &mut frame) }
        } else {
            let event = LxEvent {
                size: size_of::<LxEvent>() as u32,
                version: LX_ABI_VERSION,
                kind,
                flags: 0,
                now_ms: 800,
                arg0: if kind == LX_EV_CHAR { b'a' as u64 } else { 0 },
                arg1: if kind == LX_EV_MOVE_SELECTION || kind == LX_EV_MOVE_PAGE {
                    1
                } else {
                    0
                },
            };
            unsafe { crate::host::lx_host_process(host.0, &event, &mut frame) }
        };
        assert_eq!(status, LxStatus::Ok);
        let input_changed = matches!(kind, LX_EV_CHAR | LX_EV_RESET);
        assert_eq!(
            host.inner().l2_overlay.is_none(),
            input_changed,
            "kind={kind}"
        );
        assert_eq!(
            host.inner().engine.preview_l2_candidate(token).is_err(),
            input_changed,
            "kind={kind}"
        );
    }
}

#[test]
fn legacy_config_preserves_l2_until_installed_geometry_is_revoked() {
    let host = Host::new();
    let mut identity = host.inner().ai.last_identity();
    identity.session_id = 1;
    identity.generation = host.inner().engine.l2_registration_stamp().generation;
    identity.client_token = 3;
    identity.activation_token = 1;
    identity.input_epoch = 1;
    let activate = ai::TrackBCEvent {
        identity: crate::ai_host::from_lx_identity(identity),
        now_ms: 0,
        flags: 0,
        payload: ai::TrackBCEventPayload::Activate {
            activation_token: identity.activation_token,
            client_token: identity.client_token,
            session_id: identity.session_id,
        },
    };
    activate.validate().unwrap();
    host.inner().ai.runtime.process_track_bc(activate, 0);
    host.inner().ai.set_last_identity(identity);
    let stamp = host.prepare();
    let mut config = ai::L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: ai::L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 0,
        consent_revision: 1,
        cloud_ready: false,
        local_model_identity: None,
    };
    let configure = |config: &ai::L2ConfigV2| {
        let payload = crate::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(
            config.clone(),
        ))
        .unwrap();
        let event = LxAiEvent {
            size: size_of::<LxAiEvent>() as u32,
            version: 1,
            identity,
            kind: 21,
            flags: 0,
            now_ms: 750,
            payload: bytes(&payload),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_process(host.0, &event, &mut batch) },
            LxStatus::Ok
        );
        assert_eq!(host.inner().ai.runtime.track_b_v2_config(), Some(config));
    };
    configure(&config);
    assert_eq!(
        host.inner().l2_input.as_ref().unwrap().input.request(),
        &stamp
    );
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    config.config_revision += 1;
    config.continuation_enabled = true;
    configure(&config);
    assert!(host.inner().l2_overlay.is_some());
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());

    // A real installed-view revocation still takes the shared geometry invalidation path.
    let total = host
        .inner()
        .cached_candidate_snapshot
        .as_ref()
        .unwrap()
        .len();
    host.inner()
        .install_display_order((0..total as u32).collect())
        .unwrap();
    config.config_revision += 1;
    configure(&config);
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().engine.preview_l2_candidate(token).is_err());
}

#[test]
fn normal_candidate_invalidation_discards_published_overlay_tokens() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    host.inner().invalidate_candidates();
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().engine.preview_l2_candidate(token).is_err());
}

#[test]
fn select_l2_candidate_records_learning_when_enabled() {
    let (host, _dir) = Host::with_learning("hao");
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    let generation = host.inner().generation;
    let mut out: *const crate::abi::LxFrame = ptr::null();

    assert!(host.inner().engine.learning_enabled());
    assert_eq!(host.inner().engine.learning_statistics().counts, 0);
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out) },
        LxStatus::Ok
    );
    assert!(!out.is_null());
    assert_eq!(host.inner().engine.learning_statistics().counts, 1);
}

#[test]
fn select_l2_candidate_commits_publishes_and_consumes_the_token() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    let generation = host.inner().generation;

    // 陈旧 generation / 未知 token：失败闭合，不提交、不学习、不动状态。
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation + 1, &mut out)
        },
        LxStatus::StaleResult
    );
    assert!(out.is_null(), "out is nulled on entry and on failure");
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host.0, token + 9_999, generation, &mut out)
        },
        LxStatus::StaleResult
    );
    assert!(out.is_null());
    assert_eq!(host.inner().engine.keys(), b"hao");

    // 正常选择：普通候选提交（非 L3 原子替换），帧携带实际 commit 字节。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out) },
        LxStatus::Ok
    );
    let frame = unsafe { &*out };
    let commit =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!("浩", std::str::from_utf8(commit).unwrap());
    assert_eq!(frame.generation, generation + 1);
    assert_eq!(host.inner().engine.keys(), b"");
    assert!(
        host.inner().l2_overlay.is_none(),
        "overlay revoked after commit"
    );

    // 重复选择同一 token：已消费 → 失败闭合，不再产生第二次提交。
    let mut again: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation + 1, &mut again)
        },
        LxStatus::StaleResult
    );
    assert!(again.is_null());
    assert_eq!(host.inner().engine.keys(), b"");
}

#[test]
fn select_l2_candidate_rejects_a_stale_composition_without_committing() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    let generation = host.inner().generation;
    // 组合变化（本地 stamp 失配）后 token 必须失效。
    host.inner().engine.handle(engine::KeyEvent::Backspace);
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out) },
        LxStatus::StaleResult
    );
    assert!(out.is_null());
    assert_eq!(host.inner().engine.keys(), b"ha");
}

#[test]
fn display_pinyin_getter_is_generation_scoped_and_space_free() {
    let host = Host::new();
    let generation = host.inner().generation;
    let mut out = LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    };
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_display_pinyin(host.0, generation + 1, &mut out) },
        LxStatus::StaleResult
    );
    assert!(out.ptr.is_null() && out.len == 0, "stale never leaks text");
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_display_pinyin(host.0, generation, &mut out) },
        LxStatus::Ok
    );
    let text = unsafe {
        std::str::from_utf8(core::slice::from_raw_parts(out.ptr, out.len as usize))
            .unwrap()
            .to_owned()
    };
    assert_eq!(text, "hao");
    assert!(!text.contains(' '));
    // 生产路径按键即推进 generation；缓存按 generation 失效，不跨组合复用。
    let inner = host.inner();
    inner.engine.handle(engine::KeyEvent::Backspace);
    inner.engine.handle(engine::KeyEvent::Backspace);
    inner.engine.handle(engine::KeyEvent::Backspace);
    inner.generation = generation + 1;
    let mut empty = out;
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_display_pinyin(host.0, generation + 1, &mut empty) },
        LxStatus::Ok
    );
    assert!(
        empty.ptr.is_null() && empty.len == 0,
        "display len={} keys={:?}",
        empty.len,
        String::from_utf8_lossy(inner.engine.keys())
    );
}

// ---- promotion (structured decision + local fail-closed gate) ----

/// Commit one L1 word and retype `hao`, so the local source text exists and the
/// L2 stamp covers the same remaining span as production.
fn committed_source(host: &Host) -> String {
    let inner = host.inner();
    inner.select_base(0).unwrap();
    let text = inner.engine.last_commit().unwrap().text.clone();
    for key in b"hao" {
        inner.engine.handle(engine::KeyEvent::Char(*key));
    }
    // The candidate override is consumed by the first materialization, so re-apply
    // it: the L1 baseline must keep hiding L2_ONLY_WORD from the bounded page.
    hide_l2_only_word(host);
    text
}

/// 把 `L2_ONLY_WORD` 从 L1 可见基线里隐藏（Engine 仍可证明它），模拟“有界页里
/// 没有该 Provider 候选”的 L1。
fn hide_l2_only_word(host: &Host) {
    hide_l2_words(host, &[L2_ONLY_WORD]);
}
/// Keep both proven supplement fixtures outside the bounded L1 baseline.
fn hide_l2_only_words(host: &Host) {
    hide_l2_words(host, &[L2_ONLY_WORD, SECOND_L2_ONLY_WORD]);
}
fn hide_l2_words(host: &Host, words: &[&str]) {
    let inner = host.inner();
    let kept = inner
        .engine
        .candidates(0, usize::MAX)
        .iter()
        .filter(|candidate| !words.contains(&inner.engine.resolve(&candidate.text)))
        .cloned()
        .collect();
    inner.override_candidates_for_test(kept);
    inner.ensure_candidates().unwrap();
}
/// 恢复完整 L1 基线（含 `L2_ONLY_WORD`），用于“任意位置既有候选”的 promotion。
fn restore_full_baseline(host: &Host) {
    let inner = host.inner();
    inner.invalidate_candidates();
    inner.ensure_candidates().unwrap();
}

/// The provider-side claim exactly as it travels on the wire. Note it carries no
/// clue set at all: clues are re-derived locally from the claim's text.
fn promote_claim(
    stamp: &L2RequestStamp,
    target: &str,
    pinyin: &str,
    quote: &str,
) -> ai::DecisionClaim {
    ai::DecisionClaim {
        action: ai::DECISION_ACTION_PROMOTE,
        target: target.to_owned(),
        pinyin: pinyin.to_owned(),
        span: Some(stamp.remaining_key_span),
        quote: quote.to_owned(),
        // Deliberately absurd: confidence must never be a gate.
        model_confidence_bits: 1.0_f32.to_bits(),
    }
}

fn calibrated_profile() -> ai::PromotionRiskProfile {
    let outcomes: Vec<ai::PromotionOutcome> = (0..400)
        .map(|index| ai::PromotionOutcome {
            promoted: true,
            wrong_substitution: index < 2,
            revoked: false,
            keystrokes_saved: 2,
        })
        .collect();
    ai::PromotionRiskProfile::from_outcomes("model-test@2026-10", "l2-disambiguation", &outcomes)
}

fn test_rule(anchor: &'static str, winner: &'static str) -> ai::DisambiguationRule {
    let anchors: &'static [&'static str] = Box::leak(vec![anchor].into_boxed_slice());
    ai::DisambiguationRule {
        id: "fixture-rule",
        anchors,
        winner,
        loser: "好",
    }
}

#[test]
fn context_supplement_projects_a_lexical_suffix_into_normal_l2_candidate() {
    let host = Host::new();
    host.inner().engine.set_l2_context_revision(1);
    let mut stamp = host.envelope().stamp;
    let context = ai::ContextRecord {
        segments: vec![ai::TrackBCContextSegment {
            segment_id: 1,
            text: "这句话是好的".into(),
        }],
    };
    stamp.association_mode = AssociationMode::Enabled;
    stamp.context_revision = 1;
    stamp.context_digest = context_digest(Some(&context)).unwrap();
    let snapshot = host.inner().l2_snapshot().unwrap();
    let base = snapshot.candidates().first().unwrap().text().to_owned();
    assert_eq!(base.chars().count(), 1);
    let decision = ai::DecisionClaim {
        action: ai::DECISION_ACTION_SUPPLEMENT,
        target: format!("{base}的"),
        pinyin: "hao de".into(),
        span: Some(stamp.remaining_key_span),
        quote: "好的".into(),
        model_confidence_bits: 0,
    };
    let claim = host
        .inner()
        .build_l2_continuation_candidate(&stamp, &snapshot, &decision, "hao", 2, Some(&context))
        .expect("known lexical suffix should produce a claim");
    let raw = L2ProviderResponse {
        words: vec![],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    };
    let validated = raw
        .validate_locally_with_extra_candidate(
            &stamp,
            &stamp,
            Some(&context),
            &[],
            Some(claim),
            |candidate, registration| {
                host.inner()
                    .engine
                    .prove_l2_candidate(candidate, registration)
                    .ok()
            },
        )
        .unwrap();
    assert_eq!(
        validated
            .as_result()
            .replacement_candidates
            .first()
            .unwrap()
            .text,
        format!("{base}的")
    );
    let mut wrong_suffix = decision.clone();
    wrong_suffix.target = format!("{base}看");
    assert!(
        host.inner()
            .build_l2_continuation_candidate(
                &stamp,
                &snapshot,
                &wrong_suffix,
                "hao",
                2,
                Some(&context),
            )
            .is_none()
    );
}

#[test]
fn promotion_without_calibration_is_refused_and_supplement_still_lands() {
    let host = Host::new();
    let source = committed_source(&host);
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let inner = host.inner();
    // Evidence is complete (rule + context anchor) but no calibration exists, so
    // the unreachable default budget must still refuse.
    inner.promotion_rules = vec![test_rule(anchor, L2_ONLY_WORD)];
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    let generation = inner.generation;
    let view = inner.promoted_l2(generation).unwrap();
    assert_eq!(view, Default::default());
    // The word still lands as a supplement: refusal never drops the L2 batch.
    let overlay = inner.l2_overlay.as_ref().unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
    let _ = anchor;
}

#[test]
fn calibrated_promotion_reports_the_promoted_l2_token_and_consumes_once() {
    let host = Host::new();
    let source = committed_source(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let inner = host.inner();
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, L2_ONLY_WORD)],
    );
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    let generation = inner.generation;
    let view = inner.promoted_l2(generation).unwrap();
    let overlay = inner.l2_overlay.as_ref().unwrap().clone();
    assert_eq!(view.token_id, Some(overlay.token_ids[0]));
    assert_eq!(view.l1_index, None);
    // The promoted token is the very token the engine can select and commit.
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(
                host.0,
                overlay.token_ids[0],
                generation,
                &mut out,
            )
        },
        crate::LxStatus::Ok
    );
    let frame = unsafe { &*out };
    assert_eq!(frame.commit.len as usize, L2_ONLY_WORD.len());
    // Committing the promoted token bumps the generation and drops the view.
    assert_eq!(
        inner.promoted_l2(generation + 1).unwrap(),
        Default::default()
    );
    // A generation that never existed is refused outright.
    assert_eq!(
        inner.promoted_l2(generation + 9).unwrap_err(),
        crate::LxStatus::StaleResult
    );
}

#[test]
fn promotion_of_an_existing_l1_candidate_reports_its_index() {
    let host = Host::new();
    let source = committed_source(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, "好", "hao", &source)),
    );
    let inner = host.inner();
    let candidates = inner.engine.candidates(0, usize::MAX);
    let l1_first = inner.engine.resolve(&candidates[0].text).to_owned();
    assert_eq!(l1_first, "好");
    assert_eq!(inner.engine.display_pinyin(), "hao");
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, "好")],
    );
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    let view = inner.promoted_l2(inner.generation).unwrap();
    assert_eq!(view.l1_index, Some(0));
    assert_eq!(view.token_id, None);
    // Stable move: the promoted word goes first, the rest keeps its order.
    assert_eq!(ai::promoted_first_order(3, 0), None);
}

#[test]
fn uncalibrated_or_weak_promotion_never_reports_a_view() {
    let host = Host::new();
    let source = committed_source(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let inner = host.inner();
    // The claim's quote only matches a rule for a *different* winner, so the
    // locally derived evidence is the single context anchor. One strong clue is
    // not enough, even with a calibrated profile and confidence 1.0.
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, "阻止")],
    );
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    assert_eq!(
        inner.promoted_l2(inner.generation).unwrap(),
        Default::default()
    );
    assert_eq!(inner.l2_overlay.as_ref().unwrap().token_ids.len(), 1);
}

#[test]
fn promoted_l2_is_cleared_by_invalidation() {
    let host = Host::new();
    let source = committed_source(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let inner = host.inner();
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, L2_ONLY_WORD)],
    );
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    assert!(
        inner
            .promoted_l2(inner.generation)
            .unwrap()
            .token_id
            .is_some()
    );
    inner.invalidate_candidates();
    let generation = inner.generation;
    assert_eq!(inner.promoted_l2(generation).unwrap(), Default::default());
}

#[test]
fn set_first_row_count_is_generation_bound_and_does_not_touch_composition() {
    let host = Host::new();
    let generation = host.inner().generation;
    let keys = host.inner().engine.keys().to_vec();
    let total = host
        .inner()
        .cached_candidate_snapshot
        .as_ref()
        .unwrap()
        .len() as u32;
    assert!(total >= 2);

    // generation 不匹配 → Stale，不写任何状态。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation + 1, 1) },
        crate::LxStatus::StaleResult
    );
    // 0 条首行（有候选时）/ 超过可见基线 → 拒绝。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 0) },
        crate::LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, total + 1) },
        crate::LxStatus::InvalidArgument
    );
    // NULL host → InvalidArgument（不 deref）。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(ptr::null_mut(), generation, 1) },
        crate::LxStatus::InvalidArgument
    );

    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 1) },
        crate::LxStatus::Ok
    );

    let inner = host.inner();
    // 纯展示度量：generation、组合与候选顺序都不动。
    assert_eq!(inner.generation, generation);
    assert_eq!(inner.engine.keys(), keys.as_slice());
    assert!(inner.first_row_count_is_reported());
    let order: Vec<String> = inner
        .cached_candidate_snapshot
        .as_ref()
        .unwrap()
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    assert_eq!(order.first().map(String::as_str), Some("好"));

    // 新 frame（按键触发的 invalidate_candidates）清空上报值。
    inner
        .handle_key(engine::KeyEvent::Char(b'a'), false)
        .unwrap();
    assert!(!host.inner().first_row_count_is_reported());
}

#[test]
fn l2_publication_requires_a_reported_first_row_count() {
    let host = Host::new();
    let stamp = host.prepare_without_first_row_count();
    let result = host.result(&stamp, L2_ONLY_WORD);

    let (status, _) = host.deliver(&result);

    assert_eq!(status, crate::LxStatus::StaleResult);
    assert!(host.inner().l2_overlay.is_none());
    assert!(!host.inner().first_row_count_is_reported());
}

#[test]
fn reported_first_row_count_scopes_dedupe_and_promotion_uses_the_full_baseline() {
    let host = Host::new();
    let source = committed_source(&host);
    // 完整基线里 `L2_ONLY_WORD` 出现在首行之后的位置。
    restore_full_baseline(&host);
    let inner = host.inner();
    let all: Vec<String> = inner
        .cached_candidate_snapshot
        .as_ref()
        .unwrap()
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    let index = all
        .iter()
        .position(|text| text == L2_ONLY_WORD)
        .expect("full baseline contains the L2-only word");
    assert!(index > 0, "fixture requires a non-first-row position");
    let generation = inner.generation;
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 1) },
        crate::LxStatus::Ok
    );

    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with(
        &stamp,
        L2_ONLY_WORD,
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let inner = host.inner();
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, L2_ONLY_WORD)],
    );
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);

    let inner = host.inner();
    let view = inner.l2_overlay.as_ref().expect("overlay published");
    // 首行只有 index==0 的词：同文但位于后页的 L1 候选**不**被去重。
    assert_eq!(view.result.replacement_candidates.len(), 1);
    assert_eq!(view.l1_prefix.len(), all.len());
    // promotion 目标在任意位置都有 index（不是仅首行内查找）。
    let promoted = inner.promoted_l2(generation).unwrap();
    assert_eq!(promoted.l1_index, Some(index as u32));
}

#[test]
fn set_first_row_count_discards_a_stale_publication_but_keeps_the_pending_request() {
    let host = Host::new();
    committed_source(&host);
    let _pending = host.prepare();
    let inner = host.inner();
    let generation = inner.generation;
    assert!(inner.l2_input.is_some());
    // 请求在飞：更新展示度量不能取消它。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 2) },
        crate::LxStatus::Ok
    );
    assert_eq!(host.inner().generation, generation);
    assert!(host.inner().first_row_count_is_reported());

    // 发布一次 overlay，然后改动首行度量：旧 token/decision 必须失效。
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    let view = inner.l2_overlay.as_ref().expect("overlay published");
    let token = view.token_ids[0];
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 1) },
        crate::LxStatus::Ok
    );

    let inner = host.inner();
    assert!(inner.l2_overlay.is_none());
    assert_eq!(inner.promoted_l2(generation).unwrap(), Default::default());
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out) },
        crate::LxStatus::StaleResult
    );
    assert!(out.is_null());
}

#[test]
fn repeat_reporting_the_same_first_row_keeps_the_published_overlay_selectable() {
    let host = Host::new();
    committed_source(&host);
    let generation = host.inner().generation;
    // 首次上报（此刻还没有 overlay）：纯度量。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 2) },
        crate::LxStatus::Ok
    );

    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    let (status, _) = host.deliver(&result);
    assert_eq!(status, crate::LxStatus::Ok);
    let inner = host.inner();
    let view = inner.l2_overlay.as_ref().expect("overlay published");
    let token = view.token_ids[0];

    // 幂等重报：Swift 每次 render 都会上报同一个首行条数，不能清掉已发布 token。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 2) },
        crate::LxStatus::Ok
    );
    let inner = host.inner();
    assert!(inner.l2_overlay.is_some());
    assert_eq!(inner.l2_overlay.as_ref().unwrap().token_ids[0], token);

    // token 仍然可选：报告重复不能把它变成失效 token。
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out) },
        crate::LxStatus::Ok
    );
    let frame = unsafe { &*out };
    let commit = unsafe {
        std::str::from_utf8(core::slice::from_raw_parts(
            frame.commit.ptr,
            frame.commit.len as usize,
        ))
    }
    .unwrap();
    assert_eq!(commit, L2_ONLY_WORD);
}

// ---- 生产 L2 语义上下文（`continuation_enabled` 已退役）----

/// 一个“空闲”宿主身份：revision 域全零，满足 `TrackBCEvent::validate` 的
/// `idle_identity` 要求；session/activation/client token 用于 `same_host`。
fn idle_track_bc_identity(generation: u64) -> ai::TrackBCIdentity {
    ai::TrackBCIdentity {
        session_id: 1,
        generation,
        request_id: 0,
        cohort_id: 0,
        client_token: 3,
        activation_token: 1,
        input_epoch: 1,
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

fn process_track_bc_event(
    host: &Host,
    identity: ai::TrackBCIdentity,
    payload: ai::TrackBCEventPayload,
    now_ms: u64,
) {
    let event = ai::TrackBCEvent {
        identity,
        now_ms,
        flags: 0,
        payload,
    };
    if let Err(error) = event.validate() {
        panic!(
            "track_bc event validate failed: {error:?} payload={:?}",
            event.payload
        );
    }
    host.inner().ai.runtime.process_track_bc(event, now_ms);
}

/// 以真实 `L1Commit{OwnCommit}` proof 建立 own-context 资格，再投一段有界短期 context。
fn establish_owned_context(host: &Host, identity: ai::TrackBCIdentity, text: &str) {
    process_track_bc_event(
        host,
        identity,
        ai::TrackBCEventPayload::L1Commit {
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
        1_000,
    );
    let mut context_identity = identity;
    context_identity.context_revision = 1;
    process_track_bc_event(
        host,
        context_identity,
        ai::TrackBCEventPayload::ContextChanged {
            context_revision: 1,
            context: ai::ContextRecord {
                segments: vec![ai::TrackBCContextSegment {
                    segment_id: 1,
                    text: text.into(),
                }],
            },
        },
        1_000,
    );
}

/// 配置 v2（`continuation_enabled` 恒为 false：该 flag 已退役）。
fn configure_v2(host: &Host, identity: crate::ai_abi::LxAiIdentity, config: &ai::L2ConfigV2) {
    let payload =
        crate::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(config.clone()))
            .unwrap();
    let event = LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: 1,
        identity,
        kind: 21,
        flags: 0,
        now_ms: 750,
        payload: bytes(&payload),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host.0, &event, &mut batch) },
        LxStatus::Ok
    );
    assert_eq!(host.inner().ai.runtime.track_b_v2_config(), Some(config));
}

fn activate_local_l2(host: &Host, tail_slots: u32) -> ai::TrackBCIdentity {
    // The fixture has already typed its composition into the engine. Replay the
    // activation one generation earlier so KeyInput owns that same composition.
    let generation = host.inner().engine.l2_registration_stamp().generation;
    let identity = idle_track_bc_identity(generation.checked_sub(1).unwrap());
    let lx_identity = crate::ai_host::to_lx_identity(identity);
    let mut activate = 1u32.to_le_bytes().to_vec();
    activate.extend_from_slice(&identity.activation_token.to_le_bytes());
    activate.extend_from_slice(&identity.client_token.to_le_bytes());
    activate.extend_from_slice(&identity.session_id.to_le_bytes());
    assert_eq!(
        process_wire_effects(host, lx_identity, 9, 0, &activate).0,
        LxStatus::Ok
    );
    configure_v2(
        host,
        lx_identity,
        &ai::L2ConfigV2 {
            config_revision: 1,
            capability_revision: 1,
            ai_enabled: true,
            mode: ai::L2ProviderMode::Local,
            continuation_enabled: false,
            tail_slots,
            cloud_policy: 1,
            consent_revision: 1,
            cloud_ready: false,
            local_model_identity: None,
        },
    );
    identity
}

struct DispatchedL2Request {
    identity: LxAiIdentity,
    stamp: L2RequestStamp,
}

impl DispatchedL2Request {
    fn capture(effect: &WireEffect, envelope: crate::ai_wire::L2RequestEnvelope) -> Self {
        let identity = effect.identity;
        let stamp = envelope.stamp;
        assert_eq!(u64::from(effect.arg0), envelope.request_id);
        assert_eq!(identity.request_id, envelope.request_id);
        assert_eq!(identity.request_id, stamp.request_id);
        assert_eq!(effect.arg1, envelope.generation);
        assert_eq!(identity.generation, envelope.generation);
        assert_eq!(identity.generation, stamp.generation);
        Self { identity, stamp }
    }
}

fn dispatch_initial_local_l2(
    host: &Host,
    identity: ai::TrackBCIdentity,
) -> (ai::TrackBCIdentity, DispatchedL2Request, WireEffect) {
    let generation = identity.generation;
    let key_identity = ai::TrackBCIdentity {
        generation: generation + 1,
        input_epoch: identity.input_epoch + 1,
        ..identity
    };
    // 按键也走生产入口，让 host 注入 candidate_revision 后再由 timer 唤醒。
    let (status, key_effects) = process_wire_effects(
        host,
        crate::ai_host::to_lx_identity(key_identity),
        1,
        800,
        &wire_key_input_payload(key_identity.generation),
    );
    assert_eq!(status, LxStatus::Ok);
    assert!(
        !key_effects
            .iter()
            .any(|effect| effect.kind == crate::ai_wire::L2_REQUEST_KIND),
        "key input only registers the wake: {key_effects:?}"
    );
    let initial_wake = key_effects
        .iter()
        .find(|effect| effect.kind == 1 && effect.arg0 == 1)
        .expect("key input creates a debounce wake");
    let initial_deadline = initial_wake.arg1;
    let initial_token = wire_timer_token(&initial_wake.payload);
    let initial_identity = initial_wake.identity;
    assert_eq!(initial_deadline, 900);
    // 走生产导出路径：真实编码 Timer 事件 → run_event → wake → start_cloud_l2。
    let (status, first) = process_wire_effects(
        host,
        initial_identity,
        7,
        initial_deadline,
        &wire_debounce_payload(initial_deadline, initial_token),
    );
    assert_eq!(status, LxStatus::Ok);
    let first_request = first
        .iter()
        .find(|effect| effect.kind == crate::ai_wire::L2_REQUEST_KIND)
        .expect("initial debounce dispatches one L2 request");
    let first_envelope = crate::ai_wire::decode_l2_request(&first_request.payload).unwrap();
    assert!(
        !first_envelope.payload.timing_eligible,
        "first dispatch has not paused 500ms yet"
    );
    let request = DispatchedL2Request::capture(first_request, first_envelope);
    let follow = first
        .into_iter()
        .find(|effect| effect.kind == 1 && effect.arg0 == 1)
        .expect("the ineligible first request arms exactly one follow-up");
    assert_eq!(follow.arg1, 1300);
    assert_eq!(host.inner().ai.runtime.track_bc_awaiting_snapshot(), None);

    (key_identity, request, follow)
}

fn dispatch_local_l2_follow_up(
    host: &Host,
    identity: ai::TrackBCIdentity,
) -> (
    ai::TrackBCIdentity,
    DispatchedL2Request,
    DispatchedL2Request,
) {
    let (key_identity, first, follow) = dispatch_initial_local_l2(host, identity);
    let second = dispatch_follow_up(host, key_identity, &first, follow);
    (key_identity, first, second)
}

fn dispatch_follow_up(
    host: &Host,
    key_identity: ai::TrackBCIdentity,
    first: &DispatchedL2Request,
    follow: WireEffect,
) -> DispatchedL2Request {
    // 生产 timer 再次唤醒 → 第二次派发，且停顿已满 500ms。
    let follow_token = wire_timer_token(&follow.payload);
    let (status, second) = process_wire_effects(
        host,
        follow.identity,
        7,
        follow.arg1,
        &wire_debounce_payload(follow.arg1, follow_token),
    );
    assert_eq!(status, LxStatus::Ok);
    let second_request = second
        .iter()
        .find(|effect| effect.kind == crate::ai_wire::L2_REQUEST_KIND)
        .expect("follow-up timer dispatches the second L2 request");
    let second_envelope = crate::ai_wire::decode_l2_request(&second_request.payload).unwrap();
    assert!(
        second_envelope.payload.timing_eligible,
        "500ms pause makes the second request timing-eligible"
    );
    assert!(
        second_envelope.request_id > first.stamp.request_id,
        "each dispatch gets a unique request id"
    );
    assert!(
        !second.iter().any(|effect| effect.kind == 1),
        "a timing-eligible dispatch arms no third wake: {second:?}"
    );
    assert_eq!(host.inner().ai.runtime.track_bc_awaiting_snapshot(), None);

    assert_eq!(second_envelope.stamp.generation, key_identity.generation);
    assert_eq!(
        first.stamp.registration_stamp(),
        second_envelope.stamp.registration_stamp(),
        "the real follow-up retains the original composition"
    );
    DispatchedL2Request::capture(second_request, second_envelope)
}

#[test]
fn secure_reset_suppresses_a_fresh_debounce_after_the_follow_up() {
    let host = Host::new();
    let identity = activate_local_l2(&host, 2);
    dispatch_local_l2_follow_up(&host, identity);
    // secure reset 撤销新 cohort：其初始 timer 不再派发，也不 follow-up。
    let next_generation = identity.generation + 2;
    let next_identity = ai::TrackBCIdentity {
        generation: next_generation,
        input_epoch: identity.input_epoch + 2,
        ..identity
    };
    let (status, rekey) = process_wire_effects(
        &host,
        crate::ai_host::to_lx_identity(next_identity),
        1,
        1500,
        &wire_key_input_payload(next_generation),
    );
    assert_eq!(status, LxStatus::Ok);
    let fresh_wake = rekey
        .iter()
        .find(|effect| effect.kind == 1 && effect.arg0 == 1)
        .expect("a fresh key input creates a new debounce wake");
    assert_eq!(
        host.inner().ai.runtime.track_bc_cohort_created_ms(),
        Some(1500)
    );
    let (status, _) = process_wire_effects(
        &host,
        crate::ai_host::to_lx_identity(next_identity),
        11,
        1550,
        &wire_secure_payload(),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        host.inner().ai.runtime.track_bc_cohort_created_ms(),
        None,
        "secure reset accepts and clears the fresh cohort"
    );
    let (status, after_secure) = process_wire_effects(
        &host,
        fresh_wake.identity,
        7,
        fresh_wake.arg1,
        &wire_debounce_payload(fresh_wake.arg1, wire_timer_token(&fresh_wake.payload)),
    );
    assert_eq!(status, LxStatus::Ok);
    assert!(
        after_secure.is_empty(),
        "secure reset suppresses dispatch and follow-up: {after_secure:?}"
    );
}

#[test]
fn long_initial_span_is_timing_eligible_without_a_follow_up() {
    // 13 个音节超过 L2_SHORT_SYLLABLE_LIMIT：首次派发即合格，不再安排 500ms follow-up。
    let host = Host::with_keys("haohaohaohaohaohaohaohaohaohaohaohaohao");
    let generation = host.inner().engine.l2_registration_stamp().generation;
    let identity = idle_track_bc_identity(generation);
    process_track_bc_event(
        &host,
        identity,
        ai::TrackBCEventPayload::Activate {
            activation_token: identity.activation_token,
            client_token: identity.client_token,
            session_id: identity.session_id,
        },
        0,
    );
    let mut lx_identity = host.inner().ai.last_identity();
    lx_identity.session_id = identity.session_id;
    lx_identity.generation = generation;
    lx_identity.client_token = identity.client_token;
    lx_identity.activation_token = identity.activation_token;
    lx_identity.input_epoch = identity.input_epoch;
    host.inner().ai.set_last_identity(lx_identity);
    configure_v2(
        &host,
        lx_identity,
        &ai::L2ConfigV2 {
            config_revision: 1,
            capability_revision: 1,
            ai_enabled: true,
            mode: ai::L2ProviderMode::Local,
            continuation_enabled: false,
            tail_slots: 2,
            cloud_policy: 1,
            consent_revision: 1,
            cloud_ready: false,
            local_model_identity: None,
        },
    );
    let key_identity = ai::TrackBCIdentity {
        generation: generation + 1,
        input_epoch: identity.input_epoch + 1,
        ..identity
    };
    let (status, key_effects) = process_wire_effects(
        &host,
        crate::ai_host::to_lx_identity(key_identity),
        1,
        800,
        &wire_key_input_payload(key_identity.generation),
    );
    assert_eq!(status, LxStatus::Ok);
    let wake = key_effects
        .iter()
        .find(|effect| effect.kind == 1 && effect.arg0 == 1)
        .expect("key input creates a debounce wake");
    let (status, first) = process_wire_effects(
        &host,
        wake.identity,
        7,
        wake.arg1,
        &wire_debounce_payload(wake.arg1, wire_timer_token(&wake.payload)),
    );
    assert_eq!(status, LxStatus::Ok);
    let request = first
        .iter()
        .find(|effect| effect.kind == crate::ai_wire::L2_REQUEST_KIND)
        .expect("long initial span dispatches immediately");
    let envelope = crate::ai_wire::decode_l2_request(&request.payload).unwrap();
    assert!(
        envelope.payload.timing_eligible,
        "more than twelve syllables is timing-eligible on the first dispatch"
    );
    assert!(
        !first.iter().any(|effect| effect.kind == 1),
        "a long initial span arms no follow-up: {first:?}"
    );
    assert_eq!(host.inner().ai.runtime.track_bc_awaiting_snapshot(), None);
}

#[test]
fn retired_continuation_flag_still_carries_owned_context() {
    let host = Host::new();
    let generation = host.inner().engine.l2_registration_stamp().generation;
    let identity = idle_track_bc_identity(generation);
    process_track_bc_event(
        &host,
        identity,
        ai::TrackBCEventPayload::Activate {
            activation_token: identity.activation_token,
            client_token: identity.client_token,
            session_id: identity.session_id,
        },
        0,
    );

    let mut lx_identity = host.inner().ai.last_identity();
    lx_identity.session_id = identity.session_id;
    lx_identity.generation = generation;
    lx_identity.client_token = identity.client_token;
    lx_identity.activation_token = identity.activation_token;
    lx_identity.input_epoch = identity.input_epoch;
    host.inner().ai.set_last_identity(lx_identity);

    let config = ai::L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: ai::L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 0,
        consent_revision: 1,
        cloud_ready: false,
        local_model_identity: None,
    };
    configure_v2(&host, lx_identity, &config);

    establish_owned_context(&host, identity, "明天开会");

    let _ = host
        .inner()
        .start_cloud_l2(identity, 1_000)
        .expect("start_cloud_l2");
    let bound = host.inner().l2_input.as_ref().expect("bound input");
    let request = &bound.input;
    assert_eq!(
        request.payload().association_mode,
        AssociationMode::Enabled,
        "context 存在 ⇒ 冻结 wire 上仍上报 Enabled（仅表示 context-present）"
    );
    assert_eq!(request.request().association_mode, AssociationMode::Enabled);
    let context = request
        .payload()
        .context
        .as_ref()
        .expect("已授权的本会话 context 必须随请求上行");
    assert_eq!(context.segments.len(), 1);
    assert_eq!(context.segments[0].text, "明天开会");
    assert_eq!(
        request.request().context_revision,
        host.inner().engine.l2_registration_stamp().context_revision
    );

    // 响应不变性（associations 恒空、L1 完整）由既有回归覆盖：本测试只钉住
    // “context 已授权就上行、无需 continuation 开关”这一条。
}

#[test]
fn absent_context_keeps_l1_without_requiring_context() {
    let host = Host::new();
    let request = host.dispatch(host.envelope());
    host.inner()
        .set_first_row_count(host.inner().generation, 2)
        .unwrap();
    assert!(request.payload.context.is_none());
    assert_eq!(
        request.payload.association_mode,
        AssociationMode::DisabledWithoutContext
    );
    assert_eq!(
        request.stamp.association_mode,
        AssociationMode::DisabledWithoutContext
    );
    let result = host.result(&request.stamp, L2_ONLY_WORD);
    assert!(result.associations.is_empty());
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let frame = host.inner().publish().unwrap();
    assert!(
        unsafe { (*frame).candidate_count } > 0,
        "没有 context 也必须给出完整 L1"
    );
}

// MARK: - L2 promotion 执行链（统一投影表：apply / select / nav / count）

/// 跑完一次**真实** gate 流程：committed source → 投递请求 → 带 decision 的 result →
/// 注入校准 + 明确声明的 measured 风险证据 → deliver。
///
/// 生产链路只少最后一步的「显式测量声明」（`set_l2_promotion_calibration_measured`
/// 是 `cfg(test)`，生产的三个风险维度恒为 `Unmeasured`，因此 production promotion
/// 整体不可达）。
fn kick_promotion(host: &Host, target: &str) {
    let target: &'static str = Box::leak(target.to_owned().into_boxed_str());
    let source = committed_source(host);
    let stamp = host.prepare();
    let claim = promote_claim(&stamp, target, "hao", &source);
    // 这里故意带一个 L1 里没有的补充词，好让 overlay 非空：本 helper 只用来测
    // **带 supplement** 的形状。零 supplement 的 promote-only 路径由
    // `promote_only_*` 系列用例覆盖（它们不依赖任何 dummy 词）。
    let result = host.result_with(&stamp, L2_ONLY_WORD, Some(claim));
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    host.inner().set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, target)],
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
}

/// 待应用项的 `(display_revision, stable_id)`。
fn pending_ids(host: &Host) -> (u64, u64) {
    let inner = host.inner();
    let pending = inner
        .l2_pending_promotion
        .as_ref()
        .expect("a pending promotion");
    (pending.display_revision, pending.stable_id)
}

/// 投影表口径的展示文本（frame 用的同一来源）。
fn projected_texts(host: &Host) -> Vec<String> {
    let inner = host.inner();
    let total = inner.display_total().unwrap();
    inner
        .display_window(0, total)
        .unwrap()
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect()
}

/// 原始 L1 基线文本（candidateSnapshot / digest 的来源，永不重排）。
fn baseline_texts(host: &Host) -> Vec<String> {
    let inner = host.inner();
    inner
        .l2_snapshot()
        .unwrap()
        .candidates()
        .iter()
        .map(|candidate| candidate.text().to_owned())
        .collect()
}

fn apply_pending(host: &Host) {
    let inner = host.inner();
    let generation = inner.generation;
    let (revision, stable_id) = pending_ids(host);
    assert!(
        inner
            .apply_l2_promotion(generation, revision, stable_id)
            .is_ok(),
        "apply must succeed on a fully verified pending promotion"
    );
}

/// 第一个（非首位）既有候选文本，用于「任意位置 → 首槽」。
fn second_l1_text(host: &Host) -> String {
    let inner = host.inner();
    let texts = baseline_texts(host);
    assert!(texts.len() >= 2, "fixture needs at least two L1 candidates");
    let _ = inner;
    texts[1].clone()
}

#[test]
fn l1_non_first_target_moves_to_front_and_keeps_relative_order() {
    let host = Host::new();
    let target = second_l1_text(&host);
    let baseline = baseline_texts(&host);
    kick_promotion(&host, &target);
    let inner = host.inner();
    assert_eq!(
        inner.promoted_l2(inner.generation).unwrap().l1_index,
        Some(1),
        "the gate must report the真实 baseline index"
    );
    apply_pending(&host);
    let texts = projected_texts(&host);
    assert_eq!(texts[0], target, "target becomes the first slot");
    // 完整原 L1：只搬走目标、其余相对次序不变、无复制。
    let mut expected: Vec<String> = baseline.iter().filter(|t| **t != target).cloned().collect();
    expected.insert(0, target.clone());
    let l1_only: Vec<String> = texts
        .iter()
        .filter(|t| baseline.contains(t))
        .cloned()
        .collect();
    assert_eq!(l1_only, expected, "完整原 L1 只搬走目标、其余相对次序不变");
    assert!(
        host.inner().l2_projection.as_ref().unwrap().slots[0].ai_promoted,
        "首槽携带 AI 确认标记"
    );
}

#[test]
fn first_slot_target_has_no_duplicate_copy() {
    let host = Host::new();
    let baseline = baseline_texts(&host);
    let target = baseline[0].clone();
    kick_promotion(&host, &target);
    apply_pending(&host);
    let texts = projected_texts(&host);
    assert_eq!(texts[0], target);
    assert_eq!(
        texts.iter().filter(|text| **text == target).count(),
        1,
        "目标已首时不得出现第二份副本"
    );
    // 主投影 == 完整的原 L1 基线（目标稳定去重移首），既不短也不长。
    assert_eq!(texts, baseline, "L1 完整、稳定序、无 supplement、无重复");
}

/// 契约：L1 目标的 promotion **不把任何 L2 token 塞进主投影**，普通 L1 分页的条数
/// 与页边界都不因 supplement 变化；未 promote 的 token 仍留在 overlay 专属域。
#[test]
fn supplement_token_stays_out_of_the_main_projection() {
    let host = Host::new();
    let baseline = baseline_texts(&host);
    let target = baseline[0].clone();
    kick_promotion(&host, &target);
    let overlay_token = host.inner().overlay_token_ids()[0];
    apply_pending(&host);
    let inner = host.inner();
    let projection = inner.l2_projection.as_ref().expect("installed").clone();
    assert_eq!(
        projection.slots.len(),
        baseline.len(),
        "主表长度恒等于原 L1 基线长度（追加契约，不是扩容）"
    );
    assert!(
        projection.slots.iter().all(|slot| slot.target
            != crate::host::l2_promotion::SlotTarget::L2Token {
                token_id: overlay_token
            }),
        "L1 目标的主表里不得出现任何 L2 token"
    );
    let texts = projected_texts(&host);
    assert_eq!(texts, baseline);
    assert!(!texts.contains(&L2_ONLY_WORD.to_string()));
    // 普通 L1 分页：page_size=2，第一页仍是原基线前两条。
    assert_eq!(inner.display_total().unwrap(), baseline.len());
    let page: Vec<String> = inner
        .display_window(0, 2)
        .unwrap()
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    assert_eq!(page, baseline[..2].to_vec());
    // 未 promote 的 token 仍可经 select_l2_candidate 独立提交（overlay 专属域还在）。
    let generation = inner.generation;
    let host_ptr = host.0;
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(
                host_ptr,
                overlay_token,
                generation,
                &mut out,
            )
        },
        crate::LxStatus::Ok
    );
    let frame = unsafe { &*out };
    assert_eq!(frame.commit.len as usize, L2_ONLY_WORD.len());
    // 默认不学习：这次提交不会把该词抬成 "hao" 的首选。
    let inner = host.inner();
    for key in b"hao" {
        inner.engine.handle(engine::KeyEvent::Char(*key));
    }
    let order: Vec<String> = inner
        .engine
        .candidates(0, 5)
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    assert_eq!(
        order.first().map(String::as_str),
        Some(baseline[0].as_str())
    );
}

#[test]
fn configured_tail_slots_keep_the_same_l1_order_without_promotion() {
    let mut original = None;
    for tail_slots in [1, 2] {
        let host = Host::new();
        hide_l2_only_words(&host);
        let baseline = baseline_texts(&host);
        assert_eq!(original.get_or_insert_with(|| baseline.clone()), &baseline);
        let identity = activate_local_l2(&host, tail_slots);
        let (_, _, DispatchedL2Request { identity, stamp }) =
            dispatch_local_l2_follow_up(&host, identity);
        let generation = host.inner().generation;
        assert_eq!(
            unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 2) },
            LxStatus::Ok
        );
        let words = [L2_ONLY_WORD, SECOND_L2_ONLY_WORD];
        let result = host.result_with_words(&stamp, &words, None);
        assert_eq!(result.replacement_candidates.len(), words.len());
        assert_eq!(
            host.deliver_with_identity_at(&result, identity, 1320).0,
            LxStatus::Ok
        );
        let inner = host.inner();
        let overlay = inner
            .l2_overlay
            .as_ref()
            .expect("ordinary supplements are published");
        let count = tail_slots as usize;
        assert_eq!(overlay.token_ids.len(), count);
        assert_eq!(
            overlay
                .result
                .replacement_candidates
                .iter()
                .map(|candidate| candidate.text.as_str())
                .collect::<Vec<_>>(),
            words[..count]
        );
        assert_eq!(overlay.append_index as usize, baseline.len());
        assert_eq!(
            overlay.l1_prefix,
            (0..baseline.len() as u32).collect::<Vec<_>>()
        );
        assert!(overlay.displaced_l1.is_empty());
        assert!(!inner.promotion_pending());
        assert!(inner.l2_projection.is_none());
        assert_eq!(projected_texts(&host), baseline);
    }
}

/// 两个真实 supplement（overlay 满 1–2 额外槽）+ 其中一个被 promote：主表只多出**它
/// 自己**，另一个既不被塞进普通 slots、也不丢失，仍走 `select_l2_candidate` 独立提交。
#[test]
fn promoted_token_does_not_swallow_the_other_supplements() {
    let host = Host::new();
    let source = committed_source(&host);
    hide_l2_only_words(&host);
    let baseline = baseline_texts(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let stamp = host.prepare();
    let result = host.result_with_words(
        &stamp,
        &[L2_ONLY_WORD, SECOND_L2_ONLY_WORD],
        Some(promote_claim(&stamp, L2_ONLY_WORD, "hao", &source)),
    );
    let inner = host.inner();
    inner.set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, L2_ONLY_WORD)],
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let inner = host.inner();
    let tokens = inner.overlay_token_ids();
    assert_eq!(tokens.len(), 2, "overlay 的 1–2 个额外槽都在");
    apply_pending(&host);
    let inner = host.inner();
    let projection = inner.l2_projection.as_ref().expect("installed").clone();
    assert_eq!(
        projection.slots.len(),
        baseline.len() + 1,
        "主表 = promoted token + 完整原 L1（追加契约）"
    );
    assert!(projection.slots[0].ai_promoted);
    let l2_slots: Vec<u64> = projection
        .slots
        .iter()
        .filter_map(|slot| match slot.target {
            crate::host::l2_promotion::SlotTarget::L2Token { token_id } => Some(token_id),
            crate::host::l2_promotion::SlotTarget::L1 { .. } => None,
        })
        .collect();
    assert_eq!(
        l2_slots,
        vec![tokens[0]],
        "主表只允许出现被 promote 的那一个 token"
    );
    let l1_order: Vec<u32> = projection
        .slots
        .iter()
        .filter_map(|slot| match slot.target {
            crate::host::l2_promotion::SlotTarget::L1 { base_index } => Some(base_index),
            crate::host::l2_promotion::SlotTarget::L2Token { .. } => None,
        })
        .collect();
    assert_eq!(
        l1_order,
        (0..u32::try_from(baseline.len()).unwrap()).collect::<Vec<u32>>(),
        "L1 完整、稳定序、不丢不重复"
    );
    let texts = projected_texts(&host);
    assert_eq!(texts[0], L2_ONLY_WORD);
    assert_eq!(texts[1..], baseline[..]);
    assert!(!texts.contains(&SECOND_L2_ONLY_WORD.to_string()));
    // 普通 L1 分页不因 supplement 缩水：总数 = 基线 + 1，第二页仍连续。
    assert_eq!(inner.display_total().unwrap(), baseline.len() + 1);
    let page: Vec<String> = inner
        .display_window(2, 4)
        .unwrap()
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    assert_eq!(page, baseline[1..3].to_vec());
    // 另一个未 promote 的 token 仍然可提交，且与被 promote 的不冲突。
    let generation = inner.generation;
    let host_ptr = host.0;
    let mut out: *const crate::abi::LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host_ptr, tokens[1], generation, &mut out)
        },
        crate::LxStatus::Ok
    );
    let frame = unsafe { &*out };
    assert_eq!(frame.commit.len as usize, SECOND_L2_ONLY_WORD.len());
    // 默认不学习：提交过的 supplement 不会成为 "hao" 的首选。
    let inner = host.inner();
    for key in b"hao" {
        inner.engine.handle(engine::KeyEvent::Char(*key));
    }
    let order: Vec<String> = inner
        .engine
        .candidates(0, 5)
        .iter()
        .map(|candidate| inner.engine.resolve(&candidate.text).to_owned())
        .collect();
    assert_eq!(
        order.first().map(String::as_str),
        Some(baseline[0].as_str())
    );
}

/// 真实 C ABI 边界回归：L2 token 目标的投影主表长度是 N+1，末槽（start = N）
/// 必须经 `lx_host_set_view` / `lx_host_query_slice` 正常可达，N+1 越界必须拒绝且零
/// mutation；最后用该槽的 stable id 走 `lx_host_select_l2_promotion_target` 提交原 L1
/// 末候选，确认 stable id 映射正确。
#[test]
fn l2_token_projection_tail_is_addressable_via_real_abi() {
    use crate::abi::*;
    let host = Host::with_dictionary("hao", "好\thao\t8000\n浩\thao\t400\n号\thao\t300\n");
    let baseline = baseline_texts(&host);
    let n = baseline.len();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    assert_eq!(inner.display_total().unwrap(), n + 1);
    let generation = inner.generation;
    let (revision, last_stable, last_target) = {
        let projection = inner.l2_projection.as_ref().expect("installed");
        assert!(matches!(
            projection.slots[0].target,
            crate::host::l2_promotion::SlotTarget::L2Token { .. }
        ));
        let last = projection.slots.last().expect("tail slot");
        (projection.display_revision, last.stable_id, last.target)
    };

    // 末槽精确视窗：start/highlight 都是 N（原实现按 L1 基线 N 校验会误拒）。
    let mut out: *const LxFrame = ptr::null();
    let view = LxViewRequest {
        size: size_of::<LxViewRequest>() as u32,
        version: crate::abi::LX_ABI_VERSION,
        expected_generation: generation,
        start: n as u32,
        highlight: n as u32,
        flags: 0,
        reserved0: 0,
    };
    assert_eq!(
        unsafe { crate::host::lx_host_set_view(host.0, &view, &mut out) },
        LxStatus::Ok
    );
    let frame = unsafe { &*out };
    assert_eq!(frame.window_start as usize, n);
    assert_eq!(frame.highlight as usize, n);
    assert_eq!(frame.candidate_count, 1);
    let candidate = unsafe { &*frame.candidates_ptr };
    let text =
        unsafe { core::slice::from_raw_parts(candidate.text.ptr, candidate.text.len as usize) };
    assert_eq!(text, baseline[n - 1].as_bytes());

    // slice 走同一展示表：total = N+1，末槽文本等于原 L1 最后一条。
    let generation = host.inner().generation;
    let mut slice_out: *const LxSliceResult = ptr::null();
    let slice_req = LxSliceRequest {
        size: size_of::<LxSliceRequest>() as u32,
        version: crate::abi::LX_ABI_VERSION,
        expected_generation: generation,
        start: n as u32,
        limit: 1,
        flags: 0,
        reserved0: 0,
    };
    assert_eq!(
        unsafe { crate::host::lx_host_query_slice(host.0, &slice_req, &mut slice_out) },
        LxStatus::Ok
    );
    let slice = unsafe { &*slice_out };
    assert_eq!(slice.total as usize, n + 1);
    assert_eq!(slice.actual_start as usize, n);
    assert_eq!(slice.count, 1);
    let item = unsafe { &*slice.items };
    let text = unsafe { core::slice::from_raw_parts(item.text.ptr, item.text.len as usize) };
    assert_eq!(text, baseline[n - 1].as_bytes());

    // N+1 越界：拒绝且 window_start / highlight / generation / 投影全部不变。
    let before = {
        let inner = host.inner();
        (
            inner.generation,
            inner.window_start,
            inner.highlight,
            inner.display_total().unwrap(),
            inner
                .l2_projection
                .as_ref()
                .map(|projection| projection.slots.len()),
        )
    };
    let bad = LxViewRequest {
        expected_generation: generation,
        start: (n + 1) as u32,
        highlight: (n + 1) as u32,
        ..view
    };
    let mut bad_out: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::host::lx_host_set_view(host.0, &bad, &mut bad_out) },
        LxStatus::InvalidArgument
    );
    assert!(bad_out.is_null());
    let after = {
        let inner = host.inner();
        (
            inner.generation,
            inner.window_start,
            inner.highlight,
            inner.display_total().unwrap(),
            inner
                .l2_projection
                .as_ref()
                .map(|projection| projection.slots.len()),
        )
    };
    assert_eq!(after, before, "失败必须零 mutation");

    // stable id 选择：末槽 unmodified 目标就是原 L1 最后一条；这里按该槽自己的
    // base_index 从 Engine 取期望文本（fixture 的 candidate override 只约束展示基线，
    // 不改变 Engine 自身下标空间）。
    let expected_commit = {
        let crate::host::l2_promotion::SlotTarget::L1 { base_index } = last_target else {
            panic!("tail slot of an L2-token projection must be an L1 slot");
        };
        let inner = host.inner();
        let all = inner.engine.candidates(0, usize::MAX);
        let candidate = all.get(base_index as usize).expect("tail base candidate");
        inner.engine.resolve(&candidate.text).to_owned()
    };
    let mut selected: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_promotion_target(
                host.0,
                generation,
                revision,
                last_stable,
                &mut selected,
            )
        },
        LxStatus::Ok
    );
    let frame = unsafe { &*selected };
    let commit =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(commit, expected_commit.as_bytes());
}

/// L1 目标的投影主表长度恒为 N：末位合法下标是 N-1，start = N 必须按越界拒绝，
/// 同样零 mutation。
#[test]
fn l1_target_projection_total_stays_baseline_and_rejects_start_n() {
    use crate::abi::*;
    let host = Host::new();
    let baseline = baseline_texts(&host);
    let n = baseline.len();
    let target = baseline[0].clone();
    kick_promotion(&host, &target);
    apply_pending(&host);
    let inner = host.inner();
    assert_eq!(inner.display_total().unwrap(), n);
    let generation = inner.generation;
    let before = (
        inner.generation,
        inner.window_start,
        inner.highlight,
        inner.display_total().unwrap(),
        inner
            .l2_projection
            .as_ref()
            .map(|projection| projection.slots.len()),
    );
    let view = LxViewRequest {
        size: size_of::<LxViewRequest>() as u32,
        version: crate::abi::LX_ABI_VERSION,
        expected_generation: generation,
        start: n as u32,
        highlight: n as u32,
        flags: 0,
        reserved0: 0,
    };
    let mut out: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::host::lx_host_set_view(host.0, &view, &mut out) },
        LxStatus::InvalidArgument
    );
    assert!(out.is_null());
    let inner = host.inner();
    let after = (
        inner.generation,
        inner.window_start,
        inner.highlight,
        inner.display_total().unwrap(),
        inner
            .l2_projection
            .as_ref()
            .map(|projection| projection.slots.len()),
    );
    assert_eq!(after, before, "失败必须零 mutation");
}

/// installed promotion 投影在合法首行度量更新下必须原样保留：`apply` 之后的首次
/// render 常会以新的 count 回调，不能把刚安装的首词/稳定 id 丢掉。合法校验（stale、
/// 0、越界）仍然先执行。
#[test]
fn installed_projection_survives_a_different_first_row_count_report() {
    use crate::abi::*;
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let generation = inner.generation;
    let total = inner.display_total().unwrap();
    let before = inner.l2_promotion_snapshot(generation).unwrap();
    assert!(before.slots[0].ai_promoted);
    assert!(matches!(
        before.slots[0].target,
        crate::host::l2_promotion::SlotTarget::L2Token { .. }
    ));
    let stable_ids: Vec<u64> = before.slots.iter().map(|slot| slot.stable_id).collect();

    // 合法校验不能被跳过：0 / 越界 / stale 全部拒绝，且投影不变。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 0) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_set_first_row_count(
                host.0,
                generation,
                u32::try_from(total).unwrap() + 1,
            )
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation + 1, 1) },
        LxStatus::StaleResult
    );
    let rejected = host.inner().l2_promotion_snapshot(generation).unwrap();
    assert_eq!(rejected.display_revision, before.display_revision);
    assert_eq!(
        rejected
            .slots
            .iter()
            .map(|slot| slot.stable_id)
            .collect::<Vec<_>>(),
        stable_ids
    );

    // apply 时记录的首行是 2；新的不同合法 count 只更新度量，不丢投影。
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 1) },
        LxStatus::Ok
    );
    let inner = host.inner();
    assert_eq!(inner.generation, generation, "首行度量不改 generation");
    assert!(inner.first_row_count_is_reported());
    let after = inner.l2_promotion_snapshot(generation).unwrap();
    assert_eq!(after.display_revision, before.display_revision);
    assert_eq!(after.promoted_stable_id, before.promoted_stable_id);
    assert_eq!(
        after
            .slots
            .iter()
            .map(|slot| slot.stable_id)
            .collect::<Vec<_>>(),
        stable_ids,
        "稳定 id 表不得因首行度量变化而重建"
    );
    assert!(after.slots[0].ai_promoted);
    assert!(matches!(
        after.slots[0].target,
        crate::host::l2_promotion::SlotTarget::L2Token { .. }
    ));

    // promoted 首词仍可经统一投影选择上屏。
    let mut out: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_promotion_target(
                host.0,
                generation,
                after.display_revision,
                after.promoted_stable_id,
                &mut out,
            )
        },
        LxStatus::Ok
    );
    let frame = unsafe { &*out };
    let commit =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(commit, L2_ONLY_WORD.as_bytes());
}

#[test]
fn apply_is_at_most_once_and_stale_payloads_are_rejected() {
    let host = Host::new();
    let target = second_l1_text(&host);
    kick_promotion(&host, &target);
    let inner = host.inner();
    let generation = inner.generation;
    let (revision, stable_id) = pending_ids(&host);
    // 旧 display revision / 旧 stable id：同 generation 也必须拒绝，且无副作用。
    assert_eq!(
        inner
            .apply_l2_promotion(generation, revision + 1, stable_id)
            .err(),
        Some(LxStatus::StaleResult)
    );
    assert_eq!(
        inner
            .apply_l2_promotion(generation, revision, stable_id + 1)
            .err(),
        Some(LxStatus::StaleResult)
    );
    assert!(inner.l2_projection.is_none());
    assert!(inner.l2_pending_promotion.is_some());
    assert!(
        inner
            .apply_l2_promotion(generation, revision, stable_id)
            .is_ok()
    );
    let slots = inner.l2_projection.as_ref().unwrap().slots.clone();
    // 第二次 apply（同一 payload）必须被拒绝且不改状态。
    assert_eq!(
        inner
            .apply_l2_promotion(generation, revision, stable_id)
            .err(),
        Some(LxStatus::StaleResult)
    );
    assert_eq!(
        inner.l2_projection.as_ref().unwrap().slots,
        slots,
        "重复 apply 不得改动已安装的投影"
    );
}

#[test]
fn selecting_an_l1_slot_commits_through_the_normal_path() {
    let host = Host::new();
    let target = second_l1_text(&host);
    kick_promotion(&host, &target);
    apply_pending(&host);
    let inner = host.inner();
    let generation = inner.generation;
    let revision = inner.l2_projection.as_ref().unwrap().display_revision;
    let slot = inner.l2_projection.as_ref().unwrap().slots[0];
    assert!(slot.ai_promoted);
    assert!(
        inner
            .select_projection_target_with_intent(
                generation,
                revision,
                slot.stable_id,
                engine::SelectionIntent::Passive
            )
            .is_ok()
    );
    assert_eq!(inner.engine.last_commit().unwrap().text, target);
    assert_eq!(
        inner.generation,
        generation + 1,
        "正常 Select 提交推进 generation"
    );
    assert!(
        inner.l2_projection.is_none(),
        "commit 后投影与 opaque id 一起被消费"
    );
}

#[test]
fn selecting_a_promoted_l2_token_commits_without_learning() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let generation = inner.generation;
    let revision = inner.l2_projection.as_ref().unwrap().display_revision;
    let slot = inner
        .l2_projection
        .as_ref()
        .unwrap()
        .slots
        .iter()
        .find(|slot| slot.target.is_token_slot())
        .copied()
        .expect("promoted token slot");
    assert!(slot.ai_promoted);
    assert!(
        inner
            .select_projection_target_with_intent(
                generation,
                revision,
                slot.stable_id,
                engine::SelectionIntent::Passive
            )
            .is_ok()
    );
    assert_eq!(inner.engine.last_commit().unwrap().text, L2_ONLY_WORD);
    // Engine 侧 token 一次性消费：投影已清，重复选择失败。
    assert!(inner.l2_projection.is_none());
    assert_eq!(
        inner
            .select_projection_target_with_intent(
                inner.generation,
                revision,
                slot.stable_id,
                engine::SelectionIntent::Passive
            )
            .err(),
        Some(LxStatus::StaleResult)
    );
}

#[test]
fn timeout_refuses_apply_and_reports_the_reason() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    let inner = host.inner();
    inner.last_event_ms = 10_000;
    if let Some(pending) = inner.l2_pending_promotion.as_mut() {
        pending.expires_at_ms = 5_000;
    }
    let generation = inner.generation;
    let readiness = inner.l2_promotion_readiness(generation).unwrap();
    assert_eq!(readiness.rejection, ai::PromotionRejection::Timeout.code());
    let (revision, stable_id) = pending_ids(&host);
    assert_eq!(
        inner
            .apply_l2_promotion(generation, revision, stable_id)
            .err(),
        Some(LxStatus::StaleResult)
    );
    assert!(inner.l2_projection.is_none());
}

#[test]
fn legacy_installed_order_conflicts_with_projection_apply() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    let inner = host.inner();
    // legacy mixed/v2 展示排序仍然与 promotion 互斥（不别名、不放宽）。
    inner.display_to_base = Some(vec![0]);
    let generation = inner.generation;
    let (revision, stable_id) = pending_ids(&host);
    assert_eq!(
        inner
            .apply_l2_promotion(generation, revision, stable_id)
            .err(),
        Some(LxStatus::StaleResult)
    );
    assert!(inner.l2_projection.is_none());
    inner.display_to_base = None;
}

#[test]
fn input_change_clears_projection_and_opaque_ids() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let revision = inner.l2_projection.as_ref().unwrap().display_revision;
    let generation = inner.generation;
    inner.invalidate_candidates();
    let inner = host.inner();
    assert!(inner.l2_projection.is_none());
    assert!(inner.l2_pending_promotion.is_none());
    assert_eq!(
        inner.l2_promotion_snapshot(inner.generation).err(),
        Some(LxStatus::StaleResult)
    );
    // 旧 revision 不会命中任何新表。
    assert_eq!(
        inner
            .select_projection_target_with_intent(
                generation,
                revision,
                1,
                engine::SelectionIntent::Passive
            )
            .err(),
        Some(LxStatus::StaleResult)
    );
}

#[test]
fn first_row_report_after_apply_is_idempotent() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let generation = inner.generation;
    let count = inner.reported_first_row.map_or(0, |(_, count)| count);
    assert!(count > 0, "apply 会写入当前投影的首行度量");
    assert!(
        inner.set_first_row_count(generation, count).is_ok(),
        "同 (generation, count) 上报必须幂等"
    );
    assert!(inner.projection_active(), "幂等上报不得清掉刚安装的投影");
    // 已安装投影是完整稳定表：真正的行数变化也只更新度量，投影与 token 继续有效
    // （Swift 在 apply 后首次 render 会以新 count 回调，不能造成首词闪烁）。
    let changed = if count > 1 { count - 1 } else { count + 1 };
    assert!((changed as usize) <= inner.display_total().unwrap());
    assert!(inner.set_first_row_count(generation, changed).is_ok());
    assert!(
        inner.projection_active(),
        "已安装投影必须在新行数上报后保留"
    );
}

#[test]
fn readiness_reports_pending_then_installed() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    let inner = host.inner();
    let generation = inner.generation;
    let pending = inner.l2_promotion_readiness(generation).unwrap();
    assert_ne!(
        pending.flags & crate::ai_wire::l2_promotion_wire::FLAG_PENDING,
        0
    );
    assert_eq!(pending.rejection, 0, "可应用的 pending 不带拒绝原因");
    assert_eq!(pending.display_revision, pending_ids(&host).0);
    assert_eq!(pending.stable_id, pending_ids(&host).1);
    assert!(pending.target.is_some_and(|t| t.is_token_slot()));
    apply_pending(&host);
    let installed = host.inner().l2_promotion_readiness(generation).unwrap();
    assert_ne!(
        installed.flags & crate::ai_wire::l2_promotion_wire::FLAG_INSTALLED,
        0
    );
    assert_eq!(installed.display_revision, pending.display_revision);
    assert_eq!(installed.stable_id, pending.stable_id);
}

#[test]
fn space_and_digit_selection_use_the_same_table() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    // Space：首槽 = AI 确认的 L2 token，必须走统一表映射（不能假设 base 0）。
    let target = inner.selection_target(0).unwrap();
    assert!(target.is_token_slot());
    assert!(
        inner
            .commit_target_with_intent(target, engine::SelectionIntent::Passive)
            .is_ok()
    );
    assert_eq!(inner.engine.last_commit().unwrap().text, L2_ONLY_WORD);
    assert!(inner.l2_projection.is_none());
}

#[test]
fn digit_selection_uses_the_same_table() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let second = inner.l2_projection.as_ref().unwrap().slots[1];
    assert!(!second.target.is_token_slot());
    let expected = {
        let index = second.target.reference() as usize;
        let baseline = inner.l2_snapshot().unwrap();
        baseline.candidates()[index].text().to_owned()
    };
    let mapped = inner.selection_target(1).unwrap();
    assert_eq!(mapped, second.target);
    assert!(
        inner
            .commit_target_with_intent(mapped, engine::SelectionIntent::Passive)
            .is_ok()
    );
    assert_eq!(inner.engine.last_commit().unwrap().text, expected);
}

#[test]
fn enter_under_a_projection_stays_raw() {
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    apply_pending(&host);
    let inner = host.inner();
    let _ = inner.handle_key(engine::KeyEvent::Enter, false);
    // 原始 Enter 走 Engine 自己的 raw 提交（可能为空），绝不会变成 promotion 目标。
    assert!(
        inner
            .engine
            .last_commit()
            .is_none_or(|word| word.text != L2_ONLY_WORD),
        "原始 Enter 不得被 promotion 改写"
    );
    assert!(inner.l2_projection.is_none());
}

#[test]
fn l1_base_and_l2_token_domains_never_alias() {
    let host = Host::new();
    let target = second_l1_text(&host);
    kick_promotion(&host, &target);
    apply_pending(&host);
    let inner = host.inner();
    let baseline = inner.l2_snapshot().unwrap();
    let slots = inner.l2_projection.as_ref().unwrap().slots.clone();
    let token_ids = inner.overlay_token_ids();
    let l1_slots: Vec<_> = slots.iter().filter(|s| !s.target.is_token_slot()).collect();
    assert_eq!(
        l1_slots.len(),
        baseline.candidates().len(),
        "完整 L1 都在表里"
    );
    for slot in &l1_slots {
        assert_eq!(slot.target.kind_code(), 1);
        assert!((slot.target.reference() as usize) < baseline.candidates().len());
    }
    // 主投影里**没有** token 槽：L1 目标只重排 L1，其余 L2 token 留在 overlay 专属域。
    assert!(
        slots.iter().all(|slot| !slot.target.is_token_slot()),
        "L1 目标的追加契约主表不携带任何 L2 token"
    );
    assert!(
        !token_ids.is_empty(),
        "overlay 的额外槽依然存在，只是不在主投影里"
    );
    // opaque stable id 与任何 token id / base index 都不共用编号空间。
    let ids: Vec<u64> = slots.iter().map(|s| s.stable_id).collect();
    for id in &ids {
        assert!(ids.iter().filter(|other| *other == id).count() == 1);
    }
}

#[test]
fn promotion_abi_is_additive_and_fails_closed_without_a_promotion() {
    use crate::ai_wire::l2_promotion_wire::decode_readiness;
    let host = Host::new();
    let generation = host.inner().generation;
    let mut out = LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    };
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_l2_promotion_readiness(host.0, generation, &mut out) },
        LxStatus::Ok
    );
    let readiness = {
        let bytes = unsafe { core::slice::from_raw_parts(out.ptr, out.len as usize) };
        decode_readiness(bytes).unwrap()
    };
    assert_eq!(readiness.flags, 0, "没有 promotion 时一切为空");
    assert_eq!(readiness.rejection, 0);
    assert_eq!(readiness.display_revision, 0);
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_l2_promotion_readiness(host.0, generation + 1, &mut out) },
        LxStatus::StaleResult
    );
    assert!(out.ptr.is_null(), "失败时不残留旧借用");

    let mut frame: *const crate::LxFrame = ptr::null();
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_apply_l2_promotion(host.0, generation, 1, 1, &mut frame) },
        LxStatus::StaleResult
    );
    assert!(frame.is_null());
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_l2_promotion_snapshot(host.0, generation, &mut out) },
        LxStatus::StaleResult
    );
    assert!(out.ptr.is_null());
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_promotion_target(host.0, generation, 1, 1, &mut frame)
        },
        LxStatus::StaleResult
    );
    assert!(frame.is_null());
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_l2_promotion_readiness(host.0, generation, core::ptr::null_mut())
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_apply_l2_promotion(
                host.0,
                generation,
                1,
                1,
                core::ptr::null_mut(),
            )
        },
        LxStatus::InvalidArgument
    );
}

// ---- promote-only（零 supplement）：A/B 独立的核心回归 ----
//
// 生产 bug 回顾：旧 `prepare_l2_publication` 在 `if !overlay.has_l2() { return Ok(()) }`
// 处提前返回，于是「provider 一个补充词都没给」会连同 decision 一起被丢掉 —— 合法的
// promote-only claim 永远到不了 `ai::evaluate_promotion`。下面三个用例刻意**不**放任何
// `L2_ONLY_WORD` 之类的补充词：如果必须靠 dummy 词凑出非空 overlay 才能通过，那 bug
// 就还在。目标只能是既有 L1 候选。

/// 生产默认（calibration 未配置 + `RiskSignal::Unmeasured`）：fail-closed。
/// 零候选也**不能**变成“静默成功”或造出 token / pending。
#[test]
fn promote_only_without_calibration_is_refused_without_token_or_pending() {
    let host = Host::new();
    let source = committed_source(&host);
    let target: &'static str = Box::leak(source.clone().into_boxed_str());
    let baseline = baseline_texts(&host);
    let stamp = host.prepare();
    let claim = promote_claim(&stamp, target, "hao", &source);
    let result = host.empty_result_with(&stamp, Some(claim));
    assert!(
        result.replacement_candidates.is_empty(),
        "本用例必须零 supplement"
    );

    let (status, batch) = host.deliver(&result);
    assert_eq!(status, LxStatus::Ok, "零候选是合法投递，不是错误");
    let _ = batch;
    let inner = host.inner();
    assert!(inner.l2_overlay.is_none(), "零 supplement 不注册任何 token");
    assert!(
        inner.l2_pending_promotion.is_none(),
        "默认 gate 未配置 + 风险维度 Unmeasured 必须继续阻断 promote"
    );
    assert!(inner.l2_projection.is_none());
    let generation = inner.generation;
    let readiness = inner.l2_promotion_readiness(generation).unwrap();
    assert_eq!(
        readiness.flags, 0,
        "没有 gate 配置就没有 pending / installed"
    );
    assert_eq!(readiness.rejection, 0);
    // 合法 none / 零候选正常终止：L1 完全不受影响，仍可直接提交。
    assert_eq!(projected_texts(&host), baseline, "L1 展示与基线一致");
    assert!(inner.select_base(0).is_ok(), "L1 仍走正常提交路径");
}

/// 无法在本地证明的 promote 目标：拒绝，且不注册 token / 不留 pending。
#[test]
fn promote_only_unprovable_target_is_refused() {
    let host = Host::new();
    let source = committed_source(&host);
    let anchor: &'static str = Box::leak(source.clone().into_boxed_str());
    let baseline = baseline_texts(&host);
    let stamp = host.prepare();
    // 目标既不在 L1 里、本地也证明不了（拼音对不上）。
    let claim = promote_claim(&stamp, "鲟", "xun", &source);
    let result = host.empty_result_with(&stamp, Some(claim));
    host.inner().set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, anchor)],
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let inner = host.inner();
    assert!(inner.l2_overlay.is_none(), "失败不造 token");
    assert!(
        inner.l2_pending_promotion.is_none(),
        "证明不过的 promote 不能被登记为待应用"
    );
    assert_eq!(projected_texts(&host), baseline);
}

/// 主回归：零 supplement + 合法 promote-only → 真实 gate → readiness PENDING →
/// apply → 目标稳定在首槽（无重复）→ 原码 Space（Select）提交。
///
/// 同时固化给 Swift 的契约：空 overlay（kind 28、`token_ids` 为空）是“本次 L2 已终结，
/// 去读 readiness”的终止 payload，而不是“没有 effect”。
#[test]
fn promote_only_l1_target_with_zero_supplement_reaches_readiness_then_applies() {
    let host = Host::new();
    let source = committed_source(&host);
    let target: &'static str = Box::leak(source.clone().into_boxed_str());
    let baseline = baseline_texts(&host);
    let stamp = host.prepare();
    let claim = promote_claim(&stamp, target, "hao", &source);
    let result = host.empty_result_with(&stamp, Some(claim));
    assert!(
        result.replacement_candidates.is_empty(),
        "本用例必须零 supplement（否则测不到原来的提前退出）"
    );
    host.inner().set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(target, target)],
    );

    let (status, batch) = host.deliver(&result);
    assert_eq!(status, LxStatus::Ok);
    let inner = host.inner();
    // 1) 零 supplement：没有 token、没有 overlay 借用，但 decision 被真实解析过。
    assert!(inner.l2_overlay.is_none(), "零 supplement 不注册任何 token");
    assert!(
        inner.l2_pending_promotion.is_some(),
        "promote-only 的 claim 必须真正走到 gate 并留下 pending"
    );
    // 2) 终止 effect：现成的 kind 28 空 overlay，token_ids 为空、L1 前缀是完整基线。
    let batch = unsafe { &*batch };
    assert_eq!(batch.effect_count, 1);
    let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    assert_eq!(effect.kind, crate::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    assert!(view.token_ids.is_empty());
    assert!(
        view.result.replacement_candidates.is_empty(),
        "空 overlay 不得凭空补出候选"
    );
    assert_eq!(
        view.l1_prefix,
        (0..baseline.len() as u32).collect::<Vec<_>>(),
        "L1 前缀是完整基线且顺序不变"
    );
    assert!(view.displaced_l1.is_empty());
    assert_eq!(view.append_index, baseline.len() as u32);

    // 3) readiness：pending 可应用，无拒绝。
    let generation = inner.generation;
    let readiness = inner.l2_promotion_readiness(generation).unwrap();
    assert_ne!(
        readiness.flags & crate::ai_wire::l2_promotion_wire::FLAG_PENDING,
        0,
        "Swift 必须能从 readiness 读到 pending"
    );
    assert_eq!(
        readiness.flags & crate::ai_wire::l2_promotion_wire::FLAG_INSTALLED,
        0
    );
    assert_eq!(readiness.rejection, 0, "合法 claim 不该被拒绝");
    assert!(readiness.display_revision != 0 && readiness.stable_id != 0);
    assert!(
        matches!(
            readiness.target,
            Some(crate::host::l2_promotion::SlotTarget::L1 { base_index: 0 })
        ),
        "目标只能是既有 L1 首候选，不能是 token"
    );

    // 4) apply：目标落到首槽，且没有重复副本，基线长度不变。
    apply_pending(&host);
    let texts = projected_texts(&host);
    assert_eq!(texts.len(), baseline.len(), "没有 supplement 就不多出槽位");
    assert_eq!(texts[0], target);
    assert_eq!(
        texts.iter().filter(|text| *text == target).count(),
        1,
        "首槽目标不得出现第二份"
    );

    // 5) 原码 Space（Select 首槽）走正常提交路径。
    let inner = host.inner();
    let generation = inner.generation;
    let revision = inner.l2_projection.as_ref().unwrap().display_revision;
    let slot = inner.l2_projection.as_ref().unwrap().slots[0];
    assert!(slot.ai_promoted);
    assert!(
        inner
            .select_projection_target_with_intent(
                generation,
                revision,
                slot.stable_id,
                engine::SelectionIntent::Passive
            )
            .is_ok()
    );
    assert_eq!(inner.engine.last_commit().unwrap().text, target);
    assert_eq!(inner.generation, generation + 1);
    assert!(inner.l2_projection.is_none());
}

fn sentence_fixture() -> (Host, L2Result) {
    sentence_fixture_with_timing(true)
}

fn sentence_fixture_with_timing(timing_eligible: bool) -> (Host, L2Result) {
    let host = Host::with_dictionary(
        "tafade",
        "她\tta\t100\n发\tfa\t100\n的\tde\t100\n信\txin\t100\n息\txi\t100\n",
    );
    host.inner().engine.set_l2_context_revision(1);
    let context = ai::ContextRecord {
        segments: vec![ai::TrackBCContextSegment {
            segment_id: 1,
            text: "昨晚她把".into(),
        }],
    };
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = "ta fa de".into();
    envelope.payload.timing_eligible = timing_eligible;
    envelope.payload.association_mode = AssociationMode::Enabled;
    envelope.payload.context = Some(context.clone());
    envelope.stamp.association_mode = AssociationMode::Enabled;
    envelope.stamp.context_digest = context_digest(Some(&context)).unwrap();
    let stamp = host.dispatch(envelope).stamp;
    let count = host
        .inner()
        .l2_snapshot()
        .unwrap()
        .candidates()
        .len()
        .min(2) as u32;
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, count).unwrap();
    (host, sentence_result(stamp))
}

fn sentence_result(stamp: L2RequestStamp) -> L2Result {
    L2Result {
        schema_version: 1,
        request: stamp.clone(),
        replacement_candidates: vec![],
        associations: vec![],
        decision: None,
        sentence_candidate: Some(format::ai_contract::L2SentenceCandidateClaim {
            text: "她发的信息".into(),
            typed_syllables: ["ta", "fa", "de"].map(str::to_owned).into(),
            normalized_syllables: ["ta", "fa", "de", "xin", "xi"].map(str::to_owned).into(),
            source_span: format::ai_contract::ByteSpan { start: 0, end: 9 },
            completion_span: format::ai_contract::ByteSpan { start: 9, end: 15 },
            context_anchor: format::ai_contract::SentenceContextAnchor {
                revision: stamp.context_revision,
                digest: stamp.context_digest,
            },
            terminal: true,
        }),
    }
}

#[test]
fn context_sentence_requires_scheduler_timing_eligibility() {
    let (host, result) = sentence_fixture_with_timing(false);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().publish().is_ok(), "L1 remains available");
}

#[test]
fn context_sentence_delivers_through_ffi_and_uses_single_use_selection_token() {
    let (host, result) = sentence_fixture();
    let baseline = host.inner().l2_snapshot().unwrap();
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let view = host
        .inner()
        .l2_overlay
        .clone()
        .expect("sentence must publish through existing overlay");
    assert_eq!(view.token_ids.len(), 1);
    assert_eq!(view.result.replacement_candidates[0].text, "她发的信息");
    assert_eq!(view.l1_prefix.len(), baseline.candidates().len());
    assert!(view.displaced_l1.is_empty());
    assert_eq!(
        crate::ai_wire::l2_overlay::decode_l2_overlay(
            &crate::ai_wire::l2_overlay::encode_l2_overlay(&view).unwrap()
        )
        .unwrap(),
        view
    );
    assert_eq!(
        host.deliver(&result).0,
        LxStatus::StaleResult,
        "delivery replay"
    );
    let token = view.token_ids[0];
    let generation = host.inner().generation;
    let mut frame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut frame)
        },
        LxStatus::Ok
    );
    let committed =
        unsafe { core::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize) };
    assert_eq!(std::str::from_utf8(committed).unwrap(), "她发的信息");
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation + 1, &mut frame)
        },
        LxStatus::StaleResult,
        "selection replay"
    );
}

#[test]
fn context_sentence_input_and_context_changes_revoke_old_results_and_tokens() {
    for context_change in [false, true] {
        let (host, result) = sentence_fixture();
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
        host.inner().invalidate_l2();
        if context_change {
            host.inner().engine.set_l2_context_revision(2);
        }
        if !context_change {
            host.inner().engine.handle(engine::KeyEvent::Char(b'a'));
        }
        assert!(host.inner().engine.select_l2_candidate(token).is_err());
        assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
        assert!(
            host.inner().publish().is_ok(),
            "L1 fallback remains available"
        );
    }
}

#[test]
fn expression_completion_never_becomes_a_promotion_target() {
    let host = Host::new();
    let stamp = host.prepare();
    let mut completion_claim = format::ai_contract::L2CandidateClaim {
        text: "床前明月光".into(),
        typed_syllables: vec!["chuang".into(), "qian".into(), "ming".into(), "yue".into()],
        normalized_syllables: vec![
            "chuang".into(),
            "qian".into(),
            "ming".into(),
            "yue".into(),
            "guang".into(),
        ],
        continuation_syllables: vec!["guang".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [1; 32],
        proof_kind: ProofKind::ExpressionCompletion,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    completion_claim.proof_digest = completion_claim.digest_for(&stamp.registration_stamp());
    let completion = format::ValidatedL2Candidate::from_wire(completion_claim.clone()).unwrap();
    let decision = promote_claim(&stamp, "床前明月光", "chuang qian ming yue guang", "好的");
    assert!(
        promotion_target_is_supplement_only(&completion, &decision.target),
        "a completion target must clear the promotion claim"
    );
    assert!(!promotion_target_is_supplement_only(&completion, "别的"));

    let mut exact_claim = completion_claim;
    exact_claim.text = "好".into();
    exact_claim.typed_syllables = vec!["hao".into()];
    exact_claim.normalized_syllables = vec!["hao".into()];
    exact_claim.continuation_syllables.clear();
    exact_claim.proof_kind = ProofKind::Exact;
    exact_claim.proof_digest = exact_claim.digest_for(&stamp.registration_stamp());
    let exact = format::ValidatedL2Candidate::from_wire(exact_claim).unwrap();
    assert!(
        !promotion_target_is_supplement_only(&exact, "好"),
        "ordinary candidates keep their promotion path"
    );
}

// ---- expression completion 与 promotion 的互斥 ----

const COMPLETION_KEYS: &str = "chuangqianmingyue";
const COMPLETION_TSV: &str = "床前明月\tchuang qian ming yue\t100\n窗前明月\tchuang qian ming yue\t100\n床\tchuang\t100\n前\tqian\t100\n明\tming\t100\n月\tyue\t100\n光\tguang\t100\n";
const COMPLETION_TEXT: &str = "床前明月光";

/// 提交一个 L1 词（留下本地 source 文本），再重打补全的已输入音节。
fn completion_host() -> (Host, L2RequestStamp, String) {
    let host = Host::with_dictionary(COMPLETION_KEYS, COMPLETION_TSV);
    let source = {
        let inner = host.inner();
        inner.select_base(0).unwrap();
        inner.engine.last_commit().unwrap().text.clone()
    };
    for key in COMPLETION_KEYS.bytes() {
        host.inner().engine.handle(engine::KeyEvent::Char(key));
    }
    // 直接操作 engine 绕过了宿主失效点：重打后显式重建 L1 基线。
    let inner = host.inner();
    inner.invalidate_candidates();
    inner.ensure_candidates().unwrap();
    let stamp = host.prepare();
    (host, stamp, source)
}

fn completion_result(
    host: &Host,
    stamp: &L2RequestStamp,
    decision: Option<ai::DecisionClaim>,
) -> L2Result {
    let inner = host.inner();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: COMPLETION_TEXT.into(),
        typed_syllables: ["chuang", "qian", "ming", "yue"].map(String::from).to_vec(),
        normalized_syllables: ["chuang", "qian", "ming", "yue", "guang"]
            .map(String::from)
            .to_vec(),
        continuation_syllables: vec!["guang".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::ExpressionCompletion,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
    let registration = stamp.registration_stamp();
    let proof = inner
        .engine
        .prove_l2_candidate(&claim, &registration)
        .unwrap();
    let candidate =
        format::ValidatedL2Candidate::from_local_proof(claim, &registration, &proof).unwrap();
    L2Result {
        schema_version: 1,
        request: stamp.clone(),
        replacement_candidates: vec![candidate],
        associations: vec![],
        sentence_candidate: None,
        decision,
    }
}

fn exact_result(
    host: &Host,
    stamp: &L2RequestStamp,
    decision: Option<ai::DecisionClaim>,
) -> L2Result {
    let inner = host.inner();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "床前明月".into(),
        typed_syllables: ["chuang", "qian", "ming", "yue"].map(String::from).to_vec(),
        normalized_syllables: ["chuang", "qian", "ming", "yue"].map(String::from).to_vec(),
        continuation_syllables: vec![],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
    let proof = inner
        .engine
        .prove_l2_candidate(&claim, &stamp.registration_stamp())
        .unwrap();
    let candidate =
        format::ValidatedL2Candidate::from_local_proof(claim, &stamp.registration_stamp(), &proof)
            .unwrap();
    L2Result {
        schema_version: 1,
        request: stamp.clone(),
        replacement_candidates: vec![candidate],
        associations: vec![],
        sentence_candidate: None,
        decision,
    }
}

fn arm_promotion(host: &Host, source: &str, target: &'static str) {
    let anchor: &'static str = Box::leak(source.to_owned().into_boxed_str());
    host.inner().set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule(anchor, target)],
    );
}

#[test]
fn complete_exact_candidate_promotes_without_calibration() {
    let host = Host::with_dictionary(COMPLETION_KEYS, COMPLETION_TSV);
    assert!(host.inner().engine.last_commit().is_none());
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = host.inner().engine.l2_request_pinyin().unwrap();
    let stamp = host.dispatch(envelope).stamp;
    host.inner()
        .set_first_row_count(host.inner().generation, 2)
        .unwrap();
    let target: &'static str = "床前明月";
    let pinyin = host.inner().engine.l2_request_pinyin().unwrap();
    let claim = promote_claim(&stamp, target, &pinyin, "");
    let result = exact_result(&host, &stamp, Some(claim));
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let promoted = host.inner().promoted_l2(host.inner().generation).unwrap();
    assert_eq!(promoted.l1_index, Some(0));
    assert!(host.inner().l2_pending_promotion.is_some());
}

/// 同一文本既是已验证补全、又是决策目标时，补全不得被 promotion 选中（配对照）。
#[test]
fn expression_completion_target_is_never_a_pending_promotion() {
    // 对照：同样的 gate 设置下，普通 L1 目标是会 pending 的。
    let (host, stamp, source) = completion_host();
    let l1_target: &'static str = "床前明月";
    let pinyin = host.inner().engine.display_pinyin();
    let claim = promote_claim(&stamp, l1_target, &pinyin, &source);
    arm_promotion(&host, &source, l1_target);
    assert_eq!(
        host.deliver(&completion_result(&host, &stamp, Some(claim)))
            .0,
        LxStatus::Ok
    );
    assert!(
        host.inner().l2_pending_promotion.is_some(),
        "control: a plain L1 target still stages a promotion"
    );

    // 目标文本与补全相同：补全候选本身不允许成为 promotion 目标。
    let (host, stamp, source) = completion_host();
    let completion_target: &'static str = COMPLETION_TEXT;
    let pinyin = host.inner().engine.display_pinyin();
    let claim = promote_claim(&stamp, completion_target, &pinyin, &source);
    arm_promotion(&host, &source, completion_target);
    assert_eq!(
        host.deliver(&completion_result(&host, &stamp, Some(claim)))
            .0,
        LxStatus::Ok
    );
    let inner = host.inner();
    assert!(
        inner.l2_pending_promotion.is_none(),
        "a completion must not become a promotion target"
    );
    assert!(inner.l2_claim.is_none(), "the decision is consumed");
    let generation = inner.generation;
    let promoted = inner.promoted_l2(generation).unwrap();
    assert_eq!(
        (promoted.token_id, promoted.l1_index),
        (None, None),
        "no slot is promoted"
    );
}

#[test]
fn mixed_l1_tool_l2_selection_matches_visible_frame() {
    use engine::utilities::*;
    for choose in ["l1", "tool", "l2"] {
        let host = Host::new();
        let source = committed_source(&host);
        let inner = host.inner();
        inner.engine.handle(engine::KeyEvent::Escape);
        let context = UtilityContext {
            target_token: 7,
            ..UtilityContext::default()
        };
        for event in [
            UtilityEvent::Configure(UtilityConfig {
                dates_enabled: true,
                v_shortcuts_enabled: true,
            }),
            UtilityEvent::Open(ToolKind::DateTime),
            UtilityEvent::DateTime(DateTimeSnapshot {
                year: 2026,
                month: 11,
                day: 10,
                weekday: 2,
                hour: 23,
                minute: 59,
                second: 59,
                timezone: "UTC".into(),
            }),
            UtilityEvent::Search("riqi".into()),
        ] {
            inner.utilities.process(&mut inner.engine, event, context);
        }
        let item = inner.utilities.frame_snapshot().items[0].clone();
        for ch in b"hao" {
            inner.engine.handle(engine::KeyEvent::Char(*ch));
        }
        inner.engine.set_utility_candidates(
            vec![engine::Candidate {
                text: engine::TextRef::Owned(item.item.text.clone()),
                key_span: 3,
                kind: engine::CandidateKind::Utility {
                    token: item.token.get(),
                },
            }],
            None,
        );
        let baseline = inner
            .engine
            .candidates(0, usize::MAX)
            .into_iter()
            .filter(|c| inner.engine.resolve(&c.text) != L2_ONLY_WORD)
            .collect();
        inner.override_candidates_for_test(baseline);
        inner.ensure_candidates().unwrap();
        let stamp = host.prepare();
        let claim = promote_claim(&stamp, L2_ONLY_WORD, "hao", &source);
        let result = host.result_with(&stamp, L2_ONLY_WORD, Some(claim));
        let anchor = Box::leak(source.into_boxed_str());
        host.inner().set_l2_promotion_calibration_measured(
            calibrated_profile(),
            ai::PromotionBudget::new(100, 0.05).unwrap(),
            vec![test_rule(anchor, L2_ONLY_WORD)],
        );
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        apply_pending(&host);
        let inner = host.inner();
        let total = inner.display_total().unwrap();
        let all = inner.display_window(0, total).unwrap();
        let index = match choose {
            "tool" => all
                .iter()
                .position(|c| matches!(c.kind, engine::CandidateKind::Utility { .. }))
                .unwrap(),
            "l2" => all
                .iter()
                .position(|c| inner.engine.resolve(&c.text) == L2_ONLY_WORD)
                .unwrap(),
            _ => all
                .iter()
                .enumerate()
                .find(|(i, c)| {
                    !matches!(c.kind, engine::CandidateKind::Utility { .. })
                        && !inner.selection_target(*i as u32).unwrap().is_token_slot()
                })
                .map(|(i, _)| i)
                .unwrap(),
        };
        let expected = inner.engine.resolve(&all[index].text).to_owned();
        let target = inner.selection_target(index as u32).unwrap();
        assert_eq!(target.is_token_slot(), choose == "l2");
        inner
            .commit_target_with_intent(target, engine::SelectionIntent::Explicit)
            .unwrap();
        if choose == "tool" {
            let plan = inner.utilities.pending_plan().unwrap();
            assert_eq!(plan.text, expected);
            assert_eq!(plan.origin, CommitOrigin::DateTime);
            assert_ne!(
                inner.engine.last_commit().map(|c| c.text.as_str()),
                Some(expected.as_str())
            );
        } else {
            assert_eq!(inner.engine.last_commit().unwrap().text, expected);
        }
        assert!(inner.l2_projection.is_none());
    }
}
