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
//! Layout model (current product contract): `L1[0..n)` is the complete base
//! sequence and is always kept in full, in original order. L2 candidates are
//! strictly appended after the last L1 item — never displacing, never evicting,
//! and never interleaving with L1. `displaced_l1` is therefore always empty.
//!
//! The tail cap is the configured replacement-slot count (1 or 2), independent of
//! `page_capacity`; page geometry is validated but does not truncate L1. The
//! overlay never publishes associations: association types remain only for wire
//! compatibility, and `associations()` is always empty.

use crate::candidate::{CandidateItem, CandidateSnapshot};
use crate::constants::MAX_CANDIDATE_ITEMS;
use crate::l2_contract::{L2RequestStamp, LocallyValidatedL2Result, ValidatedAssociation};
use crate::types::CandidateId;
use format::L2RegistrationStamp;
use format::ai_contract::{ByteSpan, CandidateSource, Digest, ProofKind, ValidatedL2Candidate};
use thiserror::Error;

/// 首屏几何：校验门限的页容、**显式上报的 L1 首行条数**（去重范围），以及当前页序号。
///
/// `window_limit`/展示窗宽都不等于 UI 首行，因此首行条数必须由调用方显式给出；
/// 将来宿主可用 `firstRowCount` 上报真实值。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct L2OverlayWindow {
    pub page_capacity: usize,
    pub first_row_count: usize,
    pub page_index: usize,
}

/// Replacement-slot bound: only 1 or 2 tail slots are permitted; the default is 2.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct L2OverlayConfig {
    replacement_slots: u8,
}

impl L2OverlayConfig {
    pub const MIN_SLOTS: u8 = 1;
    pub const MAX_SLOTS: u8 = 6;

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
        Self {
            replacement_slots: 2,
        }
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
    #[error("replacement slots {0} outside 1..=6")]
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
    ///
    /// `page_capacity` is a **validation gate only**: it must lie in
    /// `1..=MAX_CANDIDATE_ITEMS`, and nothing else. Under the append-only
    /// contract it never truncates L1 and never caps the L2 tail, so page 0
    /// holds `l1_prefix.len() + published_l2_count()` items — which may exceed
    /// `page_capacity` by up to the configured slot count. No caller may treat
    /// [`L2Overlay::first_page_len`] as a capacity or a truncation bound.
    pub fn install(
        snapshot: &CandidateSnapshot,
        result: &LocallyValidatedL2Result,
        anchor: L2OverlayAnchor,
        page_capacity: usize,
        current_page_index: usize,
        highlight: L2OverlayHighlight,
        config: L2OverlayConfig,
    ) -> Result<Self, L2OverlayError> {
        // 兼容简写：整页候选视为“当前首行”。生产入口（FFI）必须显式传首行条数，
        // 因为展示窗宽不等于 UI 首行。
        Self::install_with_first_row(
            snapshot,
            result,
            anchor,
            L2OverlayWindow {
                page_capacity,
                first_row_count: page_capacity,
                page_index: current_page_index,
            },
            highlight,
            config,
        )
    }

