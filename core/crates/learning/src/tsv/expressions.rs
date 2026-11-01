//! Versioned expression rows share the learning header and atomic-file safety policy.
use engine::{PersonalExpression, syllable, syllable_id};

pub fn parse(line: &str) -> Option<PersonalExpression> {
    let mut columns = line.split('\t');
    let syllables = columns
        .next()?
        .split(' ')
        .map(syllable_id)
        .collect::<Option<Vec<_>>>()?;
    let text = columns.next()?.to_string();
    let uses = columns.next()?.parse().ok()?;
    let last_tick = columns.next()?.parse().ok()?;
    if columns.next().is_some() || !crate::expressions::valid(&text, &syllables) {
        return None;
    }
    Some(PersonalExpression {
        text,
        syllables,
        uses,
        last_tick,
    })
}

pub fn line(row: &PersonalExpression) -> Option<String> {
    if !crate::expressions::valid(&row.text, &row.syllables) {
        return None;
    }
    let names = row
        .syllables
        .iter()
        .map(|&id| syllable(id))
        .collect::<Option<Vec<_>>>()?;
    Some(format!(
        "{}\t{}\t{}\t{}\n",
        names.join(" "),
        row.text,
        row.uses,
        row.last_tick
    ))
}
