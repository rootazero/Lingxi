//! Structured provider result delivery.

/// The structured outcome of applying a provider result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Delivery {
    /// Scheduler/voice outcome produced by the delivery.
    pub outcome: crate::voice::VoiceOutcome,
    /// Scheduler effects produced by the delivery (may be empty).
    pub effects: Vec<crate::SchedulerEffect>,
}

impl Delivery {
    /// Constructs a delivery with the given outcome and no effects.
    #[allow(dead_code)]
    pub(crate) fn with_outcome(outcome: crate::voice::VoiceOutcome) -> Self {
        Self {
            outcome,
            effects: Vec::new(),
        }
    }

    /// Constructs a delivery with the given outcome, effects, and original input.
    #[allow(dead_code)]
    pub(crate) fn with(
        outcome: crate::voice::VoiceOutcome,
        effects: Vec<crate::SchedulerEffect>,
    ) -> Self {
        Self { outcome, effects }
    }
}
