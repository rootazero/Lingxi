//! Deterministic L2 overlay core for the first-page replacement tail.
//!
//! Pure, single-threaded, clock-free projection: it maps a locally-validated L2
//! result plus the current L1 snapshot, page geometry, highlight identity and
//! config onto a first-page tail overlay. It never reads the clock, threads, or
//! platform APIs, and it never mints Engine tokens — only
//! `Engine::register_l2_candidates` / `Engine::publish_l2_candidates` may do
//! that. Hosts read [`L2Overlay::registration_input`] (validated candidate
//! references + registration stamp) and drive the
//! `register → install → publish` sequence themselves.
//!
//! Fail-closed: any identity / anchor / page / capacity / highlight violation
//! drops the whole batch — no partial overlay, no empty gray placeholders.
//!
//! Layout model (spec §6.3): `L1[0..n)` is the base sequence and page 0 has
//! `page_capacity` slots. L2 candidates are appended only at the tail of page 0:
//! - when `l1_count < page_capacity`, the L2 tail fills the empty slots right
//!   after the last L1 item (no displacement, no placeholder gap);
//! - when `l1_count >= page_capacity`, the L2 tail displaces the last
//!   `published_l2_count` L1 items, which paginate into page 1+ in original
//!   order (never lost, never re-shown with L2).

use crate::candidate::{CandidateItem, CandidateSnapshot};
use crate::constants::MAX_CANDIDATE_ITEMS;
use crate::l2_contract::{L2RequestStamp, LocallyValidatedL2Result, ValidatedAssociation};
use crate::types::CandidateId;
use format::ai_contract::{ByteSpan, CandidateSource, Digest, ValidatedL2Candidate};
use format::constants::ASSOCIATION_MAX_ITEMS;
use format::L2RegistrationStamp;
use thiserror::Error;

/// Replacement-slot bound: only 1 or 2 tail slots are permitted; the default is 2.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct L2OverlayConfig {
    replacement_slots: u8,
}

impl L2OverlayConfig {
    pub const MIN_SLOTS: u8 = 1;
    pub const MAX_SLOTS: u8 = 2;

    /// Rejects any slot count outside `1..=2`; there is no "unlimited" or
    /// zero-slot mode. Prefer [`L2OverlayConfig::default`] for the normal case.
    pub const fn new(replacement_slots: u8) -> Result<Self, L2OverlayError> {
        if replacement_slots < Self::MIN_SLOTS || replacement_slots > Self::MAX_SLOTS {
            return Err(L2OverlayError::InvalidSlots(replacement_slots));
        }
        Ok(Self { replacement_slots })
    }

    #[must_use]
    pub const fn replacement_slots(self) -> u8 {
        self.replacement_slots
    }
}

impl Default for L2OverlayConfig {
    fn default() -> Self {
        Self { replacement_slots: 2 }
    }
}

/// Binds the overlay to the exact local request stamp. Holding the full
/// [`L2RequestStamp`] binds `generation`, `composition_revision`,
/// `context_revision` and `l1_candidate_digest` (plus every other stamp field)
/// in a single equality comparison.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2OverlayAnchor {
    stamp: L2RequestStamp,
}

impl L2OverlayAnchor {
    pub fn new(stamp: L2RequestStamp) -> Self {
        Self { stamp }
    }

    #[must_use]
    pub fn stamp(&self) -> &L2RequestStamp {
        &self.stamp
    }

    #[must_use]
    pub fn matches(&self, stamp: &L2RequestStamp) -> bool {
        &self.stamp == stamp
    }
}

/// A validated L2 candidate prepared for display in a first-page tail slot.
///
/// Wraps the immutable [`ValidatedL2Candidate`], preserving its `source`,
/// `key_span` and `proof_digest`. No Engine token is minted here.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2OverlayCandidate {
    candidate: ValidatedL2Candidate,
}

impl L2OverlayCandidate {
    fn from_validated(candidate: ValidatedL2Candidate) -> Self {
        Self { candidate }
    }

    #[must_use]
    pub fn candidate(&self) -> &ValidatedL2Candidate {
        &self.candidate
    }

    #[must_use]
    pub fn text(&self) -> &str {
        &self.candidate.text
    }

    #[must_use]
    pub fn source(&self) -> CandidateSource {
        self.candidate.source
    }

