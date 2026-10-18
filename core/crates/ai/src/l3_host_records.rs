//! Frozen host carriers only; no ledger/scheduler/automatic replacement implementation.
use crate::l3_contract::{CorrectionKind, LocalEdit};
use format::ai_contract::Digest;
use format::commit_contract::{CursorAnchor, DocumentAnchor, Utf16Range};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3CorrectionResult {
    pub schema_version: u32,
    pub correction_kind: CorrectionKind,
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub config_revision: u64,
    pub privacy_revision: u64,
    pub cursor_anchor: CursorAnchor,
    pub document_anchor: DocumentAnchor,
    pub expected_utf8_digest: Digest,
    pub expected_text: String,
    pub replacement_text: String,
    pub edits: Vec<LocalEdit>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3ValidationContext {
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub config_revision: u64,
    pub privacy_revision: u64,
    pub current_document_anchor: DocumentAnchor,
    pub current_cursor_anchor: CursorAnchor,
    pub target_range: Utf16Range,
    pub platform_atomic_replace_ready: bool,
}
/// Deliberately opaque: only the Rust ledger (Task 6) will get a constructor.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProducedSpanProof {
    pub(crate) sentence_id: u64,
    pub(crate) component_span_ids: Vec<u64>,
    pub(crate) session_id: u64,
    pub(crate) activation_id: u64,
    pub(crate) correction_generation: u64,
    pub(crate) expected_text: String,
    pub(crate) expected_utf8_digest: Digest,
    pub(crate) utf16_range: Utf16Range,
    pub(crate) document_anchor: DocumentAnchor,
    pub(crate) cursor_anchor: CursorAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidatedL3Correction {
    pub(crate) source_sentence_id: u64,
    pub(crate) session_id: u64,
    pub(crate) activation_id: u64,
    pub(crate) correction_generation: u64,
    pub(crate) expected_text: String,
    pub(crate) replacement_text: String,
    pub(crate) expected_utf8_digest: Digest,
    pub(crate) edits: Vec<LocalEdit>,
    pub(crate) proof: ProducedSpanProof,
    pub(crate) pre_write_cursor_anchor: CursorAnchor,
    pub(crate) pre_write_document_anchor: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostReadbackWindow {
    pub session_id: u64,
    pub activation_id: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub window_range: Utf16Range,
    pub window_text: String,
    pub window_utf8_digest: Digest,
    pub capability_revision: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostRangeProof {
    pub source_sentence_id: u64,
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
    pub capability_revision: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AtomicReplaceRequest {
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub replacement_text: String,
    pub correction_generation: u64,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AtomicReplaceReceipt {
    pub transaction_id: u64,
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub host_succeeded: bool,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
    pub new_utf16_range: Utf16Range,
    pub new_cursor_anchor: CursorAnchor,
    pub new_document_anchor: DocumentAnchor,
    pub old_text: String,
    pub new_text: String,
    pub old_utf8_digest: Digest,
    pub new_utf8_digest: Digest,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum L3TransactionState {
    Applied,
    Undone,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3TransactionReceipt {
    pub transaction_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub component_span_ids: Vec<u64>,
    pub source_sentence_id: u64,
    pub expected_text: String,
    pub replacement_text: String,
    pub expected_utf8_digest: Digest,
    pub replacement_utf8_digest: Digest,
    pub expected_utf16_range: Utf16Range,
    pub replacement_utf16_range: Utf16Range,
    pub correction_generation: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub atomic_receipt: AtomicReplaceReceipt,
    pub state: L3TransactionState,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3UndoContext {
    pub session_id: u64,
    pub activation_id: u64,
    pub source_sentence_id: u64,
    pub latest_transaction_id: Option<u64>,
    pub current_correction_generation: u64,
    pub current_text: String,
    pub current_utf8_digest: Digest,
    pub current_utf16_range: Utf16Range,
    pub current_cursor: CursorAnchor,
    pub current_document: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UndoReceipt {
    pub transaction_id: u64,
    pub restored_text: String,
    pub restored_utf8_digest: Digest,
    pub restored_utf16_range: Utf16Range,
    pub atomic_receipt: AtomicReplaceReceipt,
    pub ledger_state: L3TransactionState,
    pub restored_correction_generation: u64,
}
