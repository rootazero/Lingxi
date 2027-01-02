//! Active preference facts share the versioned learning header and atomic write policy.
use engine::{constants::MAX_SELECTION_THRESHOLD, syllable, syllable_id};

use crate::preferences::{PreferenceRole, PreferenceRow, valid_target};

pub fn parse(line: &str) -> Option<PreferenceRow> {
    let row = parse_current(line)?;
    v1_role(row.role).then_some(row)
}

fn v1_role(role: PreferenceRole) -> bool {
    matches!(role, PreferenceRole::Established | PreferenceRole::Pending)
}

pub(super) fn parse_current(line: &str) -> Option<PreferenceRow> {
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
        "H" => PreferenceRole::History,
        "O" => PreferenceRole::Overflow,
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
    if !v1_role(row.role) {
        return None;
    }
    line_current(row)
}

pub(super) fn line_current(row: &PreferenceRow) -> Option<String> {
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
        PreferenceRole::History => "H",
        PreferenceRole::Overflow => "O",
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
    valid_target(&row.syllables, &row.text)
        && match row.role {
            PreferenceRole::Established | PreferenceRole::History => {
                row.count == 0
                    && row.round_tick == 0
                    && row.established_tick <= row.last_explicit_tick
            }
            PreferenceRole::Pending | PreferenceRole::Overflow => {
                (1..=MAX_SELECTION_THRESHOLD).contains(&row.count)
                    && row.established_tick == 0
                    && row.round_tick <= row.last_explicit_tick
            }
        }
}
