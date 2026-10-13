//! Edit Transaction 状态机。
//!
//! spec §8：第一版只允许修改本输入法最近产生、且事务记录明确边界的文本段。
//! 事务校验 generation、目标 session、光标（anchor / head）；任一不匹配均原子拒绝。
//! 禁止读取整篇宿主文档做 diff，禁止部分 Provider 输出直接写入永久文档，禁止旧事务覆盖新输入。
//! 每个事务最多一次最终应用。
//!
//! ## 状态语义
//!
//! - `Pending`：等待 `apply` 的活事务。
//! - `Applied`：仅在 generation / session / anchor / head 全部匹配时到达的终态。
//! - `Cancelled`：宿主主动 `cancel` 的终态。
//! - `Rejected { reason }`：anchor / head / session 范围不匹配的终态；reason 取自
//!   `session_mismatch` / `anchor_mismatch` / `head_mismatch`。
//! - `Stale`：generation 过期的终态，或重复 `apply` 在终态上的统一结果。
//!
//! 状态名与 `AiError::code()` 对齐：
//! - `Stale` 终态 → `EditTransactionStale` (code `edit_transaction_stale`)
//! - `Rejected` 终态 → `EditTransactionRejected` (code `edit_transaction_rejected`)
//!
//! 终态上的 `apply` 不修改事务状态；只在已经处于终态时返回 `EditTransactionStale`，
//! 让调用方能继续观测到原本的状态（避免静默覆盖）。

use crate::constants::{MAX_CONTINUATION_BYTES, MAX_REWRITE_BYTES, MAX_UTF16_UNITS};
use crate::{AiError, Generation, SessionId, TextDigest};

/// Edit Transaction 唯一标识。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TransactionId(u64);

impl TransactionId {
    #[must_use]
    pub const fn new(value: u64) -> Self {
        Self(value)
    }

    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

/// 文本光标位置：行号 + 列号；与具体宿主文本模型解耦。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Cursor {
    line: u32,
    column: u32,
}

impl Cursor {
    #[must_use]
    pub const fn new(line: u32, column: u32) -> Self {
        Self { line, column }
    }

    #[must_use]
    pub const fn line(&self) -> u32 {
        self.line
    }

    #[must_use]
    pub const fn column(&self) -> u32 {
        self.column
    }
}

/// 待应用的 Edit Transaction：宿主已记录 IME 产生的文本段范围与 session。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingTransaction {
    transaction_id: TransactionId,
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
    original_digest: TextDigest,
}

impl PendingTransaction {
    /// 记录一个新事务；`anchor <= head`（按 line/column 字典序）是硬不变量。
    ///
    /// 调用方必须按 IME 文本段实际起止顺序传入；逆序是编程错误，直接 panic。
    /// 这把"传入非法事务"的 bug 推到最早时刻，避免在 `apply` 时出现奇怪的
    /// `Stale` / `Rejected` 误判。
    #[must_use]
    pub fn begin(
        transaction_id: TransactionId,
        generation: Generation,
        session: SessionId,
        anchor: Cursor,
        head: Cursor,
    ) -> Self {
        Self::begin_with_digest(
            transaction_id,
            generation,
            session,
            anchor,
            head,
            TextDigest::new(0),
        )
    }

    #[must_use]
    pub fn begin_with_digest(
        transaction_id: TransactionId,
        generation: Generation,
        session: SessionId,
        anchor: Cursor,
        head: Cursor,
        original_digest: TextDigest,
    ) -> Self {
        if !cursor_ordered(anchor, head) {
            panic!(
                "PendingTransaction::begin: anchor must be <= head \
                 (anchor line {} column {}, head line {} column {})",
                anchor.line(),
                anchor.column(),
                head.line(),
                head.column(),
            );
        }
        Self {
            transaction_id,
            generation,
            session,
            anchor,
            head,
            original_digest,
        }
    }

    #[must_use]
    pub const fn original_digest(&self) -> TextDigest {
        self.original_digest
    }

