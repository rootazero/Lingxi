//! Active preference facts share the versioned learning header and atomic write policy.
use engine::{constants::MAX_SELECTION_THRESHOLD, syllable, syllable_id};

use crate::constants::{MAX_SELECTION_SYLLABLES, MAX_SELECTION_TEXT_BYTES};
use crate::preferences::{PreferenceRole, PreferenceRow};

pub fn parse(line: &str) -> Option<PreferenceRow> {
    let mut columns = line.split('\t');
    let syllables = columns
        .next()?
        .split(' ')
        .map(syllable_id)
        .collect::<Option<Vec<_>>>()?;
    let text = columns.next()?.to_string();
    let role = match columns.next()? {
        "P" => PreferenceRole::Established,
        "V" => PreferenceRole::Pending,
        _ => return None,
    };
    let row = PreferenceRow {
        syllables,
        text,
        role,
        count: columns.next()?.parse().ok()?,
        round_tick: columns.next()?.parse().ok()?,
        established_tick: columns.next()?.parse().ok()?,
        last_explicit_tick: columns.next()?.parse().ok()?,
    };
    (columns.next().is_none() && valid(&row)).then_some(row)
}

pub fn line(row: &PreferenceRow) -> Option<String> {
    if !valid(row) {
        return None;
    }
    let names = row
        .syllables
        .iter()
        .map(|&id| syllable(id))
        .collect::<Option<Vec<_>>>()?;
    let role = match row.role {
        PreferenceRole::Established => "P",
        PreferenceRole::Pending => "V",
    };
    Some(format!(
        "{}\t{}\t{role}\t{}\t{}\t{}\t{}\n",
        names.join(" "),
        row.text,
        row.count,
        row.round_tick,
        row.established_tick,
        row.last_explicit_tick
    ))
}

fn valid(row: &PreferenceRow) -> bool {
    let target_ok = (1..=MAX_SELECTION_SYLLABLES).contains(&row.syllables.len())
        && row.text.len() <= MAX_SELECTION_TEXT_BYTES
        && row.text.chars().count() == row.syllables.len()
        && row.text.chars().all(format::ai_contract::is_han)
        && row.syllables.iter().all(|&id| syllable(id).is_some());
    target_ok
        && match row.role {
            PreferenceRole::Established => {
                row.count == 0
                    && row.round_tick == 0
                    && row.established_tick <= row.last_explicit_tick
            }
            PreferenceRole::Pending => {
                (1..=MAX_SELECTION_THRESHOLD).contains(&row.count)
                    && row.established_tick == 0
                    && row.round_tick <= row.last_explicit_tick
            }
        }
}
