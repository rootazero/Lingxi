//! 候选快照、候选身份与结构化重排校验。
//!
//! spec §4：AI 候选重排只能返回当前 L1 候选集合的完整合法排列。快照由组合层
//! 从 Engine `Frame` 构造，携带 generation、composition revision、context
//! revision 与候选 digest；Provider 结果必须四项同时匹配，否则整条丢弃，不
//! 部分应用、不增删改候选、不改 Engine preedit。
//!
//! 摘要使用确定性 FNV-1a，仅作身份校验：不宣称密码学安全，也不输出原文。
//! `CandidateKind` 是本 crate 自有的无依赖标签；host façade 负责把 Engine 的
//! 候选种类映射进来，使 Engine 与 `ai` 之间不产生类型依赖。

use crate::constants::{
    FNV_OFFSET_BASIS, FNV_PRIME, MAX_ANCHOR_BYTES, MAX_CANDIDATE_ITEMS, MAX_CANDIDATE_TEXT_BYTES,
    MAX_PHONETIC_BYTES, MAX_REORDER_IDS, TRACK_BC_INPUT_BYTES, TRACK_BC_OWNED_BYTES,
};
use crate::context::ContextRevision;
use crate::types::{
    CandidateDigest, CandidateId, CompositionRevision, Confidence, Generation, RequestId,
    TextDigest,
};
use thiserror::Error;

/// `ai` 自有的候选种类标签；与 Engine 的内部种类解耦。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CandidateKind {
    /// 整句候选。
    Sentence,
    /// 词典词候选。
    Word,
    /// 单字候选。
    Char,
    /// 未解释的原始输入。
    Raw,
    /// 前缀补全候选。
    Completion,
}

/// 快照内的单个候选；文本与 `key_span` / kind 由 host façade 从 `Frame` 映射。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateItem {
    id: CandidateId,
    text: String,
    key_span: u16,
    kind: CandidateKind,
    base_rank: u16,
}

impl CandidateItem {
    #[must_use]
    pub fn new(
        id: CandidateId,
        text: String,
        key_span: u16,
        kind: CandidateKind,
        base_rank: u16,
    ) -> Self {
        Self {
            id,
            text,
            key_span,
            kind,
            base_rank,
        }
    }

    #[must_use]
    pub const fn id(&self) -> CandidateId {
        self.id
    }

    #[must_use]
    pub fn text(&self) -> &str {
        self.text.as_str()
    }

    #[must_use]
    pub const fn key_span(&self) -> u16 {
        self.key_span
    }

    #[must_use]
    pub const fn kind(&self) -> CandidateKind {
        self.kind
    }

    #[must_use]
    pub const fn base_rank(&self) -> u16 {
        self.base_rank
    }
}

/// 构造快照时发现的非法输入；失败的快照不会被交给 Provider。
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CandidateSnapshotError {
    /// 候选数超过 `MAX_CANDIDATE_ITEMS`。
    #[error("candidate snapshot carries more than {limit} candidates")]
    TooManyCandidates { limit: usize },
    /// 同一快照内候选 id 重复。
    #[error("candidate {id} appears more than once in the snapshot")]
    DuplicateId { id: u64 },
    /// 单个候选文本超过 `MAX_CANDIDATE_TEXT_BYTES`。
    #[error("candidate text exceeds the {limit} byte limit")]
    CandidateTextTooLong { limit: usize },
    /// phonetic 字段超过 `MAX_PHONETIC_BYTES`。
    #[error("snapshot phonetic exceeds the {limit} byte limit")]
    PhoneticTooLong { limit: usize },
}