    /// 装入事务状态机。
    #[must_use]
    pub const fn into_pending(self) -> EditTransaction {
        EditTransaction::Pending(self)
    }

    #[must_use]
    pub const fn transaction_id(&self) -> TransactionId {
        self.transaction_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn session(&self) -> SessionId {
        self.session
    }

    #[must_use]
    pub const fn anchor(&self) -> Cursor {
        self.anchor
    }

    #[must_use]
    pub const fn head(&self) -> Cursor {
        self.head
    }
}

/// Cursor 的偏序：`a <= b` 当且仅当 `a` 字典序不晚于 `b`（先比 line，再比 column）。
/// 同一光标（`a == b`）视为合法，表示零长度选择。
const fn cursor_ordered(a: Cursor, b: Cursor) -> bool {
    if a.line() != b.line() {
        return a.line() < b.line();
    }
    a.column() <= b.column()
}

/// 已应用的 Edit：原子事务产出，仅作宿主结果回报。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppliedEdit {
    transaction_id: TransactionId,
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
    original_digest: TextDigest,
    text: String,
}

impl AppliedEdit {
    #[must_use]
    pub const fn transaction_id(&self) -> TransactionId {
        self.transaction_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn session(&self) -> SessionId {
        self.session
    }

    #[must_use]
    pub const fn anchor(&self) -> Cursor {
        self.anchor
    }

    #[must_use]
    pub const fn head(&self) -> Cursor {
        self.head
    }

    #[must_use]
    pub const fn original_digest(&self) -> TextDigest {
        self.original_digest
    }

    #[must_use]
    pub fn text(&self) -> &str {
        self.text.as_str()
    }
}

/// 宿主传入的当前目标快照：用来与事务记录的目标做严格比对。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TargetSnapshot {
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
}

impl TargetSnapshot {
    #[must_use]
    pub const fn new(session: SessionId, anchor: Cursor, head: Cursor) -> Self {
        Self {
            session,
            anchor,
            head,
        }
    }

    #[must_use]
    pub const fn session(&self) -> SessionId {
        self.session
    }

    #[must_use]
    pub const fn anchor(&self) -> Cursor {
        self.anchor
    }

    #[must_use]
    pub const fn head(&self) -> Cursor {
        self.head
    }
}

/// `Rejected` 终态的稳定 reason 字符串；被 `AiError::EditTransactionRejected::reason`
/// 透传给宿主。`generation_mismatch` 不在此列——它走 `Stale` 终态。
pub const REJECT_REASON_SESSION_MISMATCH: &str = "session_mismatch";
pub const REJECT_REASON_ANCHOR_MISMATCH: &str = "anchor_mismatch";
pub const REJECT_REASON_HEAD_MISMATCH: &str = "head_mismatch";
pub const REJECT_REASON_DIGEST_MISMATCH: &str = "original_digest_mismatch";

/// Edit Transaction 状态机。
///
/// 终态语义（与 `AiError::code()` 对齐）：
///
/// | 当前状态 | apply 输入                 | 新状态            | 错误                              |
/// |----------|---------------------------|-------------------|-----------------------------------|
/// | Pending  | generation 不匹配         | `Stale`           | `EditTransactionStale`            |
/// | Pending  | session 不匹配            | `Rejected`        | `EditTransactionRejected`         |
/// | Pending  | anchor 不匹配             | `Rejected`        | `EditTransactionRejected`         |
/// | Pending  | head 不匹配               | `Rejected`        | `EditTransactionRejected`         |
/// | Pending  | 全部匹配                  | `Applied`         | `Ok(AppliedEdit)`                 |
/// | 任意终态 | 任意                      | 不变              | `EditTransactionStale`            |
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EditTransaction {
    Pending(PendingTransaction),
    Applied(AppliedEdit),
    Cancelled {
        transaction_id: TransactionId,
        generation: Generation,
    },
    Rejected {
        transaction_id: TransactionId,
        generation: Generation,
        reason: &'static str,
    },
    Stale {
        transaction_id: TransactionId,
        generation: Generation,
    },
}