    /// 同 [`Self::install`]，但去重范围改为**显式首行** `first_row_count`（L1 前 N 个候选）。
    ///
    /// L1 完整 baseline 不截断；只有首行内同文词不再作为 L2 补充，首行之外的 L1 词允许
    /// 在后页由 L2 补充（不是全表去重）。
    pub fn install_with_first_row(
        snapshot: &CandidateSnapshot,
        result: &LocallyValidatedL2Result,
        anchor: L2OverlayAnchor,
        window: L2OverlayWindow,
        highlight: L2OverlayHighlight,
        config: L2OverlayConfig,
    ) -> Result<Self, L2OverlayError> {
        let L2OverlayWindow {
            page_capacity,
            first_row_count,
            page_index: current_page_index,
        } = window;
        let stamp = anchor.stamp().clone();
        stamp
            .validate()
            .map_err(|_| L2OverlayError::AnchorMismatch)?;

        if current_page_index != 0 {
            return Err(L2OverlayError::NotFirstPage);
        }
        if page_capacity == 0
            || page_capacity > MAX_CANDIDATE_ITEMS
            || (first_row_count == 0 && !snapshot.candidates().is_empty())
        {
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

        // 去重只限当前 L1 首行（显式条数，越界钳到 L1 长度）；不是全表去重。
        let first_row = first_row_count.min(l1.len());
        let l1_texts: Vec<&str> = l1[..first_row].iter().map(|c| c.text()).collect();

        // Append-only tail: the cap is the configured slot count (1 or 2), never
        // bounded by page capacity and never displacing L1.
        let cap = config.replacement_slots() as usize;

        let published =
            select_supplements(&result.as_result().replacement_candidates, &l1_texts, cap);

        // L1 is never displaced or evicted under the current product contract.
        let displaced_l1: Vec<CandidateItem> = Vec::new();

        // Highlight protection: re-appending an L2 candidate that is currently
        // highlighted would move its identity, so the whole batch fails closed.
        // L1 can never be affected because nothing is displaced.
        let affected = match &highlight {
            L2OverlayHighlight::None | L2OverlayHighlight::L1(_) => false,
            L2OverlayHighlight::L2(candidate) => published.iter().any(|c| c == candidate),
        };
        if affected {
            return Err(L2OverlayError::HighlightAffected);
        }

        // Full L1, original order; L2 simply follows it.
        let l1_prefix: Vec<CandidateItem> = l1.to_vec();
        let append_index = l1_prefix.len();

        // Structural invariants of the append-only projection. These are
        // asserted, never repaired by truncation: page 0 carries the complete L1
        // base (already bounded by `CandidateSnapshot::new`'s
        // `MAX_CANDIDATE_ITEMS` check) plus at most `cap` appended L2 items, so
        // `first_page_len()` is bounded by `MAX_CANDIDATE_ITEMS +
        // L2OverlayConfig::MAX_SLOTS` and may exceed `page_capacity`.
        debug_assert!(l1_prefix.len() <= MAX_CANDIDATE_ITEMS);
        debug_assert_eq!(append_index, l1_prefix.len());
        debug_assert!(published.len() <= cap);
        debug_assert!(published.len() <= L2OverlayConfig::MAX_SLOTS as usize);
        debug_assert!(displaced_l1.is_empty());

        // Associations are not part of the publication path anymore. Types stay
        // for wire compatibility only, so `associations()` is always empty.
        let associations: Vec<L2OverlayAssociation> = Vec::new();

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

    /// The complete L1 base in unchanged original order. Despite the `prefix`
    /// name (kept for wire compatibility with the `l1_prefix` overlay field) this
    /// is never truncated: it always holds every snapshot candidate.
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

    /// Index into the first page where the L2 tail begins
    /// (`== l1_prefix.len()` and `== first_page_len() - published_l2_count()`).
    #[must_use]
    pub const fn append_index(&self) -> usize {
        self.append_index
    }

    /// L1 candidates displaced to page 1+, in original order.
    ///
    /// Always empty under the current append-only contract (nothing is ever
    /// displaced or evicted); the accessor and its wire field are retained for
    /// compatibility, and a non-empty value would indicate a contract break.
    #[must_use]
    pub fn displaced_l1(&self) -> &[CandidateItem] {
        &self.displaced_l1
    }

    #[must_use]
    pub fn published_l2_count(&self) -> usize {
        self.l2_candidates.len()
    }

    /// Total items on page 0: the complete L1 base followed by the L2 tail.
    ///
    /// This is **not** a capacity and **not** a truncation bound. Because L1 is
    /// never truncated, it can exceed the `page_capacity` passed to
    /// [`L2Overlay::install`] by up to the configured slot count; its range is
    /// `0..=MAX_CANDIDATE_ITEMS + L2OverlayConfig::MAX_SLOTS`. Callers must
    /// paginate/scroll, never slice by capacity, when rendering page 0.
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

fn select_supplements(
    candidates: &[ValidatedL2Candidate],
    l1_texts: &[&str],
    cap: usize,
) -> Vec<ValidatedL2Candidate> {
    let eligible: Vec<_> = candidates
        .iter()
        .filter(|candidate| !l1_texts.contains(&candidate.text.as_str()))
        .collect();
    let recognition = eligible
        .iter()
        .copied()
        .find(|candidate| candidate.proof_kind == ProofKind::Exact);
    let completion = eligible
        .iter()
        .copied()
        .find(|candidate| candidate.proof_kind == ProofKind::ExpressionCompletion);
    // Reserve one slot for each useful category before considering alternatives.
    let mut selected: Vec<ValidatedL2Candidate> = Vec::new();
    for candidate in recognition.into_iter().chain(completion).chain(eligible) {
        if selected.len() == cap {
            break;
        }
        if selected.iter().any(|old| old.text == candidate.text) {
            continue;
        }
        selected.push(candidate.clone());
    }
    selected
}