/// 校验重排结果时发现的失败；任一失败整条丢弃，不返回部分排列。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum CandidateReorderError {
    /// generation 与快照不符。
    #[error("candidate reorder generation does not match the snapshot")]
    GenerationMismatch,
    /// composition revision 与快照不符。
    #[error("candidate reorder composition revision does not match the snapshot")]
    CompositionRevisionMismatch,
    /// context revision 与快照不符。
    #[error("candidate reorder context revision does not match the snapshot")]
    ContextRevisionMismatch,
    /// candidate digest 与快照不符。
    #[error("candidate reorder candidate digest does not match the snapshot")]
    DigestMismatch,
    /// id 数超过 `MAX_REORDER_IDS`。
    #[error("candidate reorder carries more than {limit} ids")]
    TooManyIds { limit: usize },
    /// id 数与快照候选数不一致。
    #[error("candidate reorder id count does not match the snapshot candidate count")]
    CountMismatch,
    /// 引用了快照中不存在的候选 id。
    #[error("candidate reorder references unknown candidate {id}")]
    UnknownId { id: u64 },
    /// 重复引用了同一候选 id。
    #[error("candidate reorder repeats candidate {id}")]
    DuplicateId { id: u64 },
}

/// 由 host façade 从 Engine `Frame` 构造的候选快照；承载四项身份校验依据。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateSnapshot {
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
    phonetic: String,
    candidates: Vec<CandidateItem>,
    digest: CandidateDigest,
}

impl CandidateSnapshot {
    /// 构造并校验快照：候选数、文本与 phonetic 上限，以及快照内 id 唯一性。
    pub fn new(
        generation: Generation,
        composition_revision: CompositionRevision,
        context_revision: ContextRevision,
        phonetic: String,
        candidates: Vec<CandidateItem>,
    ) -> Result<Self, CandidateSnapshotError> {
        if candidates.len() > MAX_CANDIDATE_ITEMS {
            return Err(CandidateSnapshotError::TooManyCandidates {
                limit: MAX_CANDIDATE_ITEMS,
            });
        }
        if phonetic.len() > MAX_PHONETIC_BYTES {
            return Err(CandidateSnapshotError::PhoneticTooLong {
                limit: MAX_PHONETIC_BYTES,
            });
        }
        for (index, candidate) in candidates.iter().enumerate() {
            if candidate.text.len() > MAX_CANDIDATE_TEXT_BYTES {
                return Err(CandidateSnapshotError::CandidateTextTooLong {
                    limit: MAX_CANDIDATE_TEXT_BYTES,
                });
            }
            let duplicate = candidates
                .iter()
                .take(index)
                .any(|earlier| earlier.id == candidate.id);
            if duplicate {
                return Err(CandidateSnapshotError::DuplicateId {
                    id: candidate.id.get(),
                });
            }
        }

        let digest = compute_digest(composition_revision, &candidates);
        Ok(Self {
            generation,
            composition_revision,
            context_revision,
            phonetic,
            candidates,
            digest,
        })
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn composition_revision(&self) -> CompositionRevision {
        self.composition_revision
    }

    #[must_use]
    pub const fn context_revision(&self) -> ContextRevision {
        self.context_revision
    }

    #[must_use]
    pub fn phonetic(&self) -> &str {
        self.phonetic.as_str()
    }

    #[must_use]
    pub fn candidates(&self) -> &[CandidateItem] {
        &self.candidates
    }

    #[must_use]
    pub const fn digest(&self) -> CandidateDigest {
        self.digest
    }

    /// 校验重排结果并返回展示顺序：结果必须是本快照的完整合法排列。
    ///
    /// 先比对四项身份（generation / composition revision / context revision /
    /// digest），再用一次布尔表确认 id 排列的完整性；任何失败整条丢弃，
    /// 返回的索引序列不会修改候选文本、`key_span` 或 kind。
    pub fn validate_reorder(
        &self,
        reorder: &CandidateReorder,
    ) -> Result<Vec<usize>, CandidateReorderError> {
        if reorder.generation != self.generation {
            return Err(CandidateReorderError::GenerationMismatch);
        }
        if reorder.composition_revision != self.composition_revision {
            return Err(CandidateReorderError::CompositionRevisionMismatch);
        }
        if reorder.context_revision != self.context_revision {
            return Err(CandidateReorderError::ContextRevisionMismatch);
        }
        if reorder.candidate_digest != self.digest {
            return Err(CandidateReorderError::DigestMismatch);
        }
        if reorder.ordered_ids.len() > MAX_REORDER_IDS {
            return Err(CandidateReorderError::TooManyIds {
                limit: MAX_REORDER_IDS,
            });
        }
        if reorder.ordered_ids.len() != self.candidates.len() {
            return Err(CandidateReorderError::CountMismatch);
        }

        let mut seen = vec![false; self.candidates.len()];
        let mut order = Vec::with_capacity(reorder.ordered_ids.len());
        for id in &reorder.ordered_ids {
            let position = self
                .candidates
                .iter()
                .position(|candidate| candidate.id == *id)
                .ok_or(CandidateReorderError::UnknownId { id: id.get() })?;
            if seen[position] {
                return Err(CandidateReorderError::DuplicateId { id: id.get() });
            }
            seen[position] = true;
            order.push(position);
        }
        Ok(order)
    }
}

/// Provider 返回的候选重排：只携带顺序与可信度，不携带候选文本。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateReorder {
    request_id: RequestId,
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
    candidate_digest: CandidateDigest,
    ordered_ids: Vec<CandidateId>,
    confidence: Option<Confidence>,
}

