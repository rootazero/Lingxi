#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiRuntime, BoundaryKind, BoundarySignal, Confidence, ContextBuffer, CorrectionOrigin,
    CorrectionSuggestion, Cursor, EditTransaction, Generation, SessionId, SuggestionId,
    TargetSnapshot, TextDigest, TransactionId,
};

fn target() -> TargetSnapshot {
    TargetSnapshot::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 4))
}
fn suggestion(runtime_generation: Generation) -> CorrectionSuggestion {
    CorrectionSuggestion::new(
        SuggestionId::new(1),
        runtime_generation,
        ai::ContextRevision::new(0),
        ai::TextTarget::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 4)),
        TextDigest::compute("原文"),
        "修正".into(),
        Confidence::new(9000).unwrap(),
        CorrectionOrigin::Boundary(BoundaryKind::QuietPeriod),
    )
    .unwrap()
}

#[test]
fn suggestion_transaction_preserves_original_digest() {
    let pending =
        EditTransaction::begin_suggestion(&suggestion(Generation::new(0)), TransactionId::new(7));
    assert_eq!(pending.original_digest(), TextDigest::compute("原文"));
    let mut transaction = pending.into_pending();
    let applied = transaction
        .apply_checked(
            "修正",
            Generation::new(0),
            &target(),
            TextDigest::compute("原文"),
        )
        .unwrap();
    assert_eq!(applied.original_digest(), TextDigest::compute("原文"));
}

#[test]
fn digest_mismatch_rejects_atomically() {
    let mut transaction =
        EditTransaction::begin_suggestion(&suggestion(Generation::new(0)), TransactionId::new(8))
            .into_pending();
    let error = transaction
        .apply_checked(
            "修正",
            Generation::new(0),
            &target(),
            TextDigest::compute("变化"),
        )
        .unwrap_err();
    assert_eq!(error.code(), "edit_transaction_rejected");
    assert!(!transaction.is_pending());
}

#[test]
fn runtime_acceptance_advances_generation_and_cannot_apply_twice() {
    let mut runtime = AiRuntime::default();
    let suggestion = suggestion(runtime.current_generation());
    let pending = runtime.accept_suggestion(
        suggestion.suggestion_id(),
        TransactionId::new(9),
        target(),
        suggestion.original_digest(),
    );
    assert!(
        pending.is_err(),
        "suggestion must be registered before acceptance"
    );

    let mut transaction =
        EditTransaction::begin_suggestion(&suggestion, TransactionId::new(9)).into_pending();
    let before = runtime.current_generation();
    let applied = runtime
        .apply_accepted_edit(&mut transaction, &target(), "修正".into())
        .unwrap();
    assert_eq!(applied.text(), "修正");
    assert_eq!(
        runtime.current_generation(),
        Generation::new(before.get() + 1)
    );
    assert!(
        runtime
            .apply_accepted_edit(&mut transaction, &target(), "再次".into())
            .is_err()
    );
}

#[test]
fn context_and_target_types_remain_independent() {
    let context = ContextBuffer::new(SessionId::new(1));
    let signal = BoundarySignal::new(
        BoundaryKind::QuietPeriod,
        1,
        ai::TextTarget::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 1)),
        false,
    );
    assert_eq!(context.revision().get(), 0);
    assert_eq!(signal.target().session().get(), 1);
}

#[test]
fn cancelled_transaction_cannot_apply_or_change_original_text() {
    let mut transaction =
        EditTransaction::begin_suggestion(&suggestion(Generation::new(0)), TransactionId::new(10))
            .into_pending();
    assert!(transaction.cancel());
    assert!(!transaction.is_pending());
    assert!(!transaction.is_applied());
    assert!(transaction
        .apply_checked(
            "修正",
            Generation::new(0),
            &target(),
            TextDigest::compute("原文"),
        )
        .is_err());
    assert!(!transaction.is_applied());
}

#[test]
fn repeated_same_text_correction_is_stale_after_first_apply() {
    let mut runtime = AiRuntime::default();
    let first = suggestion(runtime.current_generation());
    let mut transaction =
        EditTransaction::begin_suggestion(&first, TransactionId::new(11)).into_pending();
    runtime
        .apply_accepted_edit(&mut transaction, &target(), "修正".into())
        .unwrap();

    let mut repeated =
        EditTransaction::begin_suggestion(&first, TransactionId::new(12)).into_pending();
    assert!(runtime
        .apply_accepted_edit(&mut repeated, &target(), "修正".into())
        .is_err());
    assert!(!repeated.is_pending());
}
