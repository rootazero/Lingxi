#![allow(clippy::unwrap_used, clippy::expect_used)]

//! Task 1：候选快照、身份四项校验与完整排列重排。
//!
//! 只走 `ai::...` 根路径导出，验证：
//! 1. 构造快照时拒绝重复 id 与超容量输入。
//! 2. 完整合法排列返回展示索引序列。
//! 3. 缺 id、重复 id、未知 id 与 stale 身份全部整条丢弃。
//! 4. 校验只返回索引，不修改候选文本 / `key_span` / kind。

use ai::{
    CandidateId, CandidateItem, CandidateKind, CandidateReorder, CandidateReorderError,
    CandidateSnapshot, CandidateSnapshotError, CompositionRevision, Confidence, ContextRevision,
    Generation, MAX_CANDIDATE_ITEMS, MAX_REORDER_IDS, RequestId,
};

fn item(id: u64, text: &str, key_span: u16, kind: CandidateKind, base_rank: u16) -> CandidateItem {
    CandidateItem::new(
        CandidateId::new(id),
        text.to_owned(),
        key_span,
        kind,
        base_rank,
    )
}

/// 三个候选的快照，用于排列用例。
fn snapshot() -> CandidateSnapshot {
    let candidates = vec![
        item(10, "你好", 2, CandidateKind::Sentence, 0),
        item(20, "尼", 2, CandidateKind::Char, 1),
        item(30, "拟", 2, CandidateKind::Word, 2),
    ];
    CandidateSnapshot::new(
        Generation::new(1),
        CompositionRevision::new(7),
        ContextRevision::new(3),
        "ni".to_owned(),
        candidates,
    )
    .expect("valid snapshot")
}

fn reorder_for(snapshot: &CandidateSnapshot, ids: Vec<u64>) -> CandidateReorder {
    CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        snapshot.digest(),
        ids.into_iter().map(CandidateId::new).collect(),
        None,
    )
}

#[test]
fn snapshot_rejects_duplicate_candidate_ids() {
    let candidates = vec![
        item(1, "你", 2, CandidateKind::Word, 0),
        item(1, "拟", 2, CandidateKind::Word, 1),
    ];
    let result = CandidateSnapshot::new(
        Generation::new(1),
        CompositionRevision::new(1),
        ContextRevision::new(1),
        "ni".to_owned(),
        candidates,
    );
    assert_eq!(
        result.unwrap_err(),
        CandidateSnapshotError::DuplicateId { id: 1 }
    );
}

#[test]
fn reorder_accepts_exact_permutation() {
    let snapshot = snapshot();
    let reorder = reorder_for(&snapshot, vec![30, 10, 20]);
    assert_eq!(snapshot.validate_reorder(&reorder).unwrap(), vec![2, 0, 1]);

    // 恒等排列同样合法。
    let identity = reorder_for(&snapshot, vec![10, 20, 30]);
    assert_eq!(snapshot.validate_reorder(&identity).unwrap(), vec![0, 1, 2]);
}

