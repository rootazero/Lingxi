// §5–7：手写 LE payload golden；native header 不属于 wire envelope。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::track_bc::*;
use ffi::abi::LxBytes;
use ffi::ai_abi::{LxAiEvent, LxAiIdentity, LxAiResult};
use ffi::ai_wire::{
    decode_track_bc_event, decode_track_bc_result, encode_candidate_changed, encode_track_bc_effect,
};
use format::ai_contract::{ByteSpan, CandidateIdentity, CandidateSource, digest};

fn u32le(v: u32) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}
fn u64le(v: u64) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}
fn join(parts: &[Vec<u8>]) -> Vec<u8> {
    parts.concat()
}
fn string(v: &str) -> Vec<u8> {
    let mut bytes = u32le(v.len().try_into().unwrap());
    bytes.extend_from_slice(v.as_bytes());
    bytes.resize(bytes.len() + (4 - v.len() % 4) % 4, 0);
    bytes
}
fn schema(body: Vec<u8>) -> Vec<u8> {
    join(&[u32le(1), body])
}
fn some(body: Vec<u8>) -> Vec<u8> {
    join(&[vec![1], body])
}
fn span() -> Utf16Span {
    Utf16Span {
        location: 10,
        length: 1,
    }
}
fn span_bytes() -> Vec<u8> {
    join(&[u64le(10), u64le(1)])
}
fn candidate() -> Candidate {
    Candidate {
        stable_id: 21,
        base_index: 0,
        key_span: 2,
        kind: CandidateKind::Word,
        text: "字".into(),
    }
}
fn candidate_bytes() -> Vec<u8> {
    join(&[u64le(21), u32le(0), u32le(2), u32le(2), string("字")])
}
fn anchor() -> FullSpanAnchor {
    FullSpanAnchor {
        candidate: candidate(),
        phonetic_len: 2,
        marked_range: span(),
        expected_preedit: "zi".into(),
        expected_commit: "前字".into(),
    }
}
fn anchor_bytes() -> Vec<u8> {
    join(&[
        candidate_bytes(),
        u32le(2),
        span_bytes(),
        string("zi"),
        string("前字"),
    ])
}
fn snapshot() -> FullSnapshot {
    FullSnapshot {
        phonetic: "zi".into(),
        candidates: vec![candidate()],
        anchor: Some(anchor()),
    }
}
fn snapshot_bytes() -> Vec<u8> {
    join(&[
        string("zi"),
        u32le(1),
        candidate_bytes(),
        some(anchor_bytes()),
    ])
}
fn order() -> CandidateOrder {
    CandidateOrder {
        ids: vec![21],
        anchor: Some(anchor()),
    }
}
fn order_bytes() -> Vec<u8> {
    join(&[u32le(1), u64le(21), some(anchor_bytes())])
}
fn context() -> ContextRecord {
    ContextRecord {
        segments: vec![ContextSegment {
            segment_id: 31,
            text: "前".into(),
        }],
    }
}
fn context_bytes() -> Vec<u8> {
    join(&[u32le(1), u64le(31), string("前")])
}
fn proof() -> CommitProof {
    CommitProof {
        segment_id: 31,
        source: ProofSource::OwnCommit,
        range: span(),
        original: "字".into(),
        expected_replacement_range: span(),
    }
}
fn proof_bytes() -> Vec<u8> {
    join(&[
        u64le(31),
        u32le(1),
        span_bytes(),
        string("字"),
        span_bytes(),
    ])
}
fn target(nonce: u64) -> CPreviewTarget {
    CPreviewTarget {
        original: "字".into(),
        redacted: "字".into(),
        selected_range: span(),
        proof: Some(proof()),
        config_revision: 0x1_0000_0001,
        confirm_nonce: nonce,
    }
}
fn target_bytes(nonce: u64) -> Vec<u8> {
    join(&[
        string("字"),
        string("字"),
        span_bytes(),
        some(proof_bytes()),
        u64le(0x1_0000_0001),
        u64le(nonce),
    ])
}
#[test]
fn candidate_identity_wire_round_trip_preserves_l1_and_l2_bindings() {
    let l1 = CandidateIdentity {
        frame_id: 17,
        id: 3,
        source: CandidateSource::L1,
        text: "候选".into(),
        key_span: ByteSpan { start: 10, end: 12 },
        l1_base_id: Some(9),
        l2_token_id: None,
        proof_digest: digest(b"l1-proof"),
    };
    let l1_bytes = ffi::ai_wire::contract::encode_candidate_identity(&l1).unwrap();
    assert_eq!(
        ffi::ai_wire::contract::decode_candidate_identity(&l1_bytes).unwrap(),
        l1
    );

    let l2 = CandidateIdentity {
        frame_id: 18,
        id: 4,
        source: CandidateSource::L2Candidate,
        text: "云".into(),
        key_span: ByteSpan { start: 12, end: 16 },
        l1_base_id: None,
        l2_token_id: Some(77),
        proof_digest: digest(b"l2-proof"),
    };
    let l2_bytes = ffi::ai_wire::contract::encode_candidate_identity(&l2).unwrap();
    assert_eq!(
        ffi::ai_wire::contract::decode_candidate_identity(&l2_bytes).unwrap(),
        l2
    );

    let mut bad_source_binding = l1.clone();
    bad_source_binding.l2_token_id = Some(8);
    assert!(ffi::ai_wire::contract::encode_candidate_identity(&bad_source_binding).is_err());
    let mut bad_span = l1.clone();
    bad_span.key_span.end = bad_span.key_span.start;
    assert!(ffi::ai_wire::contract::encode_candidate_identity(&bad_span).is_err());
    let mut bad_l2_text = l2;
    bad_l2_text.text = "cloud".into();
    assert!(ffi::ai_wire::contract::encode_candidate_identity(&bad_l2_text).is_err());
}