    #[must_use]
    pub fn key_span(&self) -> ByteSpan {
        self.candidate.key_span
    }

    #[must_use]
    pub fn proof_digest(&self) -> Digest {
        self.candidate.proof_digest
    }
}

/// A bounded association kept in its own region, preserving the validated
/// source identity and consume-once accept token. Never mixed into candidates.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2OverlayAssociation {
    association: ValidatedAssociation,
}

impl L2OverlayAssociation {
    fn from_validated(association: ValidatedAssociation) -> Self {
        Self { association }
    }

    #[must_use]
    pub fn association(&self) -> &ValidatedAssociation {
        &self.association
    }

    #[must_use]
    pub fn text(&self) -> &str {
        &self.association.identity.text
    }

    #[must_use]
    pub fn accept_token(&self) -> &crate::l2_contract::AssociationAcceptToken {
        &self.association.accept_token
    }
}

/// Which candidate the user is currently highlighting. Identity is never reduced
/// to text: L1 uses its `CandidateId`, L2 uses the full validated candidate
/// (source + text + key span + proof digest).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum L2OverlayHighlight {
    /// No candidate is highlighted.
    None,
    /// An L1 candidate, by `CandidateId`.
    L1(CandidateId),
    /// An L2 candidate, by its full validated identity.
    L2(ValidatedL2Candidate),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum L2OverlayError {
    #[error("replacement slots {0} outside 1..=2")]
    InvalidSlots(u8),
    #[error("overlay install requires the first page (page 0)")]
    NotFirstPage,
    #[error("page capacity is zero or exceeds candidate limits")]
    Capacity,
    #[error("snapshot identity does not match the overlay anchor")]
    SnapshotMismatch,
    #[error("validated result does not match the overlay anchor")]
    AnchorMismatch,
    #[error("current highlight occupies an affected tail slot")]
    HighlightAffected,
}

/// The immutable first-page overlay projection for Swift/FFI consumption.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2Overlay {
    anchor: L2OverlayAnchor,
    l1_prefix: Vec<CandidateItem>,
    l2_candidates: Vec<L2OverlayCandidate>,
    associations: Vec<L2OverlayAssociation>,
    append_index: usize,
    displaced_l1: Vec<CandidateItem>,
}

