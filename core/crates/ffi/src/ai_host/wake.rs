//! Task 4 切片 4b：Debounce wake 后由 host 已物化的 L1 全表构造 `CandidateChanged`。
//!
//! 契约：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` §3（stable_id
//! 懒分配）、§4.1（构建前全表 cap；anchor 与 expected_commit 独立 checked）、§11.1；裁决见
//! `docs/decisions/2026-10-12-macos-track-bc-t4-scope-exception.md`「补充：4b 修订」。
//! 只在 Timer wake 后运行，不进入按键同步路径；不读时钟、不起线程。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use ai::{
    CandidateChanged, CandidateKind as AiKind, FullSnapshot, FullSpanAnchor, MAX_CANDIDATE_ITEMS,
    MAX_CANDIDATE_TEXT_BYTES, MAX_PHONETIC_BYTES, SchedulerEffect, TRACK_BC_INPUT_BYTES,
    TRACK_BC_OWNED_BYTES, TrackBCEvent, TrackBCEventPayload, TrackBCIdentity, TrackCandidate,
    Utf16Span,
};
use engine::{Candidate, CandidateKind, PreeditKind, PreeditSegment, TextRef};

use crate::LxStatus;
use crate::host::LxHostInner;

/// LE wire 对齐与固定宽度（`ai_wire::writer` / `write_records` 的字段顺序）。
const WIRE_ALIGN: usize = 4;
const WIRE_SCHEMA: usize = 4;
const WIRE_COUNT: usize = 4;
const WIRE_OPTION_TAG: usize = 1;
/// stable_id u64 + base_index u32 + key_span u32 + kind u32（文本另计）。
const WIRE_CANDIDATE_FIXED: usize = 20;
/// phonetic_len u32 + marked_range 两个 u64（候选与两个字符串另计）。
const WIRE_ANCHOR_FIXED: usize = 20;
/// CandidateChanged 头：candidate_revision u64 + total_count u32。
const WIRE_CHANGE_FIXED: usize = 12;

/// stable ID 单调分配器：初值 1、不为 0、跨 wake 不重置不复用；checked 耗尽后不再分配。
#[derive(Debug)]
pub(crate) struct StableIds {
    next: Option<u64>,
}

impl Default for StableIds {
    fn default() -> Self {
        Self { next: Some(1) }
    }
}

impl StableIds {
    fn peek(&self) -> Option<u64> {
        self.next
    }

    pub(super) fn take(&mut self) -> Option<u64> {
        let id = self.next?;
        self.next = id.checked_add(1);
        Some(id)
    }

    /// 还能连续分配 `count` 个 ID。
    fn can_take(&self, count: usize) -> bool {
        let Ok(count) = u64::try_from(count) else {
            return false;
        };
        // 最后一个 ID 为 next + count - 1，必须不溢出。
        self.next
            .is_some_and(|next| count == 0 || next.checked_add(count - 1).is_some())
    }
}

/// owned preedit 的三种拼接：Committed 前缀、未上屏按键（Pending/Raw 即原始按键字节，
/// 与 `key_span` 同单位）与完整 marked text。
struct Preedit {
    committed: String,
    phonetic: String,
    marked: String,
}

impl Preedit {
    fn new(segments: &[PreeditSegment]) -> Self {
        let mut parts = Self {
            committed: String::new(),
            phonetic: String::new(),
            marked: String::new(),
        };
        for segment in segments {
            match segment.kind {
                PreeditKind::Committed => parts.committed.push_str(&segment.text),
                PreeditKind::Pending | PreeditKind::Raw => parts.phonetic.push_str(&segment.text),
            }
            parts.marked.push_str(&segment.text);
        }
        parts
    }
}