fn identity(tag: u32) -> TrackBCIdentity {
    let mut id = TrackBCIdentity {
        session_id: 1,
        generation: 2,
        request_id: 0,
        cohort_id: 0,
        client_token: 3,
        activation_token: 4,
        input_epoch: 5,
        composition_revision: 6,
        context_revision: 7,
        candidate_revision: 8,
        publication_revision: 9,
        anchor_revision: 10,
        frame_generation: 11,
        transaction_id: 0,
        apply_nonce: 0,
    };
    if [8, 13, 20].contains(&tag) {
        id.request_id = 12;
        id.cohort_id = 13;
    }
    if [15, 16].contains(&tag) {
        id.transaction_id = 14;
    }
    if [16, 17, 18].contains(&tag) {
        id.apply_nonce = 15;
    }
    id
}
fn native_identity(id: TrackBCIdentity) -> LxAiIdentity {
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
fn bytes(v: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if v.is_empty() {
            core::ptr::null()
        } else {
            v.as_ptr()
        },
        len: v.len().try_into().unwrap(),
        _pad: 0,
    }
}
fn event_header(tag: u32, payload: &[u8]) -> LxAiEvent {
    LxAiEvent {
        size: 176,
        version: 1,
        identity: native_identity(identity(tag)),
        kind: tag,
        flags: 0,
        now_ms: 100,
        payload: bytes(payload),
        reserved0: 0,
        reserved1: 0,
    }
}
fn decode(tag: u32, body: Vec<u8>) -> Result<TrackBCEvent, impl core::fmt::Debug> {
    let payload = schema(body);
    decode_track_bc_event(&event_header(tag, &payload), &payload)
}
macro_rules! event_fixture {
    ($name:ident, $tag:expr, $expected:expr, $body:expr) => {
        #[test]
        fn $name() {
            let expected = TrackBCEvent {
                identity: identity($tag),
                now_ms: 100,
                flags: 0,
                payload: $expected,
            };
            assert_eq!(expected.validate(), Ok(()));
            assert_eq!(decode($tag, $body).unwrap(), expected);
        }
    };
}
event_fixture!(
    event_01_key_input,
    1,
    TrackBCEventPayload::KeyInput {
        key: KeyMutationKind::PhoneticMutation,
        metadata_generation: 2
    },
    join(&[u32le(1), u64le(2)])
);
event_fixture!(
    event_02_delete,
    2,
    TrackBCEventPayload::Delete { count: 1 },
    u32le(1)
);
event_fixture!(
    event_03_l1_commit,
    3,
    TrackBCEventPayload::L1Commit {
        kind: CommitKind::OwnCommit,
        outcome: CommitOutcome::Success,
        segment_id: 31,
        proof: Some(proof())
    },
    join(&[u32le(1), u32le(0), u64le(31), some(proof_bytes())])
);
event_fixture!(
    event_04_user_navigate,
    4,
    TrackBCEventPayload::UserNavigate {
        display_index: 0,
        stable_id: Some(21),
        navigation_kind: NavKind::Keyboard
    },
    join(&[u32le(0), some(u64le(21)), u32le(1)])
);
event_fixture!(
    event_05_candidate_changed,
    5,
    TrackBCEventPayload::CandidateChanged(CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 1,
        snapshot: Some(snapshot()),
        anchor: Some(anchor())
    }),
    join(&[
        u64le(8),
        u32le(1),
        some(snapshot_bytes()),
        some(anchor_bytes())
    ])
);
event_fixture!(
    event_06_context_changed,
    6,
    TrackBCEventPayload::ContextChanged {
        context_revision: 7,
        context: context()
    },
    join(&[u64le(7), context_bytes()])
);
event_fixture!(
    event_07_timer,
    7,
    TrackBCEventPayload::Timer {
        timer_kind: TimerKind::Debounce,
        deadline_ms: 100,
        timer_token: 16
    },
    join(&[u32le(1), u64le(100), u64le(16)])
);
event_fixture!(
    event_08_order_install,
    8,
    TrackBCEventPayload::OrderInstall {
        order: order(),
        prepared_request_id: 12,
        prepared_publication_revision: 9
    },
    join(&[order_bytes(), u64le(12), u64le(9)])
);
event_fixture!(
    event_09_activate,
    9,
    TrackBCEventPayload::Activate {
        activation_token: 4,
        client_token: 3,
        session_id: 1
    },
    join(&[u64le(4), u64le(3), u64le(1)])
);
event_fixture!(
    event_10_deactivate,
    10,
    TrackBCEventPayload::Deactivate {
        activation_token: 4,
        reason: Reason::Deactivate
    },
    join(&[u64le(4), u32le(4)])
);
event_fixture!(
    event_11_secure_changed,
    11,
    TrackBCEventPayload::SecureChanged { secure: true },
    vec![1]
);
event_fixture!(
    event_12_config_changed,
    12,
    TrackBCEventPayload::ConfigChanged {
        config_revision: 0x1_0000_0001,
        provider_capability_revision: 17,
        local_enabled: true,
        continuation_enabled: false,
        cloud_policy: CloudPolicy::MockOnly
    },
    join(&[u64le(0x1_0000_0001), u64le(17), vec![1, 0], u32le(1)])
);
event_fixture!(
    event_13_cancel,
    13,
    TrackBCEventPayload::Cancel {
        request_id: 12,
        cancel_kind: CancelKind::User
    },
    join(&[u64le(12), u32le(2)])
);
event_fixture!(
    event_14_rewrite_preview,
    14,
    TrackBCEventPayload::RewritePreview { target: target(0) },
    target_bytes(0)
);
event_fixture!(
    event_15_rewrite_confirm,
    15,
    TrackBCEventPayload::RewriteConfirm {
        transaction_id: 14,
        confirm_nonce: 18,
        confirmed_redacted: "字".into(),
        config_revision: 0x1_0000_0001
    },
    join(&[u64le(14), u64le(18), string("字"), u64le(0x1_0000_0001)])
);
event_fixture!(
    event_16_rewrite_apply,
    16,
    TrackBCEventPayload::RewriteApply {
        transaction_id: 14,
        apply_nonce: 15,
        result_revision: 19,
        intent: OrderIntent::Copy
    },
    join(&[u64le(14), u64le(15), u64le(19), u32le(2)])
);
event_fixture!(
    event_17_continuation_accept,
    17,
    TrackBCEventPayload::ContinuationAccept {
        continuation_nonce: 15,
        anchor: anchor(),
        suffix: "续".into()
    },
    join(&[u64le(15), anchor_bytes(), string("续")])
);
event_fixture!(
    event_18_continuation_dismiss,
    18,
    TrackBCEventPayload::ContinuationDismiss {
        continuation_nonce: 15
    },
    u64le(15)
);
event_fixture!(
    event_19_reset,
    19,
    TrackBCEventPayload::Reset {
        reason: Reason::Reset
    },
    u32le(3)
);
event_fixture!(
    event_20_order_published,
    20,
    TrackBCEventPayload::OrderPublished {
        prepared_request_id: 12,
        publication_revision: 9,
        frame_generation: 11,
        geometry_revision: 20
    },
    join(&[u64le(12), u64le(9), u64le(11), u64le(20)])
);