impl L2Overlay {
    /// Compute the first-page overlay or fail closed, dropping the whole batch.
    ///
    /// `result` must have been produced by [`L2ProviderResponse::validate_locally`]
    /// against exactly `anchor`'s stamp; the overlay never re-runs the provider
    /// parser or reading prover.
    pub fn install(
        snapshot: &CandidateSnapshot,
        result: &LocallyValidatedL2Result,
        anchor: L2OverlayAnchor,
        page_capacity: usize,
        current_page_index: usize,
        highlight: L2OverlayHighlight,
        config: L2OverlayConfig,
    ) -> Result<Self, L2OverlayError> {
        let stamp = anchor.stamp().clone();
        stamp
            .validate()
            .map_err(|_| L2OverlayError::AnchorMismatch)?;

        if current_page_index != 0 {
            return Err(L2OverlayError::NotFirstPage);
        }
        if page_capacity == 0 || page_capacity > MAX_CANDIDATE_ITEMS {
            return Err(L2OverlayError::Capacity);
        }

        // Snapshot identity binds generation / composition / context revision.
        // `l1_candidate_digest` is bound inside the full stamp the anchor holds.
        if snapshot.generation().get() != stamp.generation
            || snapshot.composition_revision().get() != stamp.composition_revision
            || snapshot.context_revision().get() != stamp.context_revision
        {
            return Err(L2OverlayError::SnapshotMismatch);
        }
        if result.as_result().request != stamp {
            return Err(L2OverlayError::AnchorMismatch);
        }

        let l1 = snapshot.candidates();
        let l1_count = l1.len();
        let l1_on_first_page = l1_count.min(page_capacity);

        // Text is used only for the same-text dedup filter against the visible
        // first page; L1/L2 identity is never reduced to text.
        let first_page_texts: Vec<&str> = l1[..l1_on_first_page]
            .iter()
            .map(|c| c.text())
            .collect();

        // Empty slots after L1 (regime A) or the fully displaceable page (regime B).
        let available_tail = if l1_count < page_capacity {
            page_capacity - l1_count
        } else {
            page_capacity
        };
        let cap = (config.replacement_slots() as usize).min(available_tail);

        // Provider/validation order is preserved; only dedup + truncation reorder
        // nothing. Both regimes guarantee `cap >= 1` when slots are valid.
        let mut published: Vec<ValidatedL2Candidate> = Vec::new();
        for candidate in &result.as_result().replacement_candidates {
            if published.len() == cap {
                break;
            }
            if published.iter().any(|old| old.text == candidate.text) {
                continue;
            }
            if first_page_texts.iter().any(|t| *t == candidate.text) {
                continue;
            }
            published.push(candidate.clone());
        }
        let published_l2_count = published.len();

        // Displaced L1 tail (only when the first page is already full of L1).
        let displaced_l1: Vec<CandidateItem> = if l1_count >= page_capacity {
            l1[page_capacity - published_l2_count..page_capacity].to_vec()
        } else {
            Vec::new()
        };

        // Highlight protection: a highlight sitting on a displaced L1 slot or on
        // an L2 candidate that would be re-appended drops the whole batch.
        let affected = match &highlight {
            L2OverlayHighlight::None => false,
            L2OverlayHighlight::L1(id) => displaced_l1.iter().any(|c| c.id() == *id),
            L2OverlayHighlight::L2(candidate) => published.iter().any(|c| c == candidate),
        };
        if affected {
            return Err(L2OverlayError::HighlightAffected);
        }

        let l1_prefix: Vec<CandidateItem> = if l1_count < page_capacity {
            l1.to_vec()
        } else {
            l1[..page_capacity - published_l2_count].to_vec()
        };
        let append_index = l1_prefix.len();

        // Associations stay separate and bounded; `validate_locally` already
        // dropped them when there was no context.
        let associations: Vec<L2OverlayAssociation> = result
            .associations()
            .iter()
            .take(ASSOCIATION_MAX_ITEMS)
            .cloned()
            .map(L2OverlayAssociation::from_validated)
            .collect();

        Ok(Self {
            anchor,
            l1_prefix,
            l2_candidates: published
                .into_iter()
                .map(L2OverlayCandidate::from_validated)
                .collect(),
            associations,
            append_index,
            displaced_l1,
        })
    }

    #[must_use]
    pub fn anchor(&self) -> &L2OverlayAnchor {
        &self.anchor
    }

    /// First-page L1 items in unchanged original order (the prefix kept visible).
    #[must_use]
    pub fn l1_prefix(&self) -> &[CandidateItem] {
        &self.l1_prefix
    }

    #[must_use]
    pub fn l2_candidates(&self) -> &[L2OverlayCandidate] {
        &self.l2_candidates
    }

    #[must_use]
    pub fn associations(&self) -> &[L2OverlayAssociation] {
        &self.associations
    }

    /// Index into the first page where the L2 tail begins (`== l1_prefix.len()`).
    #[must_use]
    pub const fn append_index(&self) -> usize {
        self.append_index
    }

    /// L1 candidates displaced to page 1+, in original order (regime B only).
    #[must_use]
    pub fn displaced_l1(&self) -> &[CandidateItem] {
        &self.displaced_l1
    }

    #[must_use]
    pub fn published_l2_count(&self) -> usize {
        self.l2_candidates.len()
    }

    /// Total items on the visible first page: L1 prefix followed by the L2 tail.
    #[must_use]
    pub fn first_page_len(&self) -> usize {
        self.l1_prefix.len() + self.l2_candidates.len()
    }

    #[must_use]
    pub fn has_l2(&self) -> bool {
        !self.l2_candidates.is_empty()
    }

    #[must_use]
    pub fn has_associations(&self) -> bool {
        !self.associations.is_empty()
    }

    /// Validated candidates + registration stamp for the host/FFI to pass to
    /// `Engine::register_l2_candidates`. The overlay mints no tokens; publication
    /// remains `Engine::publish_l2_candidates`.
    pub fn registration_input(&self) -> (Vec<ValidatedL2Candidate>, L2RegistrationStamp) {
        (
            self.l2_candidates
                .iter()
                .map(|c| c.candidate().clone())
                .collect(),
            self.anchor.stamp().registration_stamp(),
        )
    }
}
