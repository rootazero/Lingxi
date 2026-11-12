//! Structured provider result delivery.

/// The structured outcome of a delivery, split by channel.
///
/// Voice results and candidate results are distinct channels; a candidate
/// delivery is never represented as a [`VoiceOutcome`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeliveryOutcome {
    Translation(crate::TranslationDeliveryOutcome),
    /// A result applied on the voice channel.
    Voice(crate::voice::VoiceOutcome),
    /// A result applied on the candidate channel.
    Candidate(CandidateDeliveryOutcome),
    /// A result applied on the correction channel.
    Correction(CorrectionDeliveryOutcome),
}

/// The structured outcome of a candidate-channel delivery.
///
/// Candidate outcomes never flow into the voice channel, `VoiceFrame`, or
/// `VoiceStats`; they are reported exclusively through this enum.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CandidateDeliveryOutcome {
    /// A matching snapshot was reordered successfully.
    Applied,
    /// The provider result belonged to a stale identity and was dropped.
    Stale(crate::voice::DropReason),
    /// The provider reported a non-timeout failure.
    ProviderFailed,
    /// The provider did not answer within its deadline.
    ProviderTimedOut,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CorrectionDeliveryOutcome {
    Applied,
    Stale(crate::voice::DropReason),
    ProviderFailed,
    ProviderTimedOut,
}

/// The structured outcome of applying a provider result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Delivery {
    /// Scheduler/voice outcome produced by the delivery.
    pub outcome: DeliveryOutcome,
    /// Scheduler effects produced by the delivery (may be empty).
    pub effects: Vec<crate::SchedulerEffect>,
}

impl Delivery {
    /// Constructs a voice delivery with the given outcome and no effects.
    #[allow(dead_code)]
    pub(crate) fn with_outcome(outcome: crate::voice::VoiceOutcome) -> Self {
        Self {
            outcome: DeliveryOutcome::Voice(outcome),
            effects: Vec::new(),
        }
    }

    /// Constructs a voice delivery with the given outcome and effects.
    #[allow(dead_code)]
    pub(crate) fn with(
        outcome: crate::voice::VoiceOutcome,
        effects: Vec<crate::SchedulerEffect>,
    ) -> Self {
        Self {
            outcome: DeliveryOutcome::Voice(outcome),
            effects,
        }
    }

    /// Constructs a correction delivery with the given outcome and effects.
    pub(crate) fn correction(
        outcome: CorrectionDeliveryOutcome,
        effects: Vec<crate::SchedulerEffect>,
    ) -> Self {
        Self {
            outcome: DeliveryOutcome::Correction(outcome),
            effects,
        }
    }

    /// Constructs a candidate delivery with the given outcome and effects.
    pub(crate) fn candidate(
        outcome: CandidateDeliveryOutcome,
        effects: Vec<crate::SchedulerEffect>,
    ) -> Self {
        Self {
            outcome: DeliveryOutcome::Candidate(outcome),
            effects,
        }
    }
}
