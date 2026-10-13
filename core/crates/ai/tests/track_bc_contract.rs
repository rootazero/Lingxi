#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::CandidateItem;
use ai::track_bc::*;

fn identity() -> TrackBCIdentity {
    TrackBCIdentity {
        session_id: 1,
        generation: 2,
        request_id: 0,
        cohort_id: 0,
        client_token: 3,
        activation_token: 4,
        input_epoch: 5,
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
fn candidate(id: u64, index: u32) -> Candidate {
    Candidate {
        stable_id: id,
        base_index: index,
        key_span: 2,
        kind: CandidateKind::Word,
        text: "词".into(),
    }
}
fn anchor() -> FullSpanAnchor {
    FullSpanAnchor::from_committed_prefix(
        candidate(1, 0),
        2,
        Utf16Span {
            location: 10,
            length: 4,
        },
        "已ni".into(),
        "已",
    )
    .unwrap()
}
fn snapshot(n: usize) -> FullSnapshot {
    FullSnapshot {
        phonetic: "ni".into(),
        candidates: (0..n).map(|i| candidate(i as u64 + 1, i as u32)).collect(),
        anchor: Some(anchor()),
    }
}
fn target() -> CPreviewTarget {
    CPreviewTarget {
        original: "甲".into(),
        redacted: "甲".into(),
        selected_range: Utf16Span {
            location: 10,
            length: 1,
        },
        proof: None,
        config_revision: 1,
        confirm_nonce: 0,
    }
}
fn preview() -> RewritePreviewResult {
    RewritePreviewResult {
        result: "乙".into(),
        result_revision: 1,
        apply_nonce: 9,
        apply_mode: RewriteApplyMode::CopyOnly,
    }
}
fn permit() -> ApplyPermit {
    ApplyPermit {
        result: "乙".into(),
        selected_range: target().selected_range,
        proof: None,
        result_revision: 1,
        apply_nonce: 9,
        apply_mode: RewriteApplyMode::CopyOnly,
    }
}
fn event(payload: TrackBCEventPayload) -> TrackBCEvent {
    TrackBCEvent {
        identity: event_identity(&payload),
        now_ms: 100,
        flags: 0,
        payload,
    }
}
fn effect(payload: TrackBCEffectPayload) -> TrackBCEffect {
    TrackBCEffect {
        identity: effect_identity(&payload),
        payload,
    }
}

fn event_identity(payload: &TrackBCEventPayload) -> TrackBCIdentity {
    let mut id = identity();
    match payload {
        TrackBCEventPayload::CandidateChanged(change) => {
            id.candidate_revision = change.candidate_revision
        }
        TrackBCEventPayload::ContextChanged {
            context_revision, ..
        } => id.context_revision = *context_revision,
        TrackBCEventPayload::OrderInstall {
            prepared_request_id,
            prepared_publication_revision,
            ..
        } => {
            id.request_id = *prepared_request_id;
            id.cohort_id = 1;
            id.publication_revision = *prepared_publication_revision;
        }
        TrackBCEventPayload::OrderPublished {
            prepared_request_id,
            publication_revision,
            frame_generation,
            ..
        } => {
            id.request_id = *prepared_request_id;
            id.cohort_id = 1;
            id.publication_revision = *publication_revision;
            id.frame_generation = *frame_generation;
        }
        TrackBCEventPayload::Cancel { request_id, .. } => {
            id.request_id = *request_id;
            id.cohort_id = 1;
        }
        TrackBCEventPayload::RewriteConfirm { transaction_id, .. } => {
            id.transaction_id = *transaction_id
        }
        TrackBCEventPayload::RewriteApply {
            transaction_id,
            apply_nonce,
            ..
        } => {
            id.transaction_id = *transaction_id;
            id.apply_nonce = *apply_nonce;
        }
        TrackBCEventPayload::ContinuationAccept {
            continuation_nonce, ..
        }
        | TrackBCEventPayload::ContinuationDismiss { continuation_nonce } => {
            id.anchor_revision = 1;
            id.apply_nonce = *continuation_nonce;
        }
        _ => {}
    }
    if id.request_id != 0 && id.transaction_id == 0 {
        id.composition_revision = 1;
        id.candidate_revision = 1;
        id.publication_revision = id.publication_revision.max(1);
        id.frame_generation = id.frame_generation.max(1);
    }
    id
}

fn effect_identity(payload: &TrackBCEffectPayload) -> TrackBCIdentity {
    let mut id = identity();
    id.composition_revision = 1;
    id.candidate_revision = 1;
    id.publication_revision = 1;
    id.frame_generation = 1;
    match payload {
        TrackBCEffectPayload::RankRequest { request_id, .. }
        | TrackBCEffectPayload::CancelRequest { request_id, .. }
        | TrackBCEffectPayload::LocalBusy { request_id, .. }
        | TrackBCEffectPayload::StaleDropped { request_id, .. } => {
            id.request_id = *request_id;
            id.cohort_id = 1;
        }
        TrackBCEffectPayload::RankPrepared {
            publication_revision,
            ..
        } => {
            id.request_id = 1;
            id.cohort_id = 1;
            id.publication_revision = *publication_revision;
        }
        TrackBCEffectPayload::RankInstalled { receipt, .. } => {
            id.request_id = receipt.prepared_request_id;
            id.cohort_id = 1;
            id.publication_revision = receipt.publication_revision;
            id.frame_generation = receipt.frame_generation;
        }
        TrackBCEffectPayload::ContinuationRequest { request_id, .. } => {
            id.request_id = *request_id;
            id.cohort_id = 1;
            id.anchor_revision = 1;
        }
        TrackBCEffectPayload::ContinuationReady {
            anchor_revision,
            continuation,
            ..
        } => {
            id.anchor_revision = *anchor_revision;
            id.apply_nonce = continuation.continuation_nonce;
        }
        TrackBCEffectPayload::HideContinuation {
            anchor_revision, ..
        } => id.anchor_revision = *anchor_revision,
        TrackBCEffectPayload::RewritePreview { transaction_id, .. } => {
            id.transaction_id = *transaction_id
        }
        TrackBCEffectPayload::RewriteResult {
            transaction_id,
            preview,
        } => {
            id.transaction_id = *transaction_id;
            id.apply_nonce = preview.apply_nonce;
        }
        TrackBCEffectPayload::RewriteRequest { transaction_id, .. } => {
            id.transaction_id = *transaction_id;
            id.request_id = 1;
        }
        TrackBCEffectPayload::ApplyDecision {
            payload: ai::ApplyDecision::Rewrite(value),
            ..
        } => {
            id.transaction_id = 1;
            id.apply_nonce = value.apply_nonce;
        }
        TrackBCEffectPayload::ApplyDecision {
            payload: ai::ApplyDecision::Continuation(value),
            ..
        } => {
            id.anchor_revision = 1;
            id.apply_nonce = value.continuation_nonce;
        }
        _ => {}
    }
    id
}

#[test]
fn candidate_conversion_never_clamps_or_expands_legacy_u16() {
    let c = candidate(1, 0);
    let internal: CandidateItem = c.clone().into_internal().unwrap();
    let _: u16 = internal.key_span();
    let _: u16 = internal.base_rank();
    assert_eq!(internal.key_span(), 2);
    assert_eq!(internal.kind(), ai::CandidateKind::Word);
    for value in [512, 65535, 65536, u32::MAX] {
        assert!(candidate(1, value).into_internal().is_err());
    }
    let mut overflow = c;
    overflow.key_span = 65536;
    assert!(overflow.into_internal().is_err());
    let mut big_anchor = anchor();
    big_anchor.candidate.base_index = 70000;
    assert!(big_anchor.validate().is_ok());
    assert_eq!(big_anchor.candidate.base_index, 70000);
}

#[test]
fn candidate_kind_mapping_rejects_unknown_wire_values() {
    let cases = [
        (1, CandidateKind::Sentence, 0),
        (2, CandidateKind::Word, 1),
        (3, CandidateKind::Char, 2),
        (4, CandidateKind::Raw, 3),
        (5, CandidateKind::Completion, 4),
    ];
    for (wire, kind, legacy) in cases {
        assert_eq!(CandidateKind::from_wire(wire), Some(kind));
        assert_eq!(kind.wire_value(), wire);
        assert_eq!(kind.track_a_value(), legacy);
    }
    for unknown in [0, 6, u32::MAX] {
        assert_eq!(CandidateKind::from_wire(unknown), None);
    }
    assert_eq!(PublicationMode::Continuation.wire_value(), 1);
    assert_eq!(PublicationMode::Rewrite.wire_value(), 2);
    assert_eq!(RewriteApplyMode::OwnedApply.wire_value(), 1);
    assert_eq!(RewriteApplyMode::CopyOnly.wire_value(), 2);
    assert_eq!(TimerKind::from_wire(3), Some(TimerKind::ContDeadline));
    // 2026-10-13 修订：2 = Cloud（用户授权的正式云端）；3 起仍拒绝。
    assert_eq!(CloudPolicy::from_wire(3), None);
    assert_eq!(ProofSource::from_wire(2), None);
    macro_rules! mapping {
        ($ty:ty, $($variant:ident = $wire:literal),+ $(,)?) => {
            $(assert_eq!(<$ty>::from_wire($wire), Some(<$ty>::$variant));
              assert_eq!(<$ty>::$variant.wire_value(), $wire);)+
            assert_eq!(<$ty>::from_wire(u32::MAX), None);
        };
    }
    mapping!(
        CancelKind,
        Generation = 1,
        User = 2,
        Deadline = 3,
        Deactivate = 4,
        Secure = 5,
        Config = 6
    );
    mapping!(
        Reason,
        Stale = 1,
        Dismiss = 2,
        Reset = 3,
        Deactivate = 4,
        Secure = 5,
        Config = 6,
        InvalidProof = 7,
        ProviderFailure = 8,
        Capacity = 9,
        Busy = 10,
        Unavailable = 11,
        PublicationFailed = 12
    );
    mapping!(
        DropReason,
        Stale = 1,
        Dismiss = 2,
        Reset = 3,
        Deactivate = 4,
        Secure = 5,
        Config = 6,
        InvalidProof = 7,
        ProviderFailure = 8,
        Capacity = 9,
        Busy = 10,
        Unavailable = 11,
        PublicationFailed = 12
    );
    mapping!(
        TimerKind,
        Debounce = 1,
        RankDeadline = 2,
        ContDeadline = 3,
        CDeadline = 4
    );
    mapping!(
        KeyMutationKind,
        PhoneticMutation = 1,
        SeparatorMutation = 2,
        OtherMutation = 3
    );
    mapping!(
        CommitKind,
        OwnCommit = 1,
        ContinuationPublication = 2,
        CPublication = 3
    );
    mapping!(CommitOutcome, Success = 0, Failure = 1, Unknown = 2);
    mapping!(NavKind, Keyboard = 1, Mouse = 2, Accessibility = 3);
    mapping!(OrderIntent, Apply = 1, Copy = 2);
    mapping!(RewriteApplyMode, OwnedApply = 1, CopyOnly = 2);
    mapping!(PublicationMode, Continuation = 1, Rewrite = 2);
    mapping!(CloudPolicy, Disabled = 0, MockOnly = 1, Cloud = 2);
    mapping!(ProofSource, OwnCommit = 1);
    mapping!(TrackBCKind, Rank = 1, Continuation = 2, Rewrite = 3);
    mapping!(
        TrackBCPhysicalStatus,
        Success = 0,
        Failure = 1,
        Cancelled = 2
    );
    mapping!(
        TrackBCErrorCode,
        None = 0,
        ProviderFailure = 1,
        LocalBusy = 2,
        LocalUnavailable = 3,
        Transport = 4,
        GateRejected = 5,
        Cancelled = 6,
        Timeout = 7
    );
}

#[test]
fn anchors_preserve_full_committed_prefix_and_reject_invalid_spans_and_caps() {
    let a = anchor();
    assert_eq!(a.expected_commit, "已词");
    let no_prefix =
        FullSpanAnchor::from_committed_prefix(candidate(1, 0), 2, a.marked_range, "ni".into(), "")
            .unwrap();
    assert_eq!(no_prefix.expected_commit, "词");
    assert!(a.validate_committed_prefix("已").is_ok());
    assert!(a.validate_committed_prefix("假").is_err());
    let mut forged = a.clone();
    forged.expected_commit = "错误".into();
    assert!(forged.validate().is_err());
    let mut big = a.clone();
    big.candidate.base_index = u32::MAX;
    let request = ContinuationProviderRequest {
        anchor: big,
        context: ContextRecord { segments: vec![] },
    };
    assert!(request.anchor.validate().is_ok());
    assert_eq!(request.anchor.candidate.base_index, u32::MAX);
    let mut bad = a.clone();
    bad.phonetic_len = 3;
    assert!(bad.validate().is_err());
    bad = a.clone();
    bad.expected_commit = "x".repeat(4097);
    assert!(bad.validate().is_err());
    bad = a.clone();
    bad.expected_preedit = "x".repeat(4097);
    assert!(bad.validate().is_err());
    bad = a.clone();
    bad.candidate.text = "x".repeat(1025);
    assert!(bad.validate().is_err());
    bad = a;
    bad.marked_range.location = u64::MAX;
    assert!(bad.validate().is_err());
}

#[test]
fn complete_snapshot_rejects_513_nonanchor_overflow_and_phonetic_overflow() {
    assert!(snapshot(512).validate().is_ok());
    assert!(snapshot(513).validate().is_err());
    let mut s = snapshot(100);
    s.candidates[99].text = "x".repeat(1025);
    assert!(s.validate().is_err());
    let skipped = CandidateChanged::capacity_skip(100, Some(anchor()));
    assert!(skipped.snapshot.is_none());
    assert!(skipped.anchor.is_some());
    assert!(skipped.validate().is_ok());
    let mut bad = anchor();
    bad.expected_commit = "x".repeat(4097);
    assert!(
        CandidateChanged::capacity_skip(513, Some(bad))
            .anchor
            .is_none()
    );
    let skip = CandidateChanged::from_wake(2, 100, s.clone(), Some(anchor()), 0, 0).unwrap();
    assert!(skip.snapshot.is_none() && skip.anchor.is_some());
    for (encoded, owned) in [(1_048_577, 0), (0, 8_388_609)] {
        let skip =
            CandidateChanged::from_wake(2, 1, snapshot(1), Some(anchor()), encoded, owned).unwrap();
        assert!(skip.snapshot.is_none() && skip.anchor.is_some());
    }
    let mut no_anchor = snapshot(1);
    no_anchor.anchor = None;
    assert!(
        CandidateChanged {
            candidate_revision: 1,
            total_count: 1,
            snapshot: Some(no_anchor),
            anchor: None
        }
        .validate()
        .is_ok()
    );
    for count in [0, 100, 513, u32::MAX] {
        assert!(
            CandidateChanged::capacity_skip(count, Some(anchor()))
                .validate()
                .is_ok()
        );
    }
    s = snapshot(1);
    s.phonetic = "x".repeat(4097);
    assert!(s.validate().is_err());
    s = snapshot(2);
    s.candidates[1].stable_id = 1;
    assert!(s.validate().is_err());
    s = snapshot(2);
    s.candidates[1].base_index = 0;
    assert!(s.validate().is_err());
    s = snapshot(2);
    s.candidates[0].stable_id = 0;
    assert!(s.validate().is_err());
}

#[test]
fn candidate_changed_requires_count_and_equal_outer_anchor_without_partial_decode() {
    let mut changed = CandidateChanged {
        candidate_revision: 1,
        total_count: 2,
        snapshot: Some(snapshot(2)),
        anchor: Some(anchor()),
    };
    assert!(changed.validate().is_ok());
    changed.total_count = 1;
    assert!(changed.validate().is_err());
    changed.total_count = 2;
    changed.anchor = None;
    assert!(changed.validate().is_err());
    let mut s = snapshot(2);
    s.anchor.as_mut().unwrap().candidate.stable_id = 3;
    assert!(s.validate().is_err());
}

#[test]
fn order_is_a_full_permutation_and_optional_anchor_is_new_first_candidate() {
    let s = snapshot(3);
    let mut order = CandidateOrder {
        ids: vec![3, 1, 2],
        anchor: None,
    };
    assert!(order.validate_against(&s).is_ok());
    for bad in [vec![1, 2], vec![1, 1, 3], vec![1, 2, 4], vec![0, 2, 3]] {
        order.ids = bad;
        assert!(order.validate_against(&s).is_err());
    }
    order.ids = vec![3, 1, 2];
    order.anchor = Some(anchor());
    assert!(order.validate_against(&s).is_err());
}

#[test]
fn context_limits_are_total_bytes_and_segments_without_truncation() {
    let mut c = ContextRecord {
        segments: vec![ContextSegment {
            segment_id: 1,
            text: "x".repeat(4096),
        }],
    };
    assert!(c.validate().is_ok());
    c.segments.push(ContextSegment {
        segment_id: 2,
        text: "a".into(),
    });
    assert!(c.validate().is_err());
    c.segments = (0..64)
        .map(|i| ContextSegment {
            segment_id: i + 1,
            text: String::new(),
        })
        .collect();
    assert!(c.validate().is_ok());
    c.segments.push(ContextSegment {
        segment_id: 65,
        text: String::new(),
    });
    assert!(c.validate().is_err());
}

#[test]
fn proof_checks_utf16_substring_boundaries_not_cursor_or_text_hash() {
    let mut p = CommitProof {
        segment_id: 1,
        source: ProofSource::OwnCommit,
        range: Utf16Span {
            location: 10,
            length: 4,
        },
        original: "😀".into(),
        expected_replacement_range: Utf16Span {
            location: 11,
            length: 2,
        },
    };
    assert!(p.validate_against_owned("甲😀乙").is_ok());
    for (location, length, original, valid) in [
        (10, 0, "", true),
        (11, 0, "", true),
        (14, 0, "", true),
        (12, 0, "", false),
        (10, 1, "甲", true),
        (13, 1, "乙", true),
        (11, 1, "", false),
    ] {
        let check = CommitProof {
            expected_replacement_range: Utf16Span { location, length },
            original: original.into(),
            ..p.clone()
        };
        assert_eq!(check.validate_against_owned("甲😀乙").is_ok(), valid);
    }
    assert!(p.validate_against_owned("甲😀乙尾").is_err());
    assert!(p.validate_against_owned("甲丙丁乙").is_err());
    p.expected_replacement_range.location = 12;
    assert!(p.validate_against_owned("甲😀乙").is_err());
    p.expected_replacement_range.location = 15;
    assert!(p.validate().is_err());
    p.range.location = u64::MAX;
    assert!(p.validate().is_err());
}

#[test]
fn c_text_and_owned_apply_require_caps_proof_and_nonzero_nonce() {
    let mut t = target();
    assert!(t.validate().is_ok());
    t.original = "x".repeat(4001);
    assert!(t.validate().is_err());
    t.original = "甲".repeat(1366);
    assert!(t.validate().is_err());
    let mut p = permit();
    assert!(p.validate().is_ok());
    p.apply_mode = RewriteApplyMode::OwnedApply;
    assert!(p.validate().is_err());
    p = permit();
    p.apply_nonce = 0;
    assert!(p.validate().is_err());
    let mut r = preview();
    r.result = "x".repeat(4001);
    assert!(r.validate().is_err());
    let send = RewriteSend {
        system: "保持原意、修正明显表达问题并使文字自然".into(),
        redacted: "x".repeat(4097),
        config_revision: 1,
    };
    assert!(send.validate().is_err());
}

#[test]
fn event_tags_cover_twenty_payloads_and_reject_bad_metadata() {
    use TrackBCEventPayload::*;
    let events = vec![
        KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: 2,
        },
        Delete { count: 1 },
        L1Commit {
            kind: CommitKind::OwnCommit,
            outcome: CommitOutcome::Success,
            segment_id: 1,
            proof: None,
        },
        UserNavigate {
            display_index: 0,
            stable_id: None,
            navigation_kind: NavKind::Keyboard,
        },
        CandidateChanged(CandidateChangedRecord {
            candidate_revision: 1,
            total_count: 1,
            snapshot: Some(snapshot(1)),
            anchor: Some(anchor()),
        }),
        ContextChanged {
            context_revision: 1,
            context: ContextRecord { segments: vec![] },
        },
        Timer {
            timer_kind: TimerKind::Debounce,
            deadline_ms: 100,
            timer_token: 1,
        },
        OrderInstall {
            order: CandidateOrder {
                ids: vec![1],
                anchor: None,
            },
            prepared_request_id: 1,
            prepared_publication_revision: 1,
        },
        Activate {
            activation_token: 4,
            client_token: 3,
            session_id: 1,
        },
        Deactivate {
            activation_token: 4,
            reason: Reason::Deactivate,
        },
        SecureChanged { secure: true },
        ConfigChanged {
            config_revision: 1,
            provider_capability_revision: 1,
            local_enabled: true,
            continuation_enabled: true,
            cloud_policy: CloudPolicy::MockOnly,
        },
        Cancel {
            request_id: 1,
            cancel_kind: CancelKind::User,
        },
        RewritePreview { target: target() },
        RewriteConfirm {
            transaction_id: 1,
            confirm_nonce: 7,
            confirmed_redacted: "甲".into(),
            config_revision: 1,
        },
        RewriteApply {
            transaction_id: 1,
            apply_nonce: 9,
            result_revision: 1,
            intent: OrderIntent::Copy,
        },
        ContinuationAccept {
            continuation_nonce: 8,
            anchor: anchor(),
            suffix: "后".into(),
        },
        ContinuationDismiss {
            continuation_nonce: 8,
        },
        Reset {
            reason: Reason::Reset,
        },
        OrderPublished {
            prepared_request_id: 1,
            publication_revision: 1,
            frame_generation: 1,
            geometry_revision: 1,
        },
    ];
    assert_eq!(events.len(), 20);
    for (i, payload) in events.into_iter().enumerate() {
        let mut value = event(payload);
        assert_eq!(value.wire_tag(), i as u32 + 1);
        assert!(value.validate().is_ok(), "event {}", i + 1);
        assert!(value.validate_reserved(0, 0).is_ok());
        assert!(value.validate_reserved(0, 1).is_err());
        value.flags = 1;
        assert!(value.validate().is_err());
        value.flags = 0;
        value.identity.activation_token = 0;
        assert!(value.validate().is_err());
    }
    let mut e = event(Delete { count: 0 });
    assert!(e.validate().is_err());
    e.payload = Delete { count: 4097 };
    assert!(e.validate().is_err());
    e.payload = Delete { count: 4096 };
    assert!(e.validate().is_ok());
    e.flags = 1;
    assert!(e.validate().is_err());
    e.flags = 0;
    e.identity.client_token = 0;
    assert!(e.validate().is_err());
    e = event(KeyInput {
        key: KeyMutationKind::OtherMutation,
        metadata_generation: 1,
    });
    assert!(e.validate().is_err());
    e = event(RewritePreview { target: target() });
    assert!(e.validate().is_ok());
    if let RewritePreview { target } = &mut e.payload {
        target.confirm_nonce = 1;
    }
    assert!(e.validate().is_err());
    e = event(L1Commit {
        kind: CommitKind::OwnCommit,
        outcome: CommitOutcome::Unknown,
        segment_id: 1,
        proof: Some(CommitProof {
            segment_id: 1,
            source: ProofSource::OwnCommit,
            range: target().selected_range,
            original: "甲".into(),
            expected_replacement_range: target().selected_range,
        }),
    });
    assert!(e.validate().is_err());
}

#[test]
fn effect_tags_cover_fifteen_and_validate_redundant_fields() {
    use TrackBCEffectPayload::*;
    let effects = vec![
        RankWake {
            timer_kind: TimerKind::Debounce,
            deadline_ms: 100,
            timer_token: 1,
        },
        RankRequest {
            track: 2,
            request_id: 1,
            request: RankProviderRequest {
                snapshot: snapshot(1),
                context: ContextRecord { segments: vec![] },
            },
        },
        RankPrepared {
            order_count: 1,
            publication_revision: 1,
            order: CandidateOrder {
                ids: vec![1],
                anchor: None,
            },
        },
        RankInstalled {
            order_count: 1,
            publication_revision: 1,
            receipt: InstallReceipt {
                prepared_request_id: 1,
                publication_revision: 1,
                frame_generation: 1,
            },
        },
        ContinuationRequest {
            track: 2,
            request_id: 1,
            request: ContinuationProviderRequest {
                anchor: anchor(),
                context: ContextRecord { segments: vec![] },
            },
        },
        ContinuationReady {
            text_bytes: 3,
            anchor_revision: 1,
            continuation: ContinuationRecord {
                anchor: anchor(),
                suffix: "后".into(),
                continuation_nonce: 8,
            },
        },
        HideContinuation {
            reason: Reason::Dismiss,
            anchor_revision: 1,
        },
        CancelRequest {
            cancel_kind: CancelKind::User,
            request_id: 1,
            cancel: CancelRecord {
                reason: CancelKind::User,
            },
        },
        LocalBusy {
            slot: 1,
            request_id: 1,
            busy: BusyRecord {
                reason: Reason::Busy,
            },
        },
        LocalUnavailable {
            provider: 1,
            capability_revision: 1,
            unavailable: UnavailableRecord {
                reason: Reason::Unavailable,
            },
        },
        StaleDropped {
            drop_reason: DropReason::Stale,
            request_id: 1,
            stale: StaleRecord {
                reason: Reason::Stale,
            },
        },
        RewritePreview {
            transaction_id: 1,
            target: CPreviewTarget {
                confirm_nonce: 7,
                ..target()
            },
        },
        RewriteResult {
            transaction_id: 1,
            preview: preview(),
        },
        ApplyDecision {
            publication_mode: PublicationMode::Rewrite,
            consumed_nonce: 9,
            payload: ai::track_bc::ApplyDecision::Rewrite(permit()),
        },
        RewriteRequest {
            transaction_id: 1,
            send: RewriteSend {
                system: "保持原意、修正明显表达问题并使文字自然".into(),
                redacted: "甲".into(),
                config_revision: 1,
            },
        },
    ];
    assert_eq!(effects.len(), 15);
    for (i, payload) in effects.into_iter().enumerate() {
        let e = effect(payload);
        assert_eq!(e.wire_tag(), i as u32 + 1);
        assert!(e.validate().is_ok(), "effect {}", i + 1);
        let (arg0, arg1) = e.payload.arguments().unwrap();
        assert!(e.validate_arguments(arg0, arg1).is_ok());
        assert!(e.validate_arguments(arg0 ^ 128, arg1).is_err());
        assert!(e.validate_arguments(arg0, arg1 ^ 128).is_err());
        let mut bad_identity = e;
        bad_identity.identity.activation_token = 0;
        assert!(bad_identity.validate().is_err());
    }
    let bad = effect(RankPrepared {
        order_count: 2,
        publication_revision: 1,
        order: CandidateOrder {
            ids: vec![1],
            anchor: None,
        },
    });
    assert!(bad.validate().is_err());
    let bad = effect(ApplyDecision {
        publication_mode: PublicationMode::Continuation,
        consumed_nonce: 9,
        payload: ai::track_bc::ApplyDecision::Rewrite(permit()),
    });
    assert!(bad.validate().is_err());
    let cont = ContinuationApply {
        anchor: anchor(),
        suffix: "后".into(),
        continuation_nonce: 8,
    };
    let bad = effect(ApplyDecision {
        publication_mode: PublicationMode::Continuation,
        consumed_nonce: 9,
        payload: ai::track_bc::ApplyDecision::Continuation(cont),
    });
    assert!(bad.validate().is_err());
}

#[test]
fn physical_results_validate_stamp_kind_status_error_and_empty_proof() {
    let mut stamp = identity();
    stamp.request_id = 1;
    stamp.cohort_id = 1;
    stamp.composition_revision = 1;
    stamp.candidate_revision = 1;
    stamp.publication_revision = 1;
    stamp.frame_generation = 1;
    let mut r = TrackBCProviderResult {
        identity: stamp,
        status: TrackBCPhysicalStatus::Success,
        kind: TrackBCKind::Rank,
        error_code: 0,
        payload_error_code: 0,
        flags: 0,
        proof: vec![],
        output: Some(TrackBCProviderOutput::SuccessRank { order: vec![1, 2] }),
    };
    assert!(r.validate_retained(stamp, TrackBCKind::Rank).is_ok());
    let mut stale = stamp;
    stale.input_epoch += 1;
    assert!(r.validate_retained(stale, TrackBCKind::Rank).is_err());
    assert!(r.validate_retained(stamp, TrackBCKind::Rewrite).is_err());
    r.proof.push(1);
    assert!(r.validate().is_err());
    r.proof.clear();
    for bad in [vec![1, 1], vec![0], vec![1; 513]] {
        r.output = Some(TrackBCProviderOutput::SuccessRank { order: bad });
        assert!(r.validate().is_err());
    }
    r.output = Some(TrackBCProviderOutput::SuccessRank { order: vec![1, 2] });
    assert!(r.validate_reserved(0, 0).is_ok());
    assert!(r.validate_reserved(1, 0).is_err());
    r.output = Some(TrackBCProviderOutput::SuccessContinuation {
        suffix: "后".into(),
    });
    assert!(r.validate().is_err());
    r.status = TrackBCPhysicalStatus::Failure;
    assert!(r.validate().is_err());
    r.output = None;
    for code in 1..=5 {
        r.error_code = code;
        r.payload_error_code = code;
        assert!(r.validate().is_ok());
    }
    r.error_code = 1;
    r.payload_error_code = 2;
    assert!(r.validate().is_err());
    for code in [0, 6, 7, u64::MAX] {
        r.error_code = code;
        r.payload_error_code = code;
        assert!(r.validate().is_err());
    }
    r.status = TrackBCPhysicalStatus::Cancelled;
    r.error_code = 6;
    r.payload_error_code = 6;
    assert!(r.validate().is_ok());
    r.payload_error_code = 5;
    assert!(r.validate().is_err());
    r = TrackBCProviderResult {
        status: TrackBCPhysicalStatus::Success,
        kind: TrackBCKind::Continuation,
        error_code: 0,
        payload_error_code: 0,
        output: Some(TrackBCProviderOutput::SuccessContinuation {
            suffix: "x".repeat(4097),
        }),
        ..r
    };
    assert!(r.validate().is_err());
    assert_eq!(TrackBCPhysicalStatus::from_wire(3), None);
    let mut rewrite = identity();
    rewrite.request_id = 1;
    rewrite.transaction_id = 1;
    r.identity = rewrite;
    r.kind = TrackBCKind::Rewrite;
    r.payload_error_code = 0;
    for text in ["x".repeat(4001), "甲".repeat(1366)] {
        r.output = Some(TrackBCProviderOutput::SuccessRewrite { result: text });
        assert!(r.validate().is_err());
    }
    r.output = Some(TrackBCProviderOutput::SuccessRewrite {
        result: "乙".into(),
    });
    assert!(r.validate_retained(rewrite, TrackBCKind::Rewrite).is_ok());
}

#[test]
fn encoded_and_owned_budgets_reject_limits_without_saturation() {
    assert!(
        TrackBCBudget {
            input_bytes: 1048576,
            result_bytes: 65536,
            effect_bytes: 1048576,
            batch_bytes: 2097152,
            effect_count: 16,
            owned_bytes: 8388608
        }
        .validate()
        .is_ok()
    );
    let mut b = TrackBCBudget {
        input_bytes: 1048577,
        ..TrackBCBudget::default()
    };
    assert!(b.validate().is_err());
    b.input_bytes = 0;
    b.result_bytes = 65537;
    assert!(b.validate().is_err());
    b.result_bytes = 0;
    b.effect_bytes = 1048577;
    assert!(b.validate().is_err());
    b.effect_bytes = 0;
    b.batch_bytes = 2097153;
    assert!(b.validate().is_err());
    b.batch_bytes = 0;
    b.effect_count = 17;
    assert!(b.validate().is_err());
    b.effect_count = 0;
    b.owned_bytes = 8388609;
    assert!(b.validate().is_err());
    assert!(
        CandidateChanged::capacity_skip(1, Some(anchor()))
            .validate_with_budget(1048577, 0)
            .is_err()
    );
    let change = CandidateChanged::capacity_skip(1, Some(anchor()));
    assert!(change.validate_with_budget(0, 1048577).is_err());
    assert!(change.validate_with_owned_budget(0, 0, 8388609).is_err());
    let _: ai::Source = ai::Source::Keyboard;
    let _: ai::TrackBCContextSegment = ContextSegment {
        segment_id: 1,
        text: String::new(),
    };
    let wrapped = ai::SchedulerEffect::TrackBC(effect(TrackBCEffectPayload::RankWake {
        timer_kind: TimerKind::Debounce,
        deadline_ms: 100,
        timer_token: 1,
    }));
    assert!(matches!(wrapped, ai::SchedulerEffect::TrackBC(_)));
}

#[test]
fn continuation_nonce_and_suffix_caps_are_checked_without_accepting_candidates() {
    let mut c = ContinuationRecord {
        anchor: anchor(),
        suffix: "后".into(),
        continuation_nonce: 8,
    };
    assert!(c.validate().is_ok());
    c.continuation_nonce = 0;
    assert!(c.validate().is_err());
    c.continuation_nonce = 8;
    c.suffix = "x".repeat(4097);
    assert!(c.validate().is_err());
    let _: EmptyPayload = EmptyPayload {};
}
