#![allow(clippy::unwrap_used, clippy::expect_used)]

//! Integration tests for the voice transcript module.
//!
//! Integration tests cannot access `pub(crate)` items; full L1 assertions for
//! prefix rules are covered in `tests/voice_session.rs` via `apply_voice`.
//! This file confirms the relevant types are available and serves as a
//! registration point for future integration-level checks.

use lingxi_ai::{DropReason, VoiceRejection};

#[test]
fn committed_regression_and_hypothesis_diverged_are_distinct_error_types() {
    // VoiceRejection and DropReason are distinct types, each containing the
    // corresponding variant used by the transcript module.
    let _rejection: VoiceRejection = VoiceRejection::CommittedRegression;
    let _drop: DropReason = DropReason::HypothesisDiverged;
}
