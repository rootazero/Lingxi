//! Edit Transaction tests：generation、session、cursor/range 任一不匹配均原子拒绝；
//! 每事务最多一次最终应用。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiError, Cursor, EditTransaction, Generation, PendingTransaction, SessionId, TargetSnapshot,
    TransactionId,
};

fn cursor(line: u32, column: u32) -> Cursor {
    Cursor::new(line, column)
}

fn pending(
    id: u64,
    generation: u64,
    session: u64,
    anchor: Cursor,
    head: Cursor,
) -> EditTransaction {
    let pending = PendingTransaction::begin(
        TransactionId::new(id),
        Generation::new(generation),
        SessionId::new(session),
        anchor,
        head,
    );
    pending.into_pending()
}

#[test]
fn fresh_apply_transitions_to_applied_and_returns_the_recorded_text() {
    let anchor = cursor(3, 10);
    let head = cursor(3, 14);
    let mut tx = pending(1, 7, 42, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(42), anchor, head);

    let applied = tx.apply("新文本", Generation::new(7), &target).unwrap();
    assert_eq!(applied.text(), "新文本");
    assert_eq!(applied.generation(), Generation::new(7));
    assert!(tx.is_applied());
    assert!(!tx.is_pending());
}

#[test]
fn generation_mismatch_transitions_to_stale_with_stale_error() {
    let anchor = cursor(1, 0);
    let head = cursor(1, 4);
    let mut tx = pending(2, 5, 1, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    let err = tx
        .apply("x", Generation::new(6), &target)
        .expect_err("current generation differs from recorded generation");
    assert_eq!(err.code(), "edit_transaction_stale");
    // 状态语义：generation mismatch → Stale 终态；与 EditTransactionStale 错误码对齐。
    assert!(tx.is_stale());
    assert!(!tx.is_pending());
    assert!(!tx.is_rejected());
}

#[test]
fn session_mismatch_is_atomically_rejected() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 3);
    let mut tx = pending(3, 2, 100, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(101), anchor, head);

    let err = tx
        .apply("y", Generation::new(2), &target)
        .expect_err("target session differs from recorded session");
    assert_eq!(err.code(), "edit_transaction_rejected");
    assert!(tx.is_rejected());
    assert!(!tx.is_pending());
    assert!(!tx.is_stale());
}

#[test]
fn anchor_cursor_mismatch_is_atomically_rejected() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 3);
    let mut tx = pending(4, 2, 1, anchor, head);
    let target = TargetSnapshot::new(
        SessionId::new(1),
        cursor(0, 1), // drifted anchor
        head,
    );

    let err = tx
        .apply("z", Generation::new(2), &target)
        .expect_err("anchor drift means the recorded range no longer applies");
    assert_eq!(err.code(), "edit_transaction_rejected");
    assert!(tx.is_rejected());
}

#[test]
fn head_cursor_mismatch_is_atomically_rejected() {
    let anchor = cursor(2, 0);
    let head = cursor(2, 4);
    let mut tx = pending(5, 2, 1, anchor, head);
    let target = TargetSnapshot::new(
        SessionId::new(1),
        anchor,
        cursor(2, 5), // user extended the selection
    );

    let err = tx
        .apply("w", Generation::new(2), &target)
        .expect_err("head drift means the recorded range no longer applies");
    assert_eq!(err.code(), "edit_transaction_rejected");
    assert!(tx.is_rejected());
}

#[test]
fn each_transaction_can_apply_at_most_once() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 2);
    let mut tx = pending(6, 1, 1, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    tx.apply("首次", Generation::new(1), &target).unwrap();
    let err = tx
        .apply("二次", Generation::new(1), &target)
        .expect_err("already-applied transaction must not accept a second result");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert!(matches!(tx, EditTransaction::Applied(_)));
}

#[test]
fn cancelling_a_pending_transaction_blocks_future_application() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 4);
    let mut tx = pending(7, 1, 1, anchor, head);
    assert!(tx.cancel());
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    let err = tx
        .apply("text", Generation::new(1), &target)
        .expect_err("cancelled transaction cannot apply");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert!(matches!(tx, EditTransaction::Cancelled { .. }));
}