impl CandidateReorder {
    #[must_use]
    pub fn new(
        request_id: RequestId,
        generation: Generation,
        composition_revision: CompositionRevision,
        context_revision: ContextRevision,
        candidate_digest: CandidateDigest,
        ordered_ids: Vec<CandidateId>,
        confidence: Option<Confidence>,
    ) -> Self {
        Self {
            request_id,
            generation,
            composition_revision,
            context_revision,
            candidate_digest,
            ordered_ids,
            confidence,
        }
    }

    #[must_use]
    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn composition_revision(&self) -> CompositionRevision {
        self.composition_revision
    }

    #[must_use]
    pub const fn context_revision(&self) -> ContextRevision {
        self.context_revision
    }

    #[must_use]
    pub const fn candidate_digest(&self) -> CandidateDigest {
        self.candidate_digest
    }

    #[must_use]
    pub fn ordered_ids(&self) -> &[CandidateId] {
        &self.ordered_ids
    }

    #[must_use]
    pub const fn confidence(&self) -> Option<Confidence> {
        self.confidence
    }
}

impl TextDigest {
    /// 从候选/目标文本计算确定性摘要；仅用于身份校验，不输出原文。
    #[must_use]
    pub fn compute(text: &str) -> Self {
        Self::new(fnv1a64(FNV_OFFSET_BASIS, text.as_bytes()))
    }
}

/// FNV-1a over the next byte slice, seeded with `seed`.
fn fnv1a64(seed: u64, bytes: &[u8]) -> u64 {
    let mut hash = seed;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(FNV_PRIME);
    }
    hash
}

/// Digest over composition revision, candidate ids, text digests, key spans,
/// kinds and base ranks — the full identity of a snapshot.
fn compute_digest(
    composition_revision: CompositionRevision,
    candidates: &[CandidateItem],
) -> CandidateDigest {
    let mut hash = fnv1a64(FNV_OFFSET_BASIS, &composition_revision.get().to_le_bytes());
    let count = u64::try_from(candidates.len()).unwrap_or(u64::MAX);
    hash = fnv1a64(hash, &count.to_le_bytes());
    for candidate in candidates {
        hash = fnv1a64(hash, &candidate.id.get().to_le_bytes());
        hash = fnv1a64(
            hash,
            &TextDigest::compute(&candidate.text).get().to_le_bytes(),
        );
        hash = fnv1a64(hash, &u64::from(candidate.key_span).to_le_bytes());
        hash = fnv1a64(hash, &[kind_tag(candidate.kind)]);
        hash = fnv1a64(hash, &u64::from(candidate.base_rank).to_le_bytes());
    }
    CandidateDigest::new(hash)
}
const fn kind_tag(kind: CandidateKind) -> u8 {
    match kind {
        CandidateKind::Sentence => 0,
        CandidateKind::Word => 1,
        CandidateKind::Char => 2,
        CandidateKind::Raw => 3,
        CandidateKind::Completion => 4,
    }
}