#[test]
fn reorder_rejects_missing_duplicate_unknown_and_stale_digest() {
    let snapshot = snapshot();

    // 缺一个 id（数量不一致）。
    let missing = reorder_for(&snapshot, vec![10, 20]);
    assert_eq!(
        snapshot.validate_reorder(&missing).unwrap_err(),
        CandidateReorderError::CountMismatch
    );

    // 重复引用同一 id。
    let duplicate = reorder_for(&snapshot, vec![10, 10, 30]);
    assert_eq!(
        snapshot.validate_reorder(&duplicate).unwrap_err(),
        CandidateReorderError::DuplicateId { id: 10 }
    );

    // 未知 id。
    let unknown = reorder_for(&snapshot, vec![10, 20, 999]);
    assert_eq!(
        snapshot.validate_reorder(&unknown).unwrap_err(),
        CandidateReorderError::UnknownId { id: 999 }
    );

    // 四项身份：generation / composition revision / context revision / digest。
    let stale_generation = CandidateReorder::new(
        RequestId::new(42),
        Generation::new(999),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        snapshot.digest(),
        vec![
            CandidateId::new(10),
            CandidateId::new(20),
            CandidateId::new(30),
        ],
        None,
    );
    assert_eq!(
        snapshot.validate_reorder(&stale_generation).unwrap_err(),
        CandidateReorderError::GenerationMismatch
    );

    let stale_composition = CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        CompositionRevision::new(999),
        snapshot.context_revision(),
        snapshot.digest(),
        vec![
            CandidateId::new(10),
            CandidateId::new(20),
            CandidateId::new(30),
        ],
        None,
    );
    assert_eq!(
        snapshot.validate_reorder(&stale_composition).unwrap_err(),
        CandidateReorderError::CompositionRevisionMismatch
    );

    let stale_context = CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        snapshot.composition_revision(),
        ContextRevision::new(999),
        snapshot.digest(),
        vec![
            CandidateId::new(10),
            CandidateId::new(20),
            CandidateId::new(30),
        ],
        None,
    );
    assert_eq!(
        snapshot.validate_reorder(&stale_context).unwrap_err(),
        CandidateReorderError::ContextRevisionMismatch
    );

    let stale_digest = CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        ai::CandidateDigest::new(snapshot.digest().get().wrapping_add(1)),
        vec![
            CandidateId::new(10),
            CandidateId::new(20),
            CandidateId::new(30),
        ],
        None,
    );
    assert_eq!(
        snapshot.validate_reorder(&stale_digest).unwrap_err(),
        CandidateReorderError::DigestMismatch
    );
}

#[test]
fn reorder_does_not_change_candidate_payload() {
    let snapshot = snapshot();
    let before: Vec<_> = snapshot
        .candidates()
        .iter()
        .map(|c| (c.id(), c.text().to_owned(), c.key_span(), c.kind()))
        .collect();

    let reorder = reorder_for(&snapshot, vec![30, 10, 20]);
    let order = snapshot.validate_reorder(&reorder).unwrap();
    assert_eq!(order, vec![2, 0, 1]);

    let after: Vec<_> = snapshot
        .candidates()
        .iter()
        .map(|c| (c.id(), c.text().to_owned(), c.key_span(), c.kind()))
        .collect();
    assert_eq!(before, after);
    assert_eq!(snapshot.candidates()[0].text(), "你好");
    assert_eq!(snapshot.candidates()[0].kind(), CandidateKind::Sentence);

    // 重排结果只携带顺序与可信度，不携带文本。
    let with_confidence = CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        snapshot.digest(),
        vec![
            CandidateId::new(20),
            CandidateId::new(30),
            CandidateId::new(10),
        ],
        Some(Confidence::new(8000).unwrap()),
    );
    assert_eq!(
        snapshot.validate_reorder(&with_confidence).unwrap(),
        vec![1, 2, 0]
    );
    assert_eq!(with_confidence.confidence().unwrap().get(), 8000);
}

#[test]
fn candidate_capacity_is_bounded() {
    let too_many: Vec<CandidateItem> = (0..=MAX_CANDIDATE_ITEMS)
        .map(|index| item(index as u64 + 1, "字", 1, CandidateKind::Word, 0))
        .collect();
    let result = CandidateSnapshot::new(
        Generation::new(1),
        CompositionRevision::new(1),
        ContextRevision::new(1),
        "zi".to_owned(),
        too_many,
    );
    assert_eq!(
        result.unwrap_err(),
        CandidateSnapshotError::TooManyCandidates {
            limit: MAX_CANDIDATE_ITEMS
        }
    );

    // id 序列超过上限：在数量比对前就被拒绝。
    let snapshot = CandidateSnapshot::new(
        Generation::new(1),
        CompositionRevision::new(1),
        ContextRevision::new(1),
        "zi".to_owned(),
        vec![item(1, "字", 1, CandidateKind::Word, 0)],
    )
    .unwrap();
    let oversized = CandidateReorder::new(
        RequestId::new(42),
        snapshot.generation(),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        snapshot.digest(),
        (0..=MAX_REORDER_IDS as u64).map(CandidateId::new).collect(),
        None,
    );
    assert_eq!(
        snapshot.validate_reorder(&oversized).unwrap_err(),
        CandidateReorderError::TooManyIds {
            limit: MAX_REORDER_IDS
        }
    );
}