impl EditTransaction {
    /// 原子校验并应用 Provider/host 提供的文本。
    ///
    /// 验证顺序：
    /// 1. 事务状态必须是 `Pending`；否则状态不变，返回 `EditTransactionStale`。
    /// 2. generation 必须与 `current_generation` 一致；否则变到 `Stale` 并返回
    ///    `EditTransactionStale`（代码 `edit_transaction_stale`）。
    /// 3. session 必须与 `target.session()` 一致；否则变到 `Rejected` 并返回
    ///    `EditTransactionRejected`（reason = `session_mismatch`）。
    /// 4. anchor 必须与 `target.anchor()` 一致；reason = `anchor_mismatch`。
    /// 5. head 必须与 `target.head()` 一致；reason = `head_mismatch`。
    ///
    /// 所有验证失败都是原子的：状态机跳到对应终态，原 `PendingTransaction` 被消费，
    /// 调用方拿到 `AiError`。任意终态上重复 `apply` 不会修改事务状态，仅返回 stale 错误，
    /// 让宿主仍能观测到原本的终态。
    pub fn begin_suggestion(
        suggestion: &crate::CorrectionSuggestion,
        transaction_id: TransactionId,
    ) -> PendingTransaction {
        PendingTransaction::begin_with_digest(
            transaction_id,
            suggestion.generation(),
            suggestion.target().session(),
            suggestion.target().anchor(),
            suggestion.target().head(),
            suggestion.original_digest(),
        )
    }

    pub fn apply(
        &mut self,
        result: &str,
        current_generation: Generation,
        target: &TargetSnapshot,
    ) -> Result<AppliedEdit, AiError> {
        self.apply_checked(result, current_generation, target, TextDigest::new(0))
    }

    #[must_use]
    pub const fn original_digest(&self) -> Option<TextDigest> {
        match self {
            Self::Pending(pending) => Some(pending.original_digest()),
            Self::Applied(applied) => Some(applied.original_digest()),
            Self::Cancelled { .. } | Self::Rejected { .. } | Self::Stale { .. } => None,
        }
    }

    pub fn apply_checked(
        &mut self,
        result: &str,
        current_generation: Generation,
        target: &TargetSnapshot,
        original_digest: TextDigest,
    ) -> Result<AppliedEdit, AiError> {
        // 终态上的 apply 不改变事务状态；只返回 stale 错误。
        if !self.is_pending() {
            let terminal_id = match &*self {
                Self::Applied(a) => a.transaction_id(),
                Self::Cancelled { transaction_id, .. } => *transaction_id,
                Self::Rejected { transaction_id, .. } => *transaction_id,
                Self::Stale { transaction_id, .. } => *transaction_id,
                Self::Pending(_) => unreachable!("checked is_pending above"),
            };
            return Err(AiError::EditTransactionStale {
                transaction_id: terminal_id.get(),
            });
        }

        let pending = match &*self {
            Self::Pending(pending) => pending.clone(),
            _ => unreachable!("checked is_pending above"),
        };

        if pending.generation() != current_generation {
            let id = pending.transaction_id();
            *self = Self::Stale {
                transaction_id: id,
                generation: pending.generation(),
            };
            return Err(AiError::EditTransactionStale {
                transaction_id: id.get(),
            });
        }

        if pending.session() != target.session() {
            return Err(Self::reject(self, pending, REJECT_REASON_SESSION_MISMATCH));
        }
        if pending.anchor() != target.anchor() {
            return Err(Self::reject(self, pending, REJECT_REASON_ANCHOR_MISMATCH));
        }
        if pending.head() != target.head() {
            return Err(Self::reject(self, pending, REJECT_REASON_HEAD_MISMATCH));
        }
        if pending.original_digest() != original_digest {
            return Err(Self::reject(self, pending, REJECT_REASON_DIGEST_MISMATCH));
        }

        let applied = AppliedEdit {
            transaction_id: pending.transaction_id(),
            generation: pending.generation(),
            session: pending.session(),
            anchor: pending.anchor(),
            head: pending.head(),
            original_digest: pending.original_digest(),
            text: result.to_owned(),
        };
        *self = Self::Applied(applied.clone());
        Ok(applied)
    }

