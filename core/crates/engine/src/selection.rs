//! Active choice evidence is independent of dictionary ownership and passive acceptance.
use crate::constants::{DEFAULT_SELECTION_THRESHOLD, MAX_SELECTION_THRESHOLD};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SelectionIntent {
    #[default]
    Passive,
    Explicit,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SelectionThreshold(u8);

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
#[error("selection threshold must be in 1..=4")]
pub struct InvalidSelectionThreshold;

impl Default for SelectionThreshold {
    fn default() -> Self {
        Self(DEFAULT_SELECTION_THRESHOLD)
    }
}

impl TryFrom<u32> for SelectionThreshold {
    type Error = InvalidSelectionThreshold;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        if (1..=u32::from(MAX_SELECTION_THRESHOLD)).contains(&value) {
            Ok(Self(value as u8))
        } else {
            Err(InvalidSelectionThreshold)
        }
    }
}

impl SelectionThreshold {
    pub fn get(self) -> u8 {
        self.0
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
            SelectionIntent::Explicit => Some(Self {
                target,
                context,
                threshold,
            }),
        }
    }
}

/// Only the bounded exact paths and currently selectable targets compete.
/// Ineligible stored targets still advance the round, so old votes cannot resurrect.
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
        .max_by(|a, b| {
            a.established_tick
                .cmp(&b.established_tick)
                .then_with(|| b.target.cmp(&a.target))
        })
        .cloned();
    SelectionContext {
        readings,
        winner,
        round_tick,
    }
}