fn effect_identity(tag: u32) -> TrackBCIdentity {
    let mut id = identity(1);
    if [2, 3, 4, 5, 8, 9, 11].contains(&tag) {
        id.request_id = 12;
        id.cohort_id = 13;
    }
    if [6, 14].contains(&tag) {
        id.apply_nonce = 15;
    }
    if [12, 13, 15].contains(&tag) {
        id.transaction_id = 14;
    }
    if tag == 13 {
        id.apply_nonce = 15;
    }
    if tag == 15 {
        id.request_id = 12;
    }
    id
}
macro_rules! effect_fixture {
    ($name:ident, $tag:expr, $args:expr, $value:expr, $body:expr) => {
        #[test]
        fn $name() {
            let effect = TrackBCEffect {
                identity: effect_identity($tag),
                payload: $value,
            };
            assert_eq!(effect.wire_tag(), $tag);
            assert_eq!(effect.payload.arguments().unwrap(), $args);
            assert_eq!(effect.validate(), Ok(()));
            assert_eq!(encode_track_bc_effect(&effect).unwrap(), schema($body));
        }
    };
}
effect_fixture!(
    effect_01_rank_wake,
    1,
    (1, 100),
    TrackBCEffectPayload::RankWake {
        timer_kind: TimerKind::Debounce,
        deadline_ms: 100,
        timer_token: 16
    },
    u64le(16)
);
effect_fixture!(
    effect_02_rank_request,
    2,
    (2, 12),
    TrackBCEffectPayload::RankRequest {
        track: 2,
        request_id: 12,
        request: RankProviderRequest {
            snapshot: snapshot(),
            context: context()
        }
    },
    join(&[snapshot_bytes(), context_bytes()])
);
effect_fixture!(
    effect_03_rank_prepared,
    3,
    (1, 9),
    TrackBCEffectPayload::RankPrepared {
        order_count: 1,
        publication_revision: 9,
        order: order()
    },
    order_bytes()
);
effect_fixture!(
    effect_04_rank_installed,
    4,
    (1, 9),
    TrackBCEffectPayload::RankInstalled {
        order_count: 1,
        publication_revision: 9,
        receipt: InstallReceipt {
            prepared_request_id: 12,
            publication_revision: 9,
            frame_generation: 11
        }
    },
    join(&[u64le(12), u64le(9), u64le(11)])
);
effect_fixture!(
    effect_05_continuation_request,
    5,
    (2, 12),
    TrackBCEffectPayload::ContinuationRequest {
        track: 2,
        request_id: 12,
        request: ContinuationProviderRequest {
            anchor: anchor(),
            context: context()
        }
    },
    join(&[anchor_bytes(), context_bytes()])
);
effect_fixture!(
    effect_06_continuation_ready,
    6,
    (3, 10),
    TrackBCEffectPayload::ContinuationReady {
        text_bytes: 3,
        anchor_revision: 10,
        continuation: ContinuationRecord {
            anchor: anchor(),
            suffix: "续".into(),
            continuation_nonce: 15
        }
    },
    join(&[anchor_bytes(), string("续"), u64le(15)])
);
effect_fixture!(
    effect_07_hide_continuation,
    7,
    (2, 10),
    TrackBCEffectPayload::HideContinuation {
        reason: Reason::Dismiss,
        anchor_revision: 10
    },
    vec![]
);
effect_fixture!(
    effect_08_cancel_request,
    8,
    (2, 12),
    TrackBCEffectPayload::CancelRequest {
        cancel_kind: CancelKind::User,
        request_id: 12,
        cancel: CancelRecord {
            reason: CancelKind::User
        }
    },
    u32le(2)
);
effect_fixture!(
    effect_09_local_busy,
    9,
    (1, 12),
    TrackBCEffectPayload::LocalBusy {
        slot: 1,
        request_id: 12,
        busy: BusyRecord {
            reason: Reason::Busy
        }
    },
    u32le(10)
);
effect_fixture!(
    effect_10_local_unavailable,
    10,
    (1, 17),
    TrackBCEffectPayload::LocalUnavailable {
        provider: 1,
        capability_revision: 17,
        unavailable: UnavailableRecord {
            reason: Reason::Unavailable
        }
    },
    u32le(11)
);
effect_fixture!(
    effect_11_stale_dropped,
    11,
    (1, 12),
    TrackBCEffectPayload::StaleDropped {
        drop_reason: DropReason::Stale,
        request_id: 12,
        stale: StaleRecord {
            reason: Reason::Stale
        }
    },
    u32le(1)
);
effect_fixture!(
    effect_12_rewrite_preview,
    12,
    (0, 14),
    TrackBCEffectPayload::RewritePreview {
        transaction_id: 14,
        target: target(18)
    },
    target_bytes(18)
);
effect_fixture!(
    effect_13_rewrite_result,
    13,
    (0, 14),
    TrackBCEffectPayload::RewriteResult {
        transaction_id: 14,
        preview: RewritePreviewResult {
            result: "改".into(),
            result_revision: 19,
            apply_nonce: 15,
            apply_mode: RewriteApplyMode::CopyOnly
        }
    },
    join(&[string("改"), u64le(19), u64le(15), u32le(2)])
);
effect_fixture!(
    effect_14_apply_decision,
    14,
    (1, 15),
    TrackBCEffectPayload::ApplyDecision {
        publication_mode: PublicationMode::Continuation,
        consumed_nonce: 15,
        payload: ApplyDecision::Continuation(ContinuationApply {
            anchor: anchor(),
            suffix: "续".into(),
            continuation_nonce: 15
        })
    },
    join(&[anchor_bytes(), string("续"), u64le(15)])
);
effect_fixture!(
    effect_15_rewrite_request,
    15,
    (0, 14),
    TrackBCEffectPayload::RewriteRequest {
        transaction_id: 14,
        send: RewriteSend {
            system: rewrite_system().into(),
            redacted: "字".into(),
            config_revision: 0x1_0000_0001
        }
    },
    join(&[string(rewrite_system()), string("字"), u64le(0x1_0000_0001)])
);