impl CandidateKind {
    pub const fn from_wire(value: u32) -> Option<Self> {
        match value {
            1 => Some(Self::Sentence),
            2 => Some(Self::Word),
            3 => Some(Self::Char),
            4 => Some(Self::Raw),
            5 => Some(Self::Completion),
            _ => None,
        }
    }

    pub const fn wire_value(self) -> u32 {
        match self {
            Self::Sentence => 1,
            Self::Word => 2,
            Self::Char => 3,
            Self::Raw => 4,
            Self::Completion => 5,
        }
    }

    pub const fn track_a_value(self) -> u32 {
        match self {
            Self::Sentence => 0,
            Self::Word => 1,
            Self::Char => 2,
            Self::Raw => 3,
            Self::Completion => 4,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackCandidate {
    pub stable_id: u64,
    pub base_index: u32,
    pub key_span: u32,
    pub kind: CandidateKind,
    pub text: String,
}

impl TrackCandidate {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.stable_id == 0 || self.key_span == 0 || self.text.len() > MAX_CANDIDATE_TEXT_BYTES {
            return Err(crate::TrackBCError::Field);
        }
        Ok(())
    }

    pub fn into_internal(self) -> Result<CandidateItem, crate::TrackBCError> {
        self.validate()?;
        let key_span =
            u16::try_from(self.key_span).map_err(|_| crate::TrackBCError::LegacyWidth)?;
        let base_rank =
            u16::try_from(self.base_index).map_err(|_| crate::TrackBCError::LegacyWidth)?;
        if self.base_index >= MAX_CANDIDATE_ITEMS as u32 {
            return Err(crate::TrackBCError::LegacyWidth);
        }
        Ok(CandidateItem::new(
            CandidateId::new(self.stable_id),
            self.text,
            key_span,
            self.kind,
            base_rank,
        ))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Utf16Span {
    pub location: u64,
    pub length: u64,
}

impl Utf16Span {
    pub fn validate(self) -> Result<(), crate::TrackBCError> {
        self.location
            .checked_add(self.length)
            .ok_or(crate::TrackBCError::Span)
            .map(|_| ())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FullSpanAnchor {
    pub candidate: TrackCandidate,
    pub phonetic_len: u32,
    pub marked_range: Utf16Span,
    pub expected_preedit: String,
    pub expected_commit: String,
}

impl FullSpanAnchor {
    pub fn from_committed_prefix(
        candidate: TrackCandidate,
        phonetic_len: u32,
        marked_range: Utf16Span,
        expected_preedit: String,
        committed_prefix: impl Into<String>,
    ) -> Result<Self, crate::TrackBCError> {
        let mut expected_commit = committed_prefix.into();
        if expected_commit
            .len()
            .checked_add(candidate.text.len())
            .is_none_or(|bytes| bytes > MAX_ANCHOR_BYTES)
        {
            return Err(crate::TrackBCError::Anchor);
        }
        expected_commit.push_str(&candidate.text);
        let anchor = Self {
            candidate,
            phonetic_len,
            marked_range,
            expected_preedit,
            expected_commit,
        };
        anchor.validate()?;
        Ok(anchor)
    }

    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        self.candidate.validate()?;
        if self.candidate.key_span != self.phonetic_len
            || self.expected_preedit.len() > MAX_ANCHOR_BYTES
            || self.expected_commit.len() > MAX_ANCHOR_BYTES
            || !self.expected_commit.ends_with(&self.candidate.text)
            || self.owned_bytes() > TRACK_BC_OWNED_BYTES
        {
            return Err(crate::TrackBCError::Anchor);
        }
        self.marked_range.validate()
    }

    pub fn owned_bytes(&self) -> usize {
        self.candidate.text.capacity()
            + self.expected_preedit.capacity()
            + self.expected_commit.capacity()
            + std::mem::size_of::<Self>()
    }

    /// 宿主本地 owned 前缀校验；字符串后缀或 Provider 声明不是 ownership 证明。
    pub fn validate_committed_prefix(
        &self,
        committed_prefix: &str,
    ) -> Result<(), crate::TrackBCError> {
        self.validate()?;
        let expected_len = committed_prefix
            .len()
            .checked_add(self.candidate.text.len())
            .ok_or(crate::TrackBCError::Budget)?;
        if expected_len != self.expected_commit.len()
            || self.expected_commit.get(..committed_prefix.len()) != Some(committed_prefix)
            || self.expected_commit.get(committed_prefix.len()..)
                != Some(self.candidate.text.as_str())
        {
            return Err(crate::TrackBCError::Anchor);
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FullSnapshot {
    pub phonetic: String,
    pub candidates: Vec<TrackCandidate>,
    pub anchor: Option<FullSpanAnchor>,
}

impl FullSnapshot {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.phonetic.len() > MAX_PHONETIC_BYTES || self.candidates.len() > MAX_CANDIDATE_ITEMS {
            return Err(crate::TrackBCError::Budget);
        }
        for (index, candidate) in self.candidates.iter().enumerate() {
            candidate.validate()?;
            if candidate.base_index >= self.candidates.len() as u32
                || candidate.key_span as usize > self.phonetic.len()
            {
                return Err(crate::TrackBCError::Field);
            }
            if self.candidates[..index].iter().any(|old| {
                old.stable_id == candidate.stable_id || old.base_index == candidate.base_index
            }) {
                return Err(crate::TrackBCError::Duplicate);
            }
        }
        if let Some(anchor) = &self.anchor {
            anchor.validate()?;
            if anchor.phonetic_len as usize != self.phonetic.len() {
                return Err(crate::TrackBCError::Anchor);
            }
            if self
                .candidates
                .iter()
                .find(|candidate| candidate.stable_id == anchor.candidate.stable_id)
                != Some(&anchor.candidate)
            {
                return Err(crate::TrackBCError::Anchor);
            }
        }
        if self.owned_bytes() > TRACK_BC_OWNED_BYTES {
            return Err(crate::TrackBCError::Budget);
        }
        Ok(())
    }

    pub fn owned_bytes(&self) -> usize {
        self.phonetic.capacity()
            + self.candidates.capacity() * std::mem::size_of::<TrackCandidate>()
            + self
                .candidates
                .iter()
                .map(|candidate| candidate.text.capacity())
                .sum::<usize>()
            + self.anchor.as_ref().map_or(0, FullSpanAnchor::owned_bytes)
            + std::mem::size_of::<Self>()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateOrder {
    pub ids: Vec<u64>,
    pub anchor: Option<FullSpanAnchor>,
}

impl CandidateOrder {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.ids.is_empty() || self.ids.len() > MAX_CANDIDATE_ITEMS {
            return Err(crate::TrackBCError::Permutation);
        }
        for (index, id) in self.ids.iter().enumerate() {
            if *id == 0 || self.ids[..index].contains(id) {
                return Err(crate::TrackBCError::Permutation);
            }
        }
        if let Some(anchor) = &self.anchor {
            anchor.validate()?;
            if self.ids.first() != Some(&anchor.candidate.stable_id) {
                return Err(crate::TrackBCError::Anchor);
            }
        }
        Ok(())
    }

    pub fn validate_against(&self, snapshot: &FullSnapshot) -> Result<(), crate::TrackBCError> {
        self.validate()?;
        snapshot.validate()?;
        if self.ids.len() != snapshot.candidates.len() {
            return Err(crate::TrackBCError::Permutation);
        }
        let mut actual = self.ids.clone();
        actual.sort_unstable();
        let mut expected: Vec<_> = snapshot
            .candidates
            .iter()
            .map(|candidate| candidate.stable_id)
            .collect();
        expected.sort_unstable();
        if actual != expected {
            return Err(crate::TrackBCError::Permutation);
        }
        if let Some(anchor) = &self.anchor {
            anchor.validate()?;
            if self.ids.first() != Some(&anchor.candidate.stable_id)
                || snapshot
                    .candidates
                    .iter()
                    .find(|candidate| candidate.stable_id == anchor.candidate.stable_id)
                    != Some(&anchor.candidate)
            {
                return Err(crate::TrackBCError::Anchor);
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateChanged {
    pub candidate_revision: u64,
    pub total_count: u32,
    pub snapshot: Option<FullSnapshot>,
    pub anchor: Option<FullSpanAnchor>,
}

impl CandidateChanged {
    /// 仅 wake 构建前的容量分支；不得用于接收部分解码的 snapshot。
    pub fn capacity_skip(total_count: u32, anchor: Option<FullSpanAnchor>) -> Self {
        Self {
            candidate_revision: 1,
            total_count,
            snapshot: None,
            anchor: anchor.filter(|value| value.validate().is_ok()),
        }
    }

    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.candidate_revision == 0 {
            return Err(crate::TrackBCError::Field);
        }
        match (&self.snapshot, &self.anchor) {
            (Some(snapshot), outer_anchor) => {
                snapshot.validate()?;
                if self.total_count > MAX_CANDIDATE_ITEMS as u32
                    || snapshot.candidates.len() != self.total_count as usize
                    || snapshot.anchor.as_ref() != outer_anchor.as_ref()
                {
                    return Err(crate::TrackBCError::Field);
                }
            }
            (None, Some(anchor)) => anchor.validate()?,
            (None, None) => {}
        }
        if self.owned_bytes() > TRACK_BC_OWNED_BYTES {
            return Err(crate::TrackBCError::Budget);
        }
        Ok(())
    }

    pub fn owned_bytes(&self) -> usize {
        self.snapshot.as_ref().map_or(0, FullSnapshot::owned_bytes)
            + self.anchor.as_ref().map_or(0, FullSpanAnchor::owned_bytes)
    }

    pub fn validate_with_budget(
        &self,
        input_bytes: usize,
        encoded_bytes: usize,
    ) -> Result<(), crate::TrackBCError> {
        if input_bytes > TRACK_BC_INPUT_BYTES
            || encoded_bytes > TRACK_BC_INPUT_BYTES
            || self.owned_bytes() > TRACK_BC_OWNED_BYTES
        {
            return Err(crate::TrackBCError::Budget);
        }
        self.validate()
    }

    /// ffi wake 在构建 Some 前报告已检查的全表预算；失败整体跳过、不裁剪。
    pub fn from_wake(
        candidate_revision: u64,
        total_count: u32,
        mut snapshot: FullSnapshot,
        independent_anchor: Option<FullSpanAnchor>,
        encoded_bytes: usize,
        owned_bytes: usize,
    ) -> Result<Self, crate::TrackBCError> {
        if candidate_revision == 0 {
            return Err(crate::TrackBCError::Field);
        }
        if snapshot.candidates.len() != total_count as usize {
            return Err(crate::TrackBCError::Field);
        }
        // 只有构建前路径可独立撤销非法 anchor；decoder 必须严格拒绝非法 Some。
        snapshot.anchor = snapshot.anchor.filter(|anchor| anchor.validate().is_ok());
        let fits = total_count <= MAX_CANDIDATE_ITEMS as u32
            && snapshot.validate().is_ok()
            && encoded_bytes <= TRACK_BC_INPUT_BYTES
            && owned_bytes <= TRACK_BC_OWNED_BYTES;
        let change = if fits {
            Self {
                candidate_revision,
                total_count,
                anchor: snapshot.anchor.clone(),
                snapshot: Some(snapshot),
            }
        } else {
            Self {
                candidate_revision,
                ..Self::capacity_skip(total_count, independent_anchor)
            }
        };
        change.validate()?;
        Ok(change)
    }

    pub fn validate_with_owned_budget(
        &self,
        input_bytes: usize,
        encoded_bytes: usize,
        owned_bytes: usize,
    ) -> Result<(), crate::TrackBCError> {
        if owned_bytes > TRACK_BC_OWNED_BYTES {
            return Err(crate::TrackBCError::Budget);
        }
        self.validate_with_budget(input_bytes, encoded_bytes)
    }
}

pub type Candidate = TrackCandidate;
pub type CandidateChangedRecord = CandidateChanged;
