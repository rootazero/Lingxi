#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiRuntime, BoundaryKind, BoundarySignal, Confidence, ContextBuffer, CorrectionDeliveryOutcome,
    CorrectionError, CorrectionOrigin, CorrectionSuggestion, Cursor, Generation, ProviderOutput,
    ProviderResult, ProviderStatus, ProviderUsage, SchedulerEffect, SessionId, SuggestionId,
    TextDigest, TextTarget, Track,
};

fn target() -> TextTarget {
    TextTarget::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 4))
}
fn context() -> ai::ContextWindow {
    ContextBuffer::new(SessionId::new(1)).snapshot()
}
fn signal(kind: BoundaryKind) -> BoundarySignal {
    BoundarySignal::new(
        kind,
        100,
        target(),
        kind == BoundaryKind::ExplicitCorrection,
    )
}

#[test]
fn quiet_period_creates_local_correction_request_without_cloud_track_c() {
    let mut runtime = AiRuntime::default();
    let effects = runtime.apply_boundary(
        signal(BoundaryKind::QuietPeriod),
        "测试文本".to_owned(),
        context(),
    );
    assert!(
        effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }))
    );
    assert!(!effects.iter().any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(request) if request.track() == Track::C)));
}

#[test]
fn punctuation_and_send_are_boundary_signals() {
    for kind in [BoundaryKind::Punctuation, BoundaryKind::SendAction] {
        let mut runtime = AiRuntime::default();
        let effects = runtime.apply_boundary(signal(kind), "测试".to_owned(), context());
        assert!(
            effects
                .iter()
                .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }))
        );
    }
}

#[test]
fn suggestion_requires_current_identity() {
    let suggestion = CorrectionSuggestion::new(
        SuggestionId::new(1),
        Generation::new(2),
        ai::ContextRevision::new(3),
        target(),
        TextDigest::compute("原文"),
        "修改".to_owned(),
        Confidence::new(8000).unwrap(),
        CorrectionOrigin::Boundary(BoundaryKind::QuietPeriod),
    )
    .unwrap();
    assert!(suggestion.is_current(
        Generation::new(2),
        ai::ContextRevision::new(3),
        &target(),
        TextDigest::compute("原文")
    ));
    assert!(!suggestion.is_current(
        Generation::new(3),
        ai::ContextRevision::new(3),
        &target(),
        TextDigest::compute("原文")
    ));
    assert!(!suggestion.is_current(
        Generation::new(2),
        ai::ContextRevision::new(3),
        &target(),
        TextDigest::compute("新文")
    ));
}

#[test]
fn low_confidence_and_empty_replacement_are_rejected() {
    let low = CorrectionSuggestion::new(
        SuggestionId::new(1),
        Generation::new(1),
        ai::ContextRevision::new(1),
        target(),
        TextDigest::compute("a"),
        "b".into(),
        Confidence::new(4999).unwrap(),
        CorrectionOrigin::Explicit,
    );
    assert!(matches!(low, Err(CorrectionError::LowConfidence)));
    let empty = CorrectionSuggestion::new(
        SuggestionId::new(1),
        Generation::new(1),
        ai::ContextRevision::new(1),
        target(),
        TextDigest::compute("a"),
        String::new(),
        Confidence::new(5000).unwrap(),
        CorrectionOrigin::Explicit,
    );
    assert!(matches!(empty, Err(CorrectionError::EmptyReplacement)));
}

#[test]
fn new_boundary_replaces_previous_request() {
    let mut runtime = AiRuntime::default();
    let first = runtime.apply_boundary(signal(BoundaryKind::QuietPeriod), "第一".into(), context());
    let second = runtime.apply_boundary(
        BoundarySignal::new(BoundaryKind::Punctuation, 200, target(), false),
        "第二".into(),
        context(),
    );
    assert!(
        first
            .iter()
            .any(|e| matches!(e, SchedulerEffect::WakeAt { .. }))
    );
    assert!(
        second
            .iter()
            .any(|e| matches!(e, SchedulerEffect::WakeAt { .. }))
    );
}

#[test]
fn correction_result_is_independent_delivery_channel() {
    let mut runtime = AiRuntime::default();
    let scheduled =
        runtime.apply_boundary(signal(BoundaryKind::QuietPeriod), "原文".into(), context());
    let (generation, deadline) = scheduled
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .unwrap();
    let request = runtime
        .timer_fired(generation, deadline)
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .unwrap();
    let suggestion = CorrectionSuggestion::new(
        SuggestionId::new(1),
        generation,
        ai::ContextRevision::new(0),
        target(),
        TextDigest::compute("原文"),
        "修正".into(),
        Confidence::new(9000).unwrap(),
        CorrectionOrigin::Boundary(BoundaryKind::QuietPeriod),
    )
    .unwrap();
    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Suggestion(suggestion)),
            ProviderUsage::default(),
        ))
        .unwrap();
    assert!(matches!(
        delivery.outcome,
        ai::DeliveryOutcome::Correction(CorrectionDeliveryOutcome::Applied)
    ));
    assert!(runtime.suggestion().is_some());
}

#[test]
fn correction_becomes_stale_after_typing_deletion_cursor_or_focus_change() {
    let suggestion = CorrectionSuggestion::new(
        SuggestionId::new(2),
        Generation::new(4),
        ai::ContextRevision::new(7),
        target(),
        TextDigest::compute("原文"),
        "修正".to_owned(),
        Confidence::new(8000).unwrap(),
        CorrectionOrigin::Boundary(BoundaryKind::Punctuation),
    )
    .unwrap();

    let current = |generation, context_revision, target, digest| {
        suggestion.is_current(generation, context_revision, &target, digest)
    };
    assert!(current(
        Generation::new(4),
        ai::ContextRevision::new(7),
        target(),
        TextDigest::compute("原文")
    ));
    assert!(!current(
        Generation::new(5),
        ai::ContextRevision::new(7),
        target(),
        TextDigest::compute("原文")
    ));
    assert!(!current(
        Generation::new(4),
        ai::ContextRevision::new(8),
        target(),
        TextDigest::compute("原文")
    ));
    assert!(!current(
        Generation::new(4),
        ai::ContextRevision::new(7),
        ai::TextTarget::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 3),),
        TextDigest::compute("原文")
    ));
    assert!(!current(
        Generation::new(4),
        ai::ContextRevision::new(7),
        ai::TextTarget::new(SessionId::new(2), Cursor::new(0, 0), Cursor::new(0, 4),),
        TextDigest::compute("原文")
    ));
    assert!(!current(
        Generation::new(4),
        ai::ContextRevision::new(7),
        target(),
        TextDigest::compute("新文")
    ));
}