    /// 取消一个 Pending 事务；非 Pending 返回 false。
    pub fn cancel(&mut self) -> bool {
        match self {
            Self::Pending(pending) => {
                let id = pending.transaction_id();
                let generation = pending.generation();
                *self = Self::Cancelled {
                    transaction_id: id,
                    generation,
                };
                true
            }
            _ => false,
        }
    }

    #[must_use]
    pub const fn is_pending(&self) -> bool {
        matches!(self, Self::Pending(_))
    }

    #[must_use]
    pub const fn is_applied(&self) -> bool {
        matches!(self, Self::Applied(_))
    }

    #[must_use]
    pub const fn is_cancelled(&self) -> bool {
        matches!(self, Self::Cancelled { .. })
    }

    #[must_use]
    pub const fn is_rejected(&self) -> bool {
        matches!(self, Self::Rejected { .. })
    }

    #[must_use]
    pub const fn is_stale(&self) -> bool {
        matches!(self, Self::Stale { .. })
    }

    fn reject(slot: &mut Self, pending: PendingTransaction, reason: &'static str) -> AiError {
        let id = pending.transaction_id();
        *slot = Self::Rejected {
            transaction_id: id,
            generation: pending.generation(),
            reason,
        };
        AiError::EditTransactionRejected {
            transaction_id: id.get(),
            reason,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pending(
        id: u64,
        generation: u64,
        session: u64,
        anchor: Cursor,
        head: Cursor,
    ) -> EditTransaction {
        PendingTransaction::begin(
            TransactionId::new(id),
            Generation::new(generation),
            SessionId::new(session),
            anchor,
            head,
        )
        .into_pending()
    }

    #[test]
    fn transition_to_applied_records_text() {
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 4);
        let mut tx = pending(1, 1, 1, anchor, head);
        let target = TargetSnapshot::new(SessionId::new(1), anchor, head);
        let applied = tx.apply("新", Generation::new(1), &target).unwrap();
        assert_eq!(applied.text(), "新");
        assert!(tx.is_applied());
    }

    #[test]
    fn cancel_is_idempotent_and_terminal() {
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 1);
        let mut tx = pending(2, 1, 1, anchor, head);
        assert!(tx.cancel());
        assert!(tx.is_cancelled());
        assert!(!tx.cancel());
    }

    #[test]
    fn generation_mismatch_transitions_to_stale_not_rejected() {
        // 文档化语义：generation mismatch 走 Stale 终态，与 EditTransactionStale 错误码对齐。
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 1);
        let mut tx = pending(3, 5, 1, anchor, head);
        let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