/// 由 host 当前 owned preedit 与完整候选表构造 wake 事件载荷。
///
/// 构建前先做全表 cap / encoded / owned 预检：通过才为全表分配 ID 并经
/// [`CandidateChanged::from_wake`] 组装 `snapshot=Some`；否则正式 `snapshot=None`
/// （保留真实 total_count，不裁剪），只为独立合法的 anchor 分配 ID。
pub(crate) fn build_change<'a>(
    preedit: &[PreeditSegment],
    candidates: &'a [Candidate],
    resolve: impl Fn(&'a TextRef) -> &'a str,
    candidate_revision: u64,
    ids: &mut StableIds,
) -> Result<CandidateChanged, LxStatus> {
    if candidates
        .iter()
        .any(|candidate| candidate.kind == CandidateKind::Wubi86)
    {
        return Err(LxStatus::NotFound);
    }
    let total = u32::try_from(candidates.len()).map_err(|_| LxStatus::Internal)?;
    let parts = Preedit::new(preedit);
    if candidates.len() > MAX_CANDIDATE_ITEMS {
        let anchor = ids.peek().and_then(|id| {
            let first = candidates.first()?;
            let text = resolve(&first.text);
            anchor_for(&parts, first, text, id)
        });
        if anchor.is_some() {
            // anchor 以 peek 的 ID 构建；None 分支在此真正消耗它。
            ids.take().ok_or(LxStatus::Internal)?;
        }
        let change = CandidateChanged {
            candidate_revision,
            ..CandidateChanged::capacity_skip(total, anchor)
        };
        change.validate().map_err(|_| LxStatus::Internal)?;
        return Ok(change);
    }
    let texts: Vec<&str> = candidates.iter().map(|c| resolve(&c.text)).collect();
    let anchor = ids.peek().and_then(|id| {
        let first = candidates.first()?;
        anchor_for(&parts, first, texts.first()?, id)
    });
    let budget = rank_budget(&parts, candidates, &texts, anchor.as_ref());
    if let Some((encoded, owned)) = budget.filter(|_| ids.can_take(candidates.len())) {
        let snapshot = ranked_snapshot(parts.phonetic, candidates, &texts, anchor.clone(), ids)?;
        return CandidateChanged::from_wake(
            candidate_revision,
            total,
            snapshot,
            anchor,
            encoded,
            owned,
        )
        .map_err(|_| LxStatus::Internal);
    }
    if anchor.is_some() {
        // anchor 以 peek 的 ID 构建；None 分支在此真正消耗它。
        ids.take().ok_or(LxStatus::Internal)?;
    }
    let change = CandidateChanged {
        candidate_revision,
        ..CandidateChanged::capacity_skip(total, anchor)
    };
    change.validate().map_err(|_| LxStatus::Internal)?;
    Ok(change)
}

/// base_index 0 的候选覆盖全部未上屏按键时，构造独立 checked 的 full-span anchor。
fn anchor_for(
    parts: &Preedit,
    first: &Candidate,
    text: &str,
    stable_id: u64,
) -> Option<FullSpanAnchor> {
    // English and emoji are never Chinese full-span reading anchors.
    if matches!(first.kind, CandidateKind::English | CandidateKind::Emoji)
        || usize::from(first.key_span) != parts.phonetic.len()
    {
        return None;
    }
    let length = u64::try_from(parts.marked.encode_utf16().count()).ok()?;
    let candidate = track_candidate(first, text, stable_id, 0);
    FullSpanAnchor::from_committed_prefix(
        candidate,
        u32::try_from(parts.phonetic.len()).ok()?,
        Utf16Span {
            location: 0,
            length,
        },
        parts.marked.clone(),
        parts.committed.as_str(),
    )
    .ok()
}

/// 全表 cap 预检；通过时返回 (encoded, owned) 字节数，任一不满足为 None。
fn rank_budget(
    parts: &Preedit,
    candidates: &[Candidate],
    texts: &[&str],
    anchor: Option<&FullSpanAnchor>,
) -> Option<(usize, usize)> {
    let phonetic = parts.phonetic.len();
    let fields_fit = candidates.iter().zip(texts).all(|(candidate, text)| {
        candidate.key_span != 0
            && usize::from(candidate.key_span) <= phonetic
            && text.len() <= MAX_CANDIDATE_TEXT_BYTES
    });
    if candidates.is_empty()
        || candidates.len() > MAX_CANDIDATE_ITEMS
        || phonetic > MAX_PHONETIC_BYTES
        || !fields_fit
    {
        return None;
    }
    let encoded = encoded_len(&parts.phonetic, texts, anchor)?;
    let owned = owned_len(&parts.phonetic, texts, anchor)?;
    (encoded <= TRACK_BC_INPUT_BYTES && owned <= TRACK_BC_OWNED_BYTES).then_some((encoded, owned))
}

/// 为全表分配连续 stable ID；display 下标即 base_index（恒等映射）。
fn ranked_snapshot(
    phonetic: String,
    candidates: &[Candidate],
    texts: &[&str],
    anchor: Option<FullSpanAnchor>,
    ids: &mut StableIds,
) -> Result<FullSnapshot, LxStatus> {
    let mut items = Vec::with_capacity(candidates.len());
    for (index, (candidate, text)) in candidates.iter().zip(texts).enumerate() {
        let stable_id = ids.take().ok_or(LxStatus::Internal)?;
        let base_index = u32::try_from(index).map_err(|_| LxStatus::Internal)?;
        items.push(track_candidate(candidate, text, stable_id, base_index));
    }
    Ok(FullSnapshot {
        phonetic,
        candidates: items,
        anchor,
    })
}

