//! Engine-only registry. AI and FFI carry opaque ids, never a token schema.
use format::{L2RegistrationStamp, RawL2Candidate};
use std::sync::atomic::{AtomicU64, Ordering};

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum L2TokenError {
    #[error("stale L2 registration")]
    Stale,
    #[error("invalid L2 binding")]
    Binding,
    #[error("L2 capacity exceeded")]
    Capacity,
    #[error("L2 reading proof rejected")]
    Reading,
    #[error("unknown or unpublished L2 token")]
    Unknown,
}

/// Locally validated full token. Only Engine registration constructs this record
/// after proving the raw claim against the current scheme, keys and local lexicon.
/// RawL2Candidate (including its legacy alias) alone is never selection authority.
pub(crate) struct RegisteredL2 {
    pub id: u64,
    pub stamp: L2RegistrationStamp,
    pub candidate: RawL2Candidate,
    pub syllables: Vec<u16>,
    pub published: bool,
}
pub(crate) struct CommitRegistry {
    pub instance: u64,
    pub entries: Vec<RegisteredL2>,
    pub last_sequence: u64,
    pub context_revision: u64,
    pub target: Option<(
        format::commit_contract::DocumentAnchor,
        format::commit_contract::CursorAnchor,
    )>,
    pub associations: Vec<format::ai_contract::AssociationIdentity>,
}
impl CommitRegistry {
    pub fn new() -> Self {
        Self {
            instance: issue_id().unwrap_or(0),
            entries: Vec::new(),
            last_sequence: 0,
            context_revision: 0,
            target: None,
            associations: Vec::new(),
        }
    }
}
static NEXT_ID: AtomicU64 = AtomicU64::new(1);
pub(crate) fn issue_id() -> Option<u64> {
    NEXT_ID
        .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |v| v.checked_add(1))
        .ok()
}