fn rewrite_system() -> &'static str {
    "保持原意、修正明显表达问题并使文字自然"
}

fn full_snapshot(count: u32) -> FullSnapshot {
    FullSnapshot {
        phonetic: "zi".into(),
        candidates: (0..count)
            .map(|index| Candidate {
                stable_id: 21 + u64::from(index),
                base_index: index,
                ..candidate()
            })
            .collect(),
        anchor: Some(anchor()),
    }
}
fn full_snapshot_bytes(count: u32) -> Vec<u8> {
    let mut body = join(&[string("zi"), u32le(count)]);
    for index in 0..count {
        body.extend(join(&[
            u64le(21 + u64::from(index)),
            u32le(index),
            u32le(2),
            u32le(2),
            string("字"),
        ]));
    }
    body.extend(some(anchor_bytes()));
    body
}
fn roundtrip_change(change: &CandidateChangedRecord) {
    assert_eq!(change.validate(), Ok(()));
    let payload = encode_candidate_changed(change).unwrap();
    assert_eq!(
        decode_track_bc_event(&event_header(5, &payload), &payload)
            .unwrap()
            .payload,
        TrackBCEventPayload::CandidateChanged(change.clone())
    );
}

#[test]
fn candidate_changed_some_complete_up_to_512() {
    for count in [1, 100, 512] {
        let change = CandidateChangedRecord {
            candidate_revision: 8,
            total_count: count,
            snapshot: Some(full_snapshot(count)),
            anchor: Some(anchor()),
        };
        roundtrip_change(&change);
        assert_eq!(
            encode_candidate_changed(&change).unwrap(),
            schema(join(&[
                u64le(8),
                u32le(count),
                some(full_snapshot_bytes(count)),
                some(anchor_bytes())
            ]))
        );
    }
}