fn track_candidate(candidate: &Candidate, text: &str, stable_id: u64, base: u32) -> TrackCandidate {
    TrackCandidate {
        stable_id,
        base_index: base,
        key_span: u32::from(candidate.key_span),
        kind: candidate_kind(candidate.kind),
        text: text.to_owned(),
    }
}

/// engine 候选种类与 ai 同名变体显式映射，不 cast。
fn candidate_kind(kind: CandidateKind) -> AiKind {
    match kind {
        CandidateKind::Sentence | CandidateKind::PersonalExpression { .. } => AiKind::Sentence,
        CandidateKind::Word => AiKind::Word,
        CandidateKind::Char => AiKind::Char,
        CandidateKind::Raw => AiKind::Raw,
        CandidateKind::English => AiKind::Word,
        // AI has no Emoji wire kind. Raw keeps the baseline index without making emoji a
        // Chinese word or English learning anchor.
        CandidateKind::Emoji | CandidateKind::Utility { .. } | CandidateKind::Wubi86 => AiKind::Raw,
        CandidateKind::Completion => AiKind::Completion,
    }
}

fn wire_string(len: usize) -> Option<usize> {
    let padding = (WIRE_ALIGN - len % WIRE_ALIGN) % WIRE_ALIGN;
    WIRE_COUNT.checked_add(len)?.checked_add(padding)
}

fn wire_candidate(text: usize) -> Option<usize> {
    WIRE_CANDIDATE_FIXED.checked_add(wire_string(text)?)
}

fn wire_anchor(anchor: &FullSpanAnchor) -> Option<usize> {
    [
        wire_candidate(anchor.candidate.text.len())?,
        WIRE_ANCHOR_FIXED,
        wire_string(anchor.expected_preedit.len())?,
        wire_string(anchor.expected_commit.len())?,
    ]
    .into_iter()
    .try_fold(0usize, usize::checked_add)
}

/// CandidateChanged(snapshot=Some) 的精确 LE wire 字节数（anchor 在 snapshot 内外各一份）；
/// checked 溢出为 None。
pub(crate) fn encoded_len(
    phonetic: &str,
    texts: &[&str],
    anchor: Option<&FullSpanAnchor>,
) -> Option<usize> {
    let anchor = match anchor {
        Some(anchor) => WIRE_OPTION_TAG.checked_add(wire_anchor(anchor)?)?,
        None => WIRE_OPTION_TAG,
    };
    let items = texts.iter().try_fold(0usize, |sum, text| {
        sum.checked_add(wire_candidate(text.len())?)
    })?;
    [
        WIRE_SCHEMA,
        WIRE_CHANGE_FIXED,
        WIRE_OPTION_TAG,
        wire_string(phonetic.len())?,
        WIRE_COUNT,
        items,
        anchor,
        anchor,
    ]
    .into_iter()
    .try_fold(0usize, usize::checked_add)
}

/// 构建后 `CandidateChanged::owned_bytes` 的预估（按长度计，最终以 from_wake 实测为准）。
fn owned_len(phonetic: &str, texts: &[&str], anchor: Option<&FullSpanAnchor>) -> Option<usize> {
    let anchor = anchor.map_or(0, FullSpanAnchor::owned_bytes);
    let items = texts
        .len()
        .checked_mul(std::mem::size_of::<TrackCandidate>())?;
    let text = texts
        .iter()
        .try_fold(0usize, |sum, text| sum.checked_add(text.len()))?;
    [
        phonetic.len(),
        items,
        text,
        anchor,
        anchor,
        std::mem::size_of::<FullSnapshot>(),
    ]
    .into_iter()
    .try_fold(0usize, usize::checked_add)
}

