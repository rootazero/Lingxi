//! Versioned host commit value records; Engine owns PreparedCommit and its consumption.
use crate::ai_contract::{CommitSource, Digest};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Utf16Range {
    pub start: u64,
    pub end: u64,
}
impl Utf16Range {
    pub fn length(self) -> Option<u64> {
        self.end.checked_sub(self.start)
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DocumentAnchor {
    pub document_id: Digest,
    pub document_revision: u64,
    pub target_prefix_utf8_digest: Digest,
    pub target_suffix_utf8_digest: Digest,
}
impl DocumentAnchor {
    /// Revisions are diagnostic only. Equality of the target binding never
    /// authenticates a host and never includes unrelated later document edits.
    pub fn same_target(&self, other: &Self) -> bool {
        self.valid()
            && other.valid()
            && self.document_id == other.document_id
            && self.target_prefix_utf8_digest == other.target_prefix_utf8_digest
            && self.target_suffix_utf8_digest == other.target_suffix_utf8_digest
    }
    pub fn valid(&self) -> bool {
        self.document_id != [0; 32]
            && self.target_prefix_utf8_digest != [0; 32]
            && self.target_suffix_utf8_digest != [0; 32]
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CursorAnchor {
    pub document_id: Digest,
    pub utf16_offset: u64,
    pub selection_empty: bool,
    pub surrounding_utf8_digest: Digest,
}
impl CursorAnchor {
    pub fn valid_for(&self, document: &DocumentAnchor) -> bool {
        document.valid()
            && self.document_id == document.document_id
            && self.selection_empty
            && self.surrounding_utf8_digest != [0; 32]
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AtomicCommitReceipt {
    pub prepared_id: u64,
    pub source: CommitSource,
    pub preflight_digest: Digest,
    pub committed_text_digest: Digest,
    pub committed_utf16_range: Utf16Range,
    pub l1_segment_range: Utf16Range,
    pub association_segment_range: Option<Utf16Range>,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub commit_sequence: u64,
    pub host_succeeded: bool,
}
