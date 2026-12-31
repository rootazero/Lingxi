//! Active choice evidence is independent of dictionary ownership and passive acceptance.
use std::num::NonZeroU8;

use crate::constants::{DEFAULT_SELECTION_THRESHOLD, MAX_SELECTION_THRESHOLD};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SelectionIntent {
    #[default]
    Passive,
    Explicit,
}

/// Explicit picks needed before a candidate becomes the stable first choice.
/// `None` is off: picks cast no votes and stored preferences do not rank.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SelectionThreshold(Option<NonZeroU8>);

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
#[error("selection threshold must be in 0..=4 (0 is off)")]
pub struct InvalidSelectionThreshold;

impl Default for SelectionThreshold {
    fn default() -> Self {
        Self(NonZeroU8::new(DEFAULT_SELECTION_THRESHOLD))
    }
}

impl TryFrom<u32> for SelectionThreshold {
    type Error = InvalidSelectionThreshold;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        if value <= u32::from(MAX_SELECTION_THRESHOLD) {
            Ok(Self(NonZeroU8::new(value as u8)))
        } else {
            Err(InvalidSelectionThreshold)
        }
    }
}

impl SelectionThreshold {
    pub(crate) const ONCE: Self = Self(Some(NonZeroU8::MIN));

    /// Votes needed to establish a preference, or `None` when promotion is off.
    pub fn required_votes(self) -> Option<NonZeroU8> {
        self.0
    }

    /// The configured value; 0 means off.
    pub fn get(self) -> u8 {
        self.0.map_or(0, NonZeroU8::get)
    }

    pub fn is_off(self) -> bool {
        self.0.is_none()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct SelectionTarget {
    pub syllables: Vec<u16>,
    pub text: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelectionPreference {
    pub target: SelectionTarget,
    pub established_tick: u32,
}

impl SelectionPreference {
    /// Most recent promotion first. Equal legacy ticks use the canonical reading and text.
    pub fn compare_rank(&self, other: &Self) -> std::cmp::Ordering {
        other
            .established_tick
            .cmp(&self.established_tick)
            .then_with(|| self.target.cmp(&other.target))
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelectionContext {
    pub readings: Vec<Vec<u16>>,
    pub winner: Option<SelectionPreference>,
    pub round_tick: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ActiveSelection {
    pub target: SelectionTarget,
    pub context: SelectionContext,
    pub threshold: SelectionThreshold,
}

impl ActiveSelection {
    pub fn for_intent(
        intent: SelectionIntent,
        target: SelectionTarget,
        context: SelectionContext,
        threshold: SelectionThreshold,
    ) -> Option<Self> {
        match intent {
            SelectionIntent::Passive => None,
            SelectionIntent::Explicit if threshold.is_off() => None,
            SelectionIntent::Explicit => Some(Self {
                target,
                context,
                threshold,
            }),
        }
    }
}

/// Only the bounded exact paths and currently selectable targets compete.
/// Keep the latest known promotion tick as provenance for pending votes.
pub fn selection_context(
    mut readings: Vec<Vec<u16>>,
    stored: &[SelectionPreference],
    eligible: &[SelectionTarget],
) -> SelectionContext {
    readings.sort();
    readings.dedup();
    let matching: Vec<_> = stored
        .iter()
        .filter(|row| readings.binary_search(&row.target.syllables).is_ok())
        .collect();
    let round_tick = matching
        .iter()
        .map(|row| row.established_tick)
        .max()
        .unwrap_or(0);
    let winner = matching
        .into_iter()
        .filter(|row| eligible.contains(&row.target))
        .min_by(|a, b| a.compare_rank(b))
        .cloned();
    SelectionContext {
        readings,
        winner,
        round_tick,
    }
}
