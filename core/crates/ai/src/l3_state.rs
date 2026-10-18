//! Shared ledger value contract, not a ledger implementation or authority.
use format::ai_contract::Digest;
use format::commit_contract::{CursorAnchor, DocumentAnchor, Utf16Range};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum L3TransactionState {
    Pending,
    Applied,
    Undone,
    Invalid,
}
impl L3TransactionState {
    /// Allowed edges only; the future ledger must additionally verify the event
    /// (successful host write/undo or invalidation) before mutating its state.
    pub fn can_transition_to(self, next: Self) -> bool {
        matches!(
            (self, next),
            (Self::Pending, Self::Applied | Self::Invalid)
                | (Self::Applied, Self::Undone | Self::Invalid)
                | (Self::Undone, Self::Invalid)
        )
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum L3UndoError {
    NotLatest,
    NewInputOverlaps,
    StaleAnchor,
    DigestMismatch,
    AlreadyUndone,
    HostFailure,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProducedSpanSource {
    L1,
    L2Candidate,
    Association,
    RawLingxiCommit,
}
/// Readable value snapshot only. A struct literal never creates ProducedSpanProof.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProducedSpan {
    pub span_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub generation_start: u64,
    pub generation_end: u64,
    pub commit_sequence: u64,
    pub document_anchor: DocumentAnchor,
    pub utf16_range: Utf16Range,
    pub exact_text: String,
    pub utf8_digest: Digest,
    pub source: ProducedSpanSource,
    pub previous_span: Option<u64>,
    pub valid: bool,
}
/// Contiguity is proved by Task 6, never inferred from this public snapshot.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProducedSentence {
    pub sentence_id: u64,
    pub component_span_ids: Vec<u64>,
    pub session_id: u64,
    pub activation_id: u64,
    pub commit_sequence_start: u64,
    pub commit_sequence_end: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub correction_generation: u64,
    pub state: L3TransactionState,
}