        let err = tx
            .apply("x", Generation::new(6), &target)
            .expect_err("current generation differs from recorded generation");
        assert_eq!(err.code(), "edit_transaction_stale");
        assert!(
            tx.is_stale(),
            "generation mismatch must transition to Stale"
        );
        assert!(!tx.is_pending());
        assert!(!tx.is_rejected());
    }

    #[test]
    fn terminal_apply_does_not_mutate_state() {
        // 任意终态上的 apply 不改变事务状态。
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 1);

        let mut applied = pending(4, 1, 1, anchor, head);
        let target = TargetSnapshot::new(SessionId::new(1), anchor, head);
        applied.apply("a", Generation::new(1), &target).unwrap();
        let snapshot = applied.clone();
        let _ = applied.apply("b", Generation::new(1), &target);
        assert_eq!(applied, snapshot, "Applied state must not change");

        let mut cancelled = pending(5, 1, 1, anchor, head);
        cancelled.cancel();
        let snapshot = cancelled.clone();
        let _ = cancelled.apply("b", Generation::new(1), &target);
        assert_eq!(cancelled, snapshot, "Cancelled state must not change");

        let mut rejected = pending(6, 1, 1, anchor, head);
        let wrong_session = TargetSnapshot::new(SessionId::new(2), anchor, head);
        rejected
            .apply("a", Generation::new(1), &wrong_session)
            .expect_err("should reject");
        let snapshot = rejected.clone();
        let _ = rejected.apply("b", Generation::new(1), &target);
        assert_eq!(rejected, snapshot, "Rejected state must not change");

        let mut stale = pending(7, 1, 1, anchor, head);
        let wrong_generation = TargetSnapshot::new(SessionId::new(1), anchor, head);
        stale
            .apply("a", Generation::new(99), &wrong_generation)
            .expect_err("should go stale");
        let snapshot = stale.clone();
        let _ = stale.apply("b", Generation::new(99), &wrong_generation);
        assert_eq!(stale, snapshot, "Stale state must not change");
    }

    #[test]
    #[should_panic(expected = "anchor must be <= head")]
    fn anchor_after_head_panics_on_construction() {
        // anchor 在 head 之后是非法顺序；构造函数直接 panic。
        let _ = PendingTransaction::begin(
            TransactionId::new(99),
            Generation::new(1),
            SessionId::new(1),
            Cursor::new(2, 0),
            Cursor::new(1, 9),
        );
    }

    #[test]
    fn zero_length_selection_is_a_valid_range() {
        // anchor == head 表示零长度选择，是合法事务。
        let same = Cursor::new(0, 0);
        let tx = PendingTransaction::begin(
            TransactionId::new(100),
            Generation::new(1),
            SessionId::new(1),
            same,
            same,
        );
        assert_eq!(tx.anchor(), tx.head());
    }
}