#[test]
fn candidate_changed_none_accepts_any_real_count_and_wide_anchor_index() {
    for count in [0, 1, 100, 512, 513, u32::MAX] {
        let change = CandidateChangedRecord {
            candidate_revision: 8,
            total_count: count,
            snapshot: None,
            anchor: None,
        };
        roundtrip_change(&change);
        assert_eq!(
            encode_candidate_changed(&change).unwrap(),
            schema(join(&[u64le(8), u32le(count), vec![0, 0]]))
        );
    }
    let mut wide = anchor();
    wide.candidate.base_index = 70000;
    roundtrip_change(&CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 70001,
        snapshot: None,
        anchor: Some(wide),
    });
}

#[test]
fn candidate_changed_incomplete_or_513_some_rejected() {
    let mismatch = CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 2,
        snapshot: Some(snapshot()),
        anchor: Some(anchor()),
    };
    assert!(encode_candidate_changed(&mismatch).is_err());
    assert!(
        decode(
            5,
            join(&[
                u64le(8),
                u32le(2),
                some(snapshot_bytes()),
                some(anchor_bytes())
            ])
        )
        .is_err()
    );
    let oversized = CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 513,
        snapshot: Some(full_snapshot(513)),
        anchor: Some(anchor()),
    };
    assert!(encode_candidate_changed(&oversized).is_err());
    assert!(
        decode(
            5,
            join(&[
                u64le(8),
                u32le(513),
                some(full_snapshot_bytes(513)),
                some(anchor_bytes())
            ])
        )
        .is_err()
    );
}

#[test]
fn candidate_changed_nonanchor_1025_bytes_skips_whole_table_preserves_anchor() {
    let mut table = full_snapshot(100);
    table.candidates[99].text = "a".repeat(1025);
    let change =
        CandidateChangedRecord::from_wake(8, 100, table, Some(anchor()), 120000, 120000).unwrap();
    assert_eq!(change.total_count, 100);
    assert!(change.snapshot.is_none());
    assert_eq!(change.anchor, Some(anchor()));
    roundtrip_change(&change);
}

#[test]
fn candidate_changed_invalid_anchor_dropped_on_wake_but_wire_rejected() {
    let mut invalid = anchor();
    invalid.phonetic_len = 3;
    let change =
        CandidateChangedRecord::from_wake(8, 513, full_snapshot(513), Some(invalid.clone()), 0, 0)
            .unwrap();
    assert!(change.snapshot.is_none());
    assert!(change.anchor.is_none());
    roundtrip_change(&change);
    let bad = CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 513,
        snapshot: None,
        anchor: Some(invalid),
    };
    assert!(encode_candidate_changed(&bad).is_err());
    let invalid_bytes = join(&[
        candidate_bytes(),
        u32le(3),
        span_bytes(),
        string("zi"),
        string("前字"),
    ]);
    assert!(
        decode(
            5,
            join(&[u64le(8), u32le(513), vec![0], some(invalid_bytes)])
        )
        .is_err()
    );
}

