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
    FNV_OFFSET_BASIS, FNV_PRIME, MAX_CANDIDATE_ITEMS, MAX_CANDIDATE_TEXT_BYTES, MAX_PHONETIC_BYTES,
    MAX_REORDER_IDS,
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