/// Debounce Timer 本次唤醒 cohort 后调用：host 当前完整候选集身份仍等于 cohort 的
/// candidate_revision 才构造并提交 CandidateChanged；否则候选集已在 KeyInput 后变化
/// （或 revision 耗尽），视为过期，不构造 snapshot。
pub(crate) fn wake(
    inner: &mut LxHostInner,
    cohort: TrackBCIdentity,
    now_ms: u64,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    if inner.is_wubi86() {
        return Ok(Vec::new());
    }
    let Some(revision) = inner.ai.candidate_revision() else {
        return Ok(Vec::new());
    };
    if revision != cohort.candidate_revision {
        return Ok(Vec::new());
    }
    // Native identity uses the existing envelope stream regardless of profile admission.
    if inner.has_registered_local_context_model() {
        return Ok(inner.start_cloud_l2(cohort, now_ms).unwrap_or_default());
    }
    // v2 Cloud 与未携带 local model identity 的 Local 也走 `start_cloud_l2`：
    // 快照仍在 Rust debounce 之后构造，失败保留 L1；实际 privacy 由 config.mode 决定。
    // 其它携带 `local_model_identity` 的 versioned 客户端保留旧 typed
    // CandidateChanged(witness)→RankRequest/versioned correction 链；无 v2 配置时退回旧
    // Track B/C 事件。所有这些进程内路径都只产生 LocalOnly 请求，本地 transport 不得转云。
    match inner
        .ai
        .runtime
        .track_b_v2_config()
        .map(|config| (config.mode, config.local_model_identity.is_some()))
    {
        Some((ai::L2ProviderMode::Cloud, _)) | Some((ai::L2ProviderMode::Local, false)) => {
            return Ok(inner.start_cloud_l2(cohort, now_ms).unwrap_or_default());
        }
        Some((ai::L2ProviderMode::Local, true)) => {
            let change = inner.wake_change(revision)?;
            inner.ai.record_wake(&change);
            let witness = inner.keyboard_witness();
            let event = ai::TrackBEventV2::CandidateChanged(ai::CandidateChangedV2 {
                change,
                witness: Some(witness),
            });
            return Ok(inner.ai.runtime.process_track_b_v2(cohort, event, now_ms));
        }
        None => {}
    }
    let change = inner.wake_change(revision)?;
    inner.ai.record_wake(&change);
    let event = TrackBCEvent {
        identity: cohort,
        now_ms,
        flags: 0,
        payload: TrackBCEventPayload::CandidateChanged(change),
    };
    Ok(inner.ai.runtime.process_track_bc(event, now_ms))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    use ai::{
        MAX_CANDIDATE_ITEMS, MAX_CANDIDATE_TEXT_BYTES, MAX_PHONETIC_BYTES, TrackCandidate,
        Utf16Span,
    };
    use engine::{CandidateKind, PreeditKind};

    const REVISION: u64 = 5;

    fn pending(keys: &str) -> Vec<PreeditSegment> {
        vec![segment(keys, PreeditKind::Pending)]
    }

    fn segment(text: &str, kind: PreeditKind) -> PreeditSegment {
        PreeditSegment {
            text: text.to_owned(),
            kind,
        }
    }

    fn candidates(items: &[(&str, u16)]) -> Vec<Candidate> {
        items
            .iter()
            .map(|(text, key_span)| Candidate {
                text: TextRef::Owned((*text).to_owned()),
                key_span: *key_span,
                kind: CandidateKind::Word,
            })
            .collect()
    }

    fn owned(text: &TextRef) -> &str {
        match text {
            TextRef::Owned(text) => text,
            TextRef::Static { .. } => panic!("fixtures only use owned text"),
        }
    }

    fn build(
        preedit: &[PreeditSegment],
        items: &[Candidate],
        ids: &mut StableIds,
    ) -> CandidateChanged {
        let change = build_change(preedit, items, owned, REVISION, ids).expect("wake builds");
        change
            .validate()
            .expect("wake output is a valid domain record");
        assert_eq!(change.candidate_revision, REVISION);
        change
    }

    fn texts(change: &CandidateChanged) -> Vec<&str> {
        let snapshot = change.snapshot.as_ref().expect("snapshot");
        snapshot
            .candidates
            .iter()
            .map(|c| c.text.as_str())
            .collect()
    }

    #[test]
    fn full_table_gets_ids_base_indices_and_full_span_anchor() {
        let mut ids = StableIds::default();
        let items = candidates(&[("你", 2), ("泥", 2), ("尼", 1)]);
        let change = build(&pending("ni"), &items, &mut ids);
        let snapshot = change.snapshot.clone().expect("rankable table");
        assert_eq!(change.total_count, 3);
        assert_eq!(snapshot.phonetic, "ni");
        let ids_and_bases: Vec<_> = snapshot
            .candidates
            .iter()
            .map(|c| (c.stable_id, c.base_index, c.key_span))
            .collect();
        assert_eq!(ids_and_bases, vec![(1, 0, 2), (2, 1, 2), (3, 2, 1)]);
        let anchor = change.anchor.clone().expect("first candidate spans ni");
        assert_eq!(snapshot.anchor.as_ref(), Some(&anchor));
        assert_eq!(anchor.candidate, snapshot.candidates[0]);
        assert_eq!(anchor.phonetic_len, 2);
        assert_eq!(anchor.expected_preedit, "ni");
        assert_eq!(anchor.expected_commit, "你");
        assert_eq!(
            anchor.marked_range,
            Utf16Span {
                location: 0,
                length: 2
            }
        );
        assert_eq!(ids.next, Some(4), "全表恰分配 3 个 ID");
    }

    #[test]
    fn committed_prefix_enters_expected_commit_and_marked_text() {
        let mut ids = StableIds::default();
        let preedit = vec![
            segment("你", PreeditKind::Committed),
            segment("hao", PreeditKind::Pending),
        ];
        let change = build(&preedit, &candidates(&[("好", 3), ("号", 3)]), &mut ids);
        assert_eq!(change.snapshot.as_ref().unwrap().phonetic, "hao");
        let anchor = change.anchor.expect("好 spans hao");
        assert_eq!(anchor.expected_commit, "你好");
        assert_eq!(anchor.expected_preedit, "你hao");
        assert_eq!(
            anchor.marked_range,
            Utf16Span {
                location: 0,
                length: 4
            }
        );
    }

    #[test]
    fn encoded_len_matches_the_wire_encoder() {
        let mut ids = StableIds::default();
        let preedit = vec![
            segment("你", PreeditKind::Committed),
            segment("hao", PreeditKind::Pending),
            segment("x", PreeditKind::Raw),
        ];
        let change = build(
            &preedit,
            &candidates(&[("好x", 4), ("号", 3), ("豪", 1)]),
            &mut ids,
        );
        let snapshot = change.snapshot.as_ref().unwrap();
        let wire = crate::ai_wire::encode_candidate_changed(&change).unwrap();
        assert_eq!(
            encoded_len(&snapshot.phonetic, &texts(&change), change.anchor.as_ref()),
            Some(wire.len())
        );
    }

    #[test]
    fn count_513_skips_rank_keeps_anchor_and_only_anchor_gets_an_id() {
        let mut ids = StableIds::default();
        let items = candidates(&vec![("你", 2); MAX_CANDIDATE_ITEMS + 1]);
        let change = build(&pending("ni"), &items, &mut ids);
        assert_eq!(change.snapshot, None);
        assert_eq!(change.total_count, 513, "真实 total_count，不裁剪");
        assert_eq!(change.anchor.as_ref().unwrap().candidate.stable_id, 1);
        assert_eq!(ids.next, Some(2), "None 分支只为 anchor 分配");
    }

    #[test]
    fn count_513_skips_before_resolving_the_full_table() {
        let mut ids = StableIds::default();
        let items = candidates(&vec![("你", 2); MAX_CANDIDATE_ITEMS + 1]);
        let resolved = Cell::new(0usize);
        let change = build_change(
            &pending("ni"),
            &items,
            |text| {
                resolved.set(resolved.get() + 1);
                owned(text)
            },
            REVISION,
            &mut ids,
        )
        .expect("wake builds");

        assert_eq!(change.snapshot, None);
        assert_eq!(change.total_count, 513);
        assert_eq!(change.anchor.as_ref().unwrap().candidate.stable_id, 1);
        assert_eq!(resolved.get(), 1, "capacity skip only resolves the anchor");
    }

    #[test]
    fn count_600_reports_the_real_total() {
        let mut ids = StableIds::default();
        let change = build(&pending("ni"), &candidates(&vec![("你", 2); 600]), &mut ids);
        assert_eq!((change.snapshot.is_none(), change.total_count), (true, 600));
    }

    #[test]
    fn non_anchor_text_over_cap_skips_rank_but_keeps_legal_anchor() {
        let mut ids = StableIds::default();
        let long = "x".repeat(MAX_CANDIDATE_TEXT_BYTES + 1);
        let mut items = vec![("你", 2); 100];
        items[50] = (long.as_str(), 2);
        let change = build(&pending("ni"), &candidates(&items), &mut ids);
        assert_eq!(change.snapshot, None);
        assert_eq!(change.total_count, 100);
        assert_eq!(change.anchor.unwrap().candidate.text, "你");
    }

    #[test]
    fn anchor_text_over_cap_drops_anchor_and_rank() {
        let mut ids = StableIds::default();
        let long = "x".repeat(MAX_CANDIDATE_TEXT_BYTES + 1);
        let change = build(
            &pending("ni"),
            &candidates(&[(&long, 2), ("你", 2)]),
            &mut ids,
        );
        assert_eq!((change.snapshot, change.anchor), (None, None));
        assert_eq!(ids.next, Some(1), "无合法 anchor 时不分配 ID");
    }

    #[test]
    fn phonetic_over_cap_skips_rank() {
        let mut ids = StableIds::default();
        let keys = "a".repeat(MAX_PHONETIC_BYTES + 1);
        let span = u16::try_from(keys.len()).unwrap();
        let change = build(&pending(&keys), &candidates(&[("啊", span)]), &mut ids);
        assert_eq!(change.snapshot, None);
        assert_eq!(
            change.anchor, None,
            "expected_preedit 超 4096 bytes 时 anchor 非法"
        );
    }

    #[test]
    fn english_candidate_never_becomes_full_span_anchor() {
        let parts = Preedit::new(&pending("application"));
        let candidate = Candidate {
            text: TextRef::Owned("Application".to_owned()),
            key_span: 11,
            kind: CandidateKind::English,
        };
        assert!(anchor_for(&parts, &candidate, "Application", 1).is_none());
    }

    #[test]
    fn emoji_candidate_never_becomes_full_span_anchor_and_tracks_as_raw() {
        let parts = Preedit::new(&pending("an"));
        let candidate = Candidate {
            text: TextRef::Owned("🏠".to_owned()),
            key_span: 2,
            kind: CandidateKind::Emoji,
        };
        assert!(anchor_for(&parts, &candidate, "🏠", 1).is_none());
        assert_eq!(
            track_candidate(&candidate, "🏠", 1, 0).kind,
            AiKind::Raw,
            "AI has no Emoji wire kind; emoji keeps its baseline index as Raw"
        );
    }

    #[test]
    fn partial_span_first_candidate_ranks_without_anchor() {
        let mut ids = StableIds::default();
        let change = build(
            &pending("nihao"),
            &candidates(&[("你", 2), ("你好", 5)]),
            &mut ids,
        );
        assert!(change.snapshot.is_some());
        assert_eq!(change.anchor, None);
        assert_eq!(change.snapshot.unwrap().anchor, None);
    }

    #[test]
    fn expected_commit_over_cap_drops_only_the_anchor() {
        let mut ids = StableIds::default();
        let preedit = vec![
            segment(&"字".repeat(1366), PreeditKind::Committed),
            segment("ni", PreeditKind::Pending),
        ];
        let change = build(&preedit, &candidates(&[("你", 2), ("泥", 2)]), &mut ids);
        assert_eq!(change.anchor, None);
        assert_eq!(
            texts(&change),
            vec!["你", "泥"],
            "合法 rank 不因 anchor 超限被阻断"
        );
    }

    #[test]
    fn key_span_beyond_phonetic_skips_rank() {
        let mut ids = StableIds::default();
        let change = build(
            &pending("ni"),
            &candidates(&[("你", 2), ("你好", 5)]),
            &mut ids,
        );
        assert_eq!(change.snapshot, None);
        assert_eq!(change.anchor.unwrap().candidate.stable_id, 1);
    }

    #[test]
    fn empty_table_is_a_formal_none() {
        let mut ids = StableIds::default();
        let change = build(&pending("ni"), &[], &mut ids);
        assert_eq!(
            (change.total_count, change.snapshot, change.anchor),
            (0, None, None)
        );
        assert_eq!(ids.next, Some(1));
    }

    #[test]
    fn ids_continue_across_wakes_and_are_never_reused() {
        let mut ids = StableIds::default();
        let items = candidates(&[("你", 2), ("泥", 2)]);
        build(&pending("ni"), &items, &mut ids);
        let second = build(&pending("ni"), &items, &mut ids);
        let got: Vec<u64> = second
            .snapshot
            .unwrap()
            .candidates
            .iter()
            .map(|c: &TrackCandidate| c.stable_id)
            .collect();
        assert_eq!(got, vec![3, 4]);
    }

    #[test]
    fn exhausted_ids_skip_rank_and_anchor() {
        let mut ids = StableIds { next: None };
        let change = build(&pending("ni"), &candidates(&[("你", 2)]), &mut ids);
        assert_eq!((change.snapshot, change.anchor), (None, None));
    }
}
