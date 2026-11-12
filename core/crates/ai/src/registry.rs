//! Bounded RequestRegistry with per-track capacity limits.
//!
//! # Capacity
//!
//! Track B: `MAX_TRACK_B_PENDING` (currently 1)
//! Track C: `MAX_TRACK_C_PENDING` (currently 1)
//!
//! Inserting when full returns `false` without modifying state.

use crate::constants::{MAX_TRACK_B_PENDING, MAX_TRACK_C_PENDING};
use crate::types::{ProviderRequest, RequestId, Track};

/// Stored record for an active provider request.
#[derive(Debug, Clone)]
pub(crate) struct RequestRecord {
    /// The sanitized request as issued to the provider.
    pub(crate) request: ProviderRequest,
    /// The voice session that created this request; `None` for keyboard/clipboard requests.
    pub(crate) session_id: Option<crate::SessionId>,
    /// Pre-sanitization original input; used for Track C fallback only.
    /// Must never appear in logs or ProviderRequest.
    pub(crate) original_input: String,
    /// false = slot reserved but not yet sent to host (privacy switch silently drops, no Cancel).
    #[allow(dead_code)]
    pub(crate) issued: bool,
}

/// Bounded registry of active provider requests.
/// Tracks B and C each have independent capacity limits.
#[derive(Debug, Default)]
pub(crate) struct RequestRegistry {
    records: Vec<RequestRecord>,
    peak: usize,
}

impl RequestRegistry {
    /// Creates an empty registry.
    pub(crate) fn new() -> Self {
        Self {
            records: Vec::new(),
            peak: 0,
        }
    }

    /// Attempts to insert a new record.
    /// Returns `false` without modifying state if the corresponding track is at capacity.
    pub(crate) fn insert(
        &mut self,
        request: ProviderRequest,
        session_id: Option<crate::SessionId>,
        original_input: String,
        issued: bool,
    ) -> bool {
        let translation = matches!(
            request.operation(),
            crate::ProviderOperation::Translation(_)
        );
        let track = request.track();
        let count = self
            .records
            .iter()
            .filter(|r| {
                if translation {
                    matches!(
                        r.request.operation(),
                        crate::ProviderOperation::Translation(_)
                    )
                } else {
                    r.request.track() == track
                        && !matches!(
                            r.request.operation(),
                            crate::ProviderOperation::Translation(_)
                        )
                }
            })
            .count();
        let limit = if translation {
            1
        } else {
            match track {
                Track::B => MAX_TRACK_B_PENDING,
                Track::C => MAX_TRACK_C_PENDING,
            }
        };
        if count >= limit {
            return false;
        }
        self.records.push(RequestRecord {
            request,
            session_id,
            original_input,
            issued,
        });
        true
    }

    /// Returns a reference to the record with the given id, if present.
    pub(crate) fn get(&self, id: RequestId) -> Option<&RequestRecord> {
        self.records.iter().find(|r| r.request.request_id() == id)
    }

    /// Removes and returns the record with the given id, if present.
    pub(crate) fn remove(&mut self, id: RequestId) -> Option<RequestRecord> {
        let idx = self
            .records
            .iter()
            .position(|r| r.request.request_id() == id)?;
        Some(self.records.remove(idx))
    }

    /// Returns the total number of active records across both tracks.
    #[allow(dead_code)]
    pub(crate) fn active_count(&self) -> usize {
        self.records.len()
    }

    /// Returns the historical peak active count (saturating addition).
    #[allow(dead_code)]
    pub(crate) fn peak_active(&self) -> usize {
        self.peak
    }

    /// Updates the historical peak to `max(peak, records.len())`.
    /// Call after every successful [`insert`](Self::insert).
    pub(crate) fn snapshot_peak(&mut self) {
        self.peak = self.peak.max(self.records.len());
    }

    /// Iterates over all records.
    #[allow(dead_code)]
    pub(crate) fn iter(&self) -> impl Iterator<Item = &RequestRecord> {
        self.records.iter()
    }

    /// Removes and returns all records matching the predicate.
    /// Used for batch cancellation during privacy switches.
    #[allow(dead_code)]
    pub(crate) fn drain_where(
        &mut self,
        pred: impl Fn(&RequestRecord) -> bool,
    ) -> Vec<RequestRecord> {
        let mut drained = Vec::new();
        self.records.retain(|r| {
            if pred(r) {
                drained.push(r.clone());
                false
            } else {
                true
            }
        });
        drained
    }
}