#[test]
fn candidate_changed_513_phonetic_and_encoded_input_caps_skip_whole_table() {
    let mut long_phonetic = snapshot();
    long_phonetic.phonetic = "a".repeat(4097);
    for (count, table, encoded) in [
        (513, full_snapshot(513), 0),
        (1, long_phonetic, 0),
        (1, snapshot(), 1024 * 1024 + 1),
    ] {
        let change =
            CandidateChangedRecord::from_wake(8, count, table, Some(anchor()), encoded, 0).unwrap();
        assert!(change.snapshot.is_none());
        assert_eq!(change.total_count, count);
        assert_eq!(change.anchor, Some(anchor()));
        roundtrip_change(&change);
    }
    let oversized_phonetic = join(&[
        string(&"a".repeat(4097)),
        u32le(1),
        candidate_bytes(),
        vec![0],
    ]);
    assert!(
        decode(
            5,
            join(&[u64le(8), u32le(1), some(oversized_phonetic), vec![0]])
        )
        .is_err()
    );
}

#[test]
fn candidate_changed_expected_commit_cap_and_field_order() {
    let mut invalid = anchor();
    invalid.expected_commit = format!("{}字", "a".repeat(4094));
    assert_eq!(invalid.expected_commit.len(), 4097);
    let change =
        CandidateChangedRecord::from_wake(8, 513, full_snapshot(513), Some(invalid.clone()), 0, 0)
            .unwrap();
    assert!(change.anchor.is_none());
    roundtrip_change(&change);
    assert!(
        encode_candidate_changed(&CandidateChangedRecord {
            candidate_revision: 8,
            total_count: 513,
            snapshot: None,
            anchor: Some(invalid.clone())
        })
        .is_err()
    );
    let invalid_bytes = join(&[
        candidate_bytes(),
        u32le(2),
        span_bytes(),
        string("zi"),
        string(&invalid.expected_commit),
    ]);
    assert!(
        decode(
            5,
            join(&[u64le(8), u32le(513), vec![0], some(invalid_bytes)])
        )
        .is_err()
    );
    // expected_commit 必须在 expected_preedit 之后且保留完整前缀，不只编码 candidate.text。
    roundtrip_change(&CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 513,
        snapshot: None,
        anchor: Some(anchor()),
    });
    let mut boundary = anchor();
    boundary.expected_commit = format!("{}字", "a".repeat(4093));
    assert_eq!(boundary.expected_commit.len(), 4096);
    roundtrip_change(&CandidateChangedRecord {
        candidate_revision: 8,
        total_count: 513,
        snapshot: None,
        anchor: Some(boundary),
    });
}

fn result_body(status: u32, kind: u32, code: u64) -> Vec<u8> {
    schema(if status == 0 {
        if kind == 1 {
            join(&[u32le(1), u64le(21)])
        } else {
            string("改")
        }
    } else {
        u64le(code)
    })
}
fn result_header(status: u32, kind: u32, code: u64, payload: &[u8]) -> LxAiResult {
    let id = effect_identity(if kind == 3 {
        15
    } else if kind == 2 {
        5
    } else {
        2
    });
    LxAiResult {
        size: 192,
        version: 1,
        identity: native_identity(id),
        status,
        kind,
        error_code: code,
        payload: bytes(payload),
        proof: bytes(&[]),
        reserved0: 0,
        reserved1: 0,
    }
}

#[test]
fn result_all_legal_status_kind_error_combinations() {
    for kind in 1..=3 {
        for (status, code) in [(0, 0), (1, 1), (1, 2), (1, 3), (1, 4), (1, 5), (2, 6)] {
            let payload = result_body(status, kind, code);
            let output = if status != 0 {
                None
            } else {
                Some(match kind {
                    1 => TrackBCProviderOutput::SuccessRank { order: vec![21] },
                    2 => TrackBCProviderOutput::SuccessContinuation {
                        suffix: "改".into(),
                    },
                    _ => TrackBCProviderOutput::SuccessRewrite {
                        result: "改".into(),
                    },
                })
            };
            let expected = TrackBCProviderResult {
                identity: effect_identity(if kind == 3 {
                    15
                } else if kind == 2 {
                    5
                } else {
                    2
                }),
                status: TrackBCPhysicalStatus::from_wire(status).unwrap(),
                kind: TrackBCKind::from_wire(kind).unwrap(),
                error_code: code,
                payload_error_code: code,
                flags: 0,
                proof: vec![],
                output,
            };
            assert_eq!(expected.validate(), Ok(()));
            assert_eq!(
                decode_track_bc_result(&result_header(status, kind, code, &payload), &payload)
                    .unwrap(),
                expected
            );
        }
    }
}

#[test]
fn result_illegal_status_kind_error_combinations() {
    for kind in 0..=4 {
        for status in 0..=3 {
            for code in 0..=7 {
                let legal = (1..=3).contains(&kind)
                    && ((status == 0 && code == 0)
                        || (status == 1 && (1..=5).contains(&code))
                        || (status == 2 && code == 6));
                if legal {
                    continue;
                }
                let payload = result_body(status, kind, code);
                assert!(
                    decode_track_bc_result(&result_header(status, kind, code, &payload), &payload)
                        .is_err(),
                    "status={status} kind={kind} code={code}"
                );
            }
        }
    }
    let payload = result_body(1, 1, 2);
    assert!(decode_track_bc_result(&result_header(1, 1, 1, &payload), &payload).is_err());
}

