//! Read-only preflight values. Only Engine can construct PreparedCommit / AssociationAcceptProof.
use crate::{Commit, CommittedSegment, LastWord};
use format::ai_contract::{AssociationIdentity, CommitSource, Digest};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor};
use std::sync::{Arc, atomic::AtomicBool};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompositionSnapshot {
    pub(crate) instance: u64,
    pub(crate) revision: u64,
    pub(crate) document: DocumentAnchor,
    pub(crate) cursor: CursorAnchor,
}
#[derive(Clone, Debug)]
pub struct PreparedCommit {
    pub(crate) id: u64,
    /// Clones share one successful-confirm right; previews do not mutate Engine state.
    pub(crate) consumed: Arc<AtomicBool>,
    pub(crate) revision: u64,
    pub(crate) dictionary_epoch: u32,
    pub(crate) origin: Arc<()>,
    pub(crate) text: String,
    pub(crate) reading: Vec<u16>,
    pub(crate) digest: Digest,
    pub(crate) source: CommitSource,
    pub(crate) token: Option<u64>,
    pub(crate) segments: Vec<CommittedSegment>,
    pub(crate) last: Option<LastWord>,
    pub(crate) document: DocumentAnchor,
    pub(crate) cursor: CursorAnchor,
    pub(crate) l1_utf16: u64,
    pub(crate) association: Option<AssociationIdentity>,
}
impl PreparedCommit {
    pub fn id(&self) -> u64 {
        self.id
    }
    pub fn composition_revision(&self) -> u64 {
        self.revision
    }
    pub fn generation(&self) -> u64 {
        self.revision
    }
    pub fn selected_text(&self) -> &str {
        &self.text
    }
    pub fn normalized_reading(&self) -> &[u16] {
        &self.reading
    }
    pub fn preflight_digest(&self) -> Digest {
        self.digest
    }
    pub fn source(&self) -> CommitSource {
        self.source
    }
    pub fn l2_token_id(&self) -> Option<u64> {
        self.token
    }
    pub fn document_anchor(&self) -> &DocumentAnchor {
        &self.document
    }
    pub fn cursor_anchor(&self) -> &CursorAnchor {
        &self.cursor
    }
    pub fn l1_utf16_length(&self) -> u64 {
        self.l1_utf16
    }
}
#[derive(Clone, Debug)]
pub struct AssociationAcceptProof {
    pub(crate) composition_revision: u64,
    pub(crate) generation: u64,
    pub(crate) l1_prepared_digest: Digest,
    pub(crate) association_identity: AssociationIdentity,
}
impl AssociationAcceptProof {
    pub fn composition_revision(&self) -> u64 {
        self.composition_revision
    }
    pub fn generation(&self) -> u64 {
        self.generation
    }
    pub fn l1_prepared_digest(&self) -> Digest {
        self.l1_prepared_digest
    }
    pub fn association_identity(&self) -> &AssociationIdentity {
        &self.association_identity
    }
    pub fn association_text(&self) -> &str {
        &self.association_identity.text
    }
    pub fn anchor_digest(&self) -> Digest {
        self.association_identity.anchor_digest
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum CommitPreviewError {
    #[error("no composition")]
    NoComposition,
    #[error("no full-span default candidate")]
    NoDefaultCandidate,
    #[error("invalid parse proof or preflight target")]
    InvalidParseProof,
    #[error("stale composition")]
    StaleComposition,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum CommitError {
    #[error("stale prepared commit")]
    Stale,
    #[error("invalid atomic receipt")]
    Receipt,
    #[error("host failed atomic commit")]
    HostFailure,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CommitOutcome {
    pub receipt: AtomicCommitReceipt,
    pub new_generation: u64,
    pub learner_event: Option<Commit>,
    pub usage: statistics::UsageDelta,
    pub source: CommitSource,
}