#[test]
fn terminal_apply_never_mutates_state() {
    // 文档化的强不变量：终态上的 apply 不改变事务状态。
    let anchor = cursor(0, 0);
    let head = cursor(0, 1);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    // Cancelled 路径
    let mut cancelled = pending(8, 1, 1, anchor, head);
    cancelled.cancel();
    let cancelled_before = cancelled.clone();
    let err = cancelled
        .apply("x", Generation::new(1), &target)
        .expect_err("cancelled cannot accept a result");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert_eq!(
        cancelled, cancelled_before,
        "Cancelled state must not mutate on terminal apply"
    );

    // Rejected 路径（session mismatch）
    let mut rejected = pending(9, 1, 1, anchor, head);
    let wrong_session = TargetSnapshot::new(SessionId::new(2), anchor, head);
    rejected
        .apply("x", Generation::new(1), &wrong_session)
        .expect_err("should be rejected");
    let rejected_before = rejected.clone();
    let err = rejected
        .apply("y", Generation::new(1), &target)
        .expect_err("rejected must not become applied");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert_eq!(
        rejected, rejected_before,
        "Rejected state must not mutate on terminal apply"
    );

    // Stale 路径（generation mismatch）
    let mut stale = pending(10, 1, 1, anchor, head);
    stale
        .apply("x", Generation::new(99), &target)
        .expect_err("should go stale");
    let stale_before = stale.clone();
    let err = stale
        .apply("y", Generation::new(99), &target)
        .expect_err("stale must remain stale");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert_eq!(
        stale, stale_before,
        "Stale state must not mutate on terminal apply"
    );

    // Applied 路径
    let mut applied = pending(11, 1, 1, anchor, head);
    applied.apply("first", Generation::new(1), &target).unwrap();
    let applied_before = applied.clone();
    let err = applied
        .apply("second", Generation::new(1), &target)
        .expect_err("applied cannot accept a second result");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert_eq!(
        applied, applied_before,
        "Applied state must not mutate on terminal apply"
    );
}

#[test]
fn ai_error_codes_are_distinct_for_stale_and_rejected() {
    // The state machine maps two structurally different failures to two
    // stable error codes so the host can react accordingly.
    assert_ne!(
        AiError::EditTransactionStale { transaction_id: 1 }.code(),
        AiError::EditTransactionRejected {
            transaction_id: 1,
            reason: "session_mismatch",
        }
        .code()
    );
}

#[test]
fn state_terminal_accessors_partition_the_machine() {
    // 终态分类互斥：一个事务最多落在 Applied / Cancelled / Rejected / Stale 之一。
    let anchor = cursor(0, 0);
    let head = cursor(0, 1);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    let mut cancelled = pending(12, 1, 1, anchor, head);
    cancelled.cancel();
    assert!(cancelled.is_cancelled());
    assert!(
        !cancelled.is_pending()
            && !cancelled.is_applied()
            && !cancelled.is_rejected()
            && !cancelled.is_stale()
    );

    let mut rejected = pending(13, 1, 1, anchor, head);
    let wrong_session = TargetSnapshot::new(SessionId::new(2), anchor, head);
    rejected
        .apply("x", Generation::new(1), &wrong_session)
        .unwrap_err();
    assert!(rejected.is_rejected());
    assert!(
        !rejected.is_pending()
            && !rejected.is_applied()
            && !rejected.is_cancelled()
            && !rejected.is_stale()
    );

    let mut stale = pending(14, 1, 1, anchor, head);
    stale.apply("x", Generation::new(99), &target).unwrap_err();
    assert!(stale.is_stale());
    assert!(
        !stale.is_pending() && !stale.is_applied() && !stale.is_cancelled() && !stale.is_rejected()
    );

    let mut applied = pending(15, 1, 1, anchor, head);
    applied.apply("x", Generation::new(1), &target).unwrap();
    assert!(applied.is_applied());
    assert!(
        !applied.is_pending()
            && !applied.is_cancelled()
            && !applied.is_rejected()
            && !applied.is_stale()
    );
}

#[test]
#[should_panic(expected = "anchor must be <= head")]
fn pending_transaction_rejects_inverted_range() {
    // 逆序 range 是编程错误；PendingTransaction::begin 直接 panic。
    let _ = PendingTransaction::begin(
        TransactionId::new(50),
        Generation::new(1),
        SessionId::new(1),
        cursor(2, 0),
        cursor(1, 9),
    );
}

#[test]
#[should_panic(expected = "anchor must be <= head")]
fn pending_transaction_rejects_same_line_inverted_column() {
    let _ = PendingTransaction::begin(
        TransactionId::new(51),
        Generation::new(1),
        SessionId::new(1),
        cursor(0, 5),
        cursor(0, 4),
    );
}