#[test]
fn result_nonempty_or_nonnull_proof_rejected() {
    let payload = result_body(0, 1, 0);
    let proof = [1u8];
    let mut header = result_header(0, 1, 0, &payload);
    header.proof = bytes(&proof);
    assert!(decode_track_bc_result(&header, &payload).is_err());
    header.proof.len = 0;
    assert!(decode_track_bc_result(&header, &payload).is_err());
}

#[test]
fn native_flags_reserved_padding_size_version_rejected() {
    let payload = schema(u32le(1));
    for field in 0..8 {
        let mut header = event_header(2, &payload);
        match field {
            0 => header.flags = 1,
            1 => header.reserved0 = 1,
            2 => header.reserved1 = 1,
            3 => header.payload._pad = 1,
            4 => header.size = 175,
            5 => header.version = 2,
            6 => header.payload.ptr = core::ptr::null(),
            _ => header.payload.len += 1,
        }
        assert!(
            decode_track_bc_event(&header, &payload).is_err(),
            "event field={field}"
        );
    }
    let payload = result_body(0, 1, 0);
    for field in 0..7 {
        let mut header = result_header(0, 1, 0, &payload);
        match field {
            0 => header.reserved0 = 1,
            1 => header.reserved1 = 1,
            2 => header.payload._pad = 1,
            3 => header.proof._pad = 1,
            4 => header.size = 191,
            5 => header.version = 2,
            _ => header.payload.len += 1,
        }
        assert!(
            decode_track_bc_result(&header, &payload).is_err(),
            "result field={field}"
        );
    }
}

#[test]
fn schema_option_bool_enum_trailing_and_truncation_rejected() {
    let mut payload = schema(u32le(1));
    payload[0] = 2;
    assert!(decode_track_bc_event(&event_header(2, &payload), &payload).is_err());
    assert!(decode(4, join(&[u32le(0), vec![2], u32le(1)])).is_err());
    assert!(decode(11, vec![2]).is_err());
    assert!(decode(1, join(&[u32le(99), u64le(2)])).is_err());
    assert!(decode(21, vec![]).is_err());
    assert!(decode(2, join(&[u32le(1), vec![0]])).is_err());
    let good = schema(join(&[u32le(0), some(u64le(21)), u32le(1)]));
    for length in 0..good.len() {
        let truncated = &good[..length];
        assert!(decode_track_bc_event(&event_header(4, truncated), truncated).is_err());
    }
}

#[test]
fn absent_option_consumes_no_phantom_record() {
    let value = decode(4, join(&[u32le(0), vec![0], u32le(3)])).unwrap();
    assert_eq!(
        value.payload,
        TrackBCEventPayload::UserNavigate {
            display_index: 0,
            stable_id: None,
            navigation_kind: NavKind::Accessibility
        }
    );
    assert!(decode(4, join(&[u32le(0), vec![0], u64le(21), u32le(3)])).is_err());
    let copy_only = join(&[
        string("字"),
        string("字"),
        span_bytes(),
        vec![0],
        u64le(0x1_0000_0001),
        u64le(0),
    ]);
    let mut expected = target(0);
    expected.proof = None;
    assert_eq!(
        decode(14, copy_only).unwrap().payload,
        TrackBCEventPayload::RewritePreview { target: expected }
    );
}

#[test]
fn invalid_utf8_and_nonzero_string_padding_rejected() {
    let bad_utf8 = join(&[
        u64le(14),
        u64le(18),
        u32le(1),
        vec![0xff, 0, 0, 0],
        u64le(1),
    ]);
    assert!(decode(15, bad_utf8).is_err());
    let bad_pad = join(&[
        u64le(14),
        u64le(18),
        u32le(1),
        vec![b'a', 1, 0, 0],
        u64le(1),
    ]);
    assert!(decode(15, bad_pad).is_err());
    for text in [
        join(&[u32le(1), vec![0xff, 0, 0, 0]]),
        join(&[u32le(1), vec![b'a', 0, 1, 0]]),
    ] {
        let payload = schema(text);
        assert!(decode_track_bc_result(&result_header(0, 3, 0, &payload), &payload).is_err());
    }
}

#[test]
fn result_schema_trailing_counts_and_text_caps_rejected() {
    for payload in [
        join(&[u32le(2), u32le(1), u64le(21)]),
        schema(join(&[u32le(1), u64le(21), vec![0]])),
        schema(u32le(u32::MAX)),
        schema(join(&[u32le(2), u64le(21), u64le(21)])),
        schema(join(&[u32le(1), u64le(0)])),
    ] {
        assert!(decode_track_bc_result(&result_header(0, 1, 0, &payload), &payload).is_err());
    }
    for (kind, text) in [
        (2, "a".repeat(4097)),
        (3, "a".repeat(4001)),
        (3, "字".repeat(1366)),
    ] {
        let payload = schema(string(&text));
        assert!(decode_track_bc_result(&result_header(0, kind, 0, &payload), &payload).is_err());
    }
}