pub type TrackUtf16Span = crate::candidate::Utf16Span;
fn utf16_units(text: &str) -> usize {
    text.chars().map(char::len_utf16).sum()
}
fn utf16_byte_offset(text: &str, requested: u64) -> Option<usize> {
    let mut units = 0u64;
    for (byte, ch) in text.char_indices() {
        if units == requested {
            return Some(byte);
        }
        units = units.checked_add(ch.len_utf16() as u64)?;
        if units > requested {
            return None;
        }
    }
    (units == requested).then_some(text.len())
}
fn utf16_slice(text: &str, span: TrackUtf16Span) -> Option<&str> {
    let end = span.location.checked_add(span.length)?;
    text.get(utf16_byte_offset(text, span.location)?..utf16_byte_offset(text, end)?)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommitProof {
    pub segment_id: u64,
    pub source: crate::ProofSource,
    pub range: TrackUtf16Span,
    pub original: String,
    pub expected_replacement_range: TrackUtf16Span,
}
impl CommitProof {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.segment_id == 0
            || self.source != crate::ProofSource::OwnCommit
            || self.original.len() > MAX_REWRITE_BYTES
            || utf16_units(&self.original) > MAX_UTF16_UNITS
        {
            return Err(crate::TrackBCError::Proof);
        }
        self.range.validate()?;
        self.expected_replacement_range.validate()?;
        let end = self
            .range
            .location
            .checked_add(self.range.length)
            .ok_or(crate::TrackBCError::Proof)?;
        let target_end = self
            .expected_replacement_range
            .location
            .checked_add(self.expected_replacement_range.length)
            .ok_or(crate::TrackBCError::Proof)?;
        if self.expected_replacement_range.location < self.range.location
            || target_end > end
            || u64::try_from(utf16_units(&self.original)).ok()
                != Some(self.expected_replacement_range.length)
        {
            return Err(crate::TrackBCError::Proof);
        }
        Ok(())
    }
    pub fn validate_against_owned(&self, owned: &str) -> Result<(), crate::TrackBCError> {
        self.validate()?;
        let full = owned;
        let relative = TrackUtf16Span {
            location: self.expected_replacement_range.location - self.range.location,
            length: self.expected_replacement_range.length,
        };
        let target = utf16_slice(owned, relative).ok_or(crate::TrackBCError::Proof)?;
        if full.len() > MAX_REWRITE_BYTES
            || utf16_units(full) > MAX_UTF16_UNITS
            || u64::try_from(utf16_units(full)).ok() != Some(self.range.length)
            || target != self.original
        {
            return Err(crate::TrackBCError::Proof);
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CPreviewTarget {
    pub original: String,
    pub redacted: String,
    pub selected_range: TrackUtf16Span,
    pub proof: Option<CommitProof>,
    pub config_revision: u64,
    pub confirm_nonce: u64,
}
pub(crate) fn valid_c_text(value: &str) -> bool {
    value.len() <= MAX_REWRITE_BYTES && utf16_units(value) <= MAX_UTF16_UNITS
}
impl CPreviewTarget {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if !valid_c_text(&self.original)
            || !valid_c_text(&self.redacted)
            || self.config_revision == 0
        {
            return Err(crate::TrackBCError::Field);
        }
        self.selected_range.validate()?;
        if self.selected_range.length != utf16_units(&self.original) as u64 {
            return Err(crate::TrackBCError::Proof);
        }
        if let Some(proof) = &self.proof {
            proof.validate()?;
            if proof.expected_replacement_range != self.selected_range
                || proof.original != self.original
            {
                return Err(crate::TrackBCError::Proof);
            }
        }
        Ok(())
    }
}
use crate::types::RewriteApplyMode;
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RewritePreviewResult {
    pub result: String,
    pub result_revision: u64,
    pub apply_nonce: u64,
    pub apply_mode: RewriteApplyMode,
}
impl RewritePreviewResult {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        crate::types::require(
            valid_c_text(&self.result) && self.result_revision != 0 && self.apply_nonce != 0,
            crate::TrackBCError::Field,
        )
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApplyPermit {
    pub result: String,
    pub selected_range: TrackUtf16Span,
    pub proof: Option<CommitProof>,
    pub result_revision: u64,
    pub apply_nonce: u64,
    pub apply_mode: RewriteApplyMode,
}
impl ApplyPermit {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if !valid_c_text(&self.result) || self.result_revision == 0 || self.apply_nonce == 0 {
            return Err(crate::TrackBCError::Field);
        }
        if self.apply_mode == RewriteApplyMode::OwnedApply && self.proof.is_none() {
            return Err(crate::TrackBCError::Proof);
        }
        if let Some(proof) = &self.proof {
            proof.validate()?;
            if proof.expected_replacement_range != self.selected_range {
                return Err(crate::TrackBCError::Proof);
            }
        }
        self.selected_range.validate()
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RewriteSend {
    pub system: String,
    pub redacted: String,
    pub config_revision: u64,
}
impl RewriteSend {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.system != crate::constants::TRACK_BC_REWRITE_SYSTEM
            || !valid_c_text(&self.redacted)
            || self.config_revision == 0
        {
            Err(crate::TrackBCError::Field)
        } else {
            Ok(())
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuationRecord {
    pub anchor: crate::FullSpanAnchor,
    pub suffix: String,
    pub continuation_nonce: u64,
}
impl ContinuationRecord {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        self.anchor.validate()?;
        crate::types::require(
            self.suffix.len() <= MAX_CONTINUATION_BYTES && self.continuation_nonce != 0,
            crate::TrackBCError::Field,
        )
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuationApply {
    pub anchor: crate::FullSpanAnchor,
    pub suffix: String,
    pub continuation_nonce: u64,
}
impl ContinuationApply {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        self.anchor.validate()?;
        crate::types::require(
            self.continuation_nonce != 0 && self.suffix.len() <= MAX_CONTINUATION_BYTES,
            crate::TrackBCError::Field,
        )
    }
}