#[test]
fn input_result_effect_and_domain_batch_caps_rejected() {
    let payload = vec![0u8; 1024 * 1024 + 1];
    assert!(decode_track_bc_event(&event_header(2, &payload), &payload).is_err());
    let payload = vec![0u8; 64 * 1024 + 1];
    assert!(decode_track_bc_result(&result_header(0, 2, 0, &payload), &payload).is_err());
    let effect = TrackBCEffect {
        identity: effect_identity(6),
        payload: TrackBCEffectPayload::ContinuationReady {
            text_bytes: 1024 * 1024 + 1,
            anchor_revision: 10,
            continuation: ContinuationRecord {
                anchor: anchor(),
                suffix: "a".repeat(1024 * 1024 + 1),
                continuation_nonce: 15,
            },
        },
    };
    assert!(encode_track_bc_effect(&effect).is_err());
    assert!(
        TrackBCBudget {
            batch_bytes: 2 * 1024 * 1024 + 1,
            ..Default::default()
        }
        .validate()
        .is_err()
    );
    assert!(
        TrackBCBudget {
            effect_count: 17,
            ..Default::default()
        }
        .validate()
        .is_err()
    );
}

#[test]
fn checked_span_count_and_legacy_width_overflow_rejected() {
    // 外层 snapshot 中 key_span=u16::MAX+1：不允许饱和截断。
    let bad_candidate = join(&[u64le(21), u32le(0), u32le(65536), u32le(2), string("字")]);
    assert!(
        decode(
            5,
            join(&[
                u64le(8),
                u32le(1),
                vec![1],
                string("zi"),
                u32le(1),
                bad_candidate,
                vec![0, 0]
            ])
        )
        .is_err()
    );
    assert!(decode(6, join(&[u64le(7), u32le(u32::MAX)])).is_err());
    let bad_span = join(&[
        candidate_bytes(),
        u32le(2),
        u64le(u64::MAX),
        u64le(1),
        string("zi"),
        string("前字"),
    ]);
    assert!(decode(17, join(&[u64le(15), bad_span, string("续")])).is_err());
    let mut payload = schema(join(&[order_bytes(), u64le(12), u64le(u64::MAX)]));
    let mut header = event_header(8, &payload);
    header.identity.publication_revision = u64::MAX;
    assert!(decode_track_bc_event(&header, &payload).is_err());
    payload = schema(join(&[u64le(14), u64le(18), u32le(u32::MAX)]));
    assert!(decode_track_bc_event(&event_header(15, &payload), &payload).is_err());
}

#[test]
fn prepared_and_installed_are_distinct_nonempty_records() {
    let prepared = TrackBCEffect {
        identity: effect_identity(3),
        payload: TrackBCEffectPayload::RankPrepared {
            order_count: 1,
            publication_revision: 9,
            order: order(),
        },
    };
    let installed = TrackBCEffect {
        identity: effect_identity(4),
        payload: TrackBCEffectPayload::RankInstalled {
            order_count: 1,
            publication_revision: 9,
            receipt: InstallReceipt {
                prepared_request_id: 12,
                publication_revision: 9,
                frame_generation: 11,
            },
        },
    };
    assert_ne!(prepared.wire_tag(), installed.wire_tag());
    assert_ne!(
        encode_track_bc_effect(&prepared).unwrap(),
        encode_track_bc_effect(&installed).unwrap()
    );
    assert_eq!(
        encode_track_bc_effect(&installed).unwrap(),
        schema(join(&[u64le(12), u64le(9), u64le(11)]))
    );
}

#[test]
fn effect_apply_rewrite_union_fixture() {
    let mut id = effect_identity(13);
    id.apply_nonce = 15;
    let effect = TrackBCEffect {
        identity: id,
        payload: TrackBCEffectPayload::ApplyDecision {
            publication_mode: PublicationMode::Rewrite,
            consumed_nonce: 15,
            payload: ApplyDecision::Rewrite(ApplyPermit {
                result: "改".into(),
                selected_range: span(),
                proof: Some(proof()),
                result_revision: 19,
                apply_nonce: 15,
                apply_mode: RewriteApplyMode::OwnedApply,
            }),
        },
    };
    assert_eq!(effect.validate(), Ok(()));
    assert_eq!(effect.payload.arguments().unwrap(), (2, 15));
    assert_eq!(
        encode_track_bc_effect(&effect).unwrap(),
        schema(join(&[
            string("改"),
            span_bytes(),
            some(proof_bytes()),
            u64le(19),
            u64le(15),
            u32le(1)
        ]))
    );
}
