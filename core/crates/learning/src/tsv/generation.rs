//! Complete dated snapshots: publish the manifest only after all immutable tables exist.
pub use super::LoadRow;
use super::load_report::{LoadBlockReason, LoadReport};
use super::validation::{context_word_ok, word_ok};
use super::write::write_atomic;
use super::{
    COUNTS_FILE, DatedCountRow, DatedExpressionRow, DatedNgramRow, EXPRESSIONS_FILE, NGRAM_FILE,
    PREFERENCES_FILE, Rows, STATISTICS_CLEAR_FILE, WORDS_FILE, WordRow,
};
use engine::{LearnError, syllable_id};
use std::io::{self, BufRead, BufReader, ErrorKind, Read};
use std::path::Path;

pub const CURRENT_MANIFEST: &str = "learning-current";
const GENERATION_PREFIX: &str = "learning-generation-";
const STAGING_PREFIX: &str = ".learning-staging-";
const WUBI86_FILE: &str = "wubi86.tsv";
const FILES: [&str; 5] = [
    COUNTS_FILE,
    WORDS_FILE,
    NGRAM_FILE,
    EXPRESSIONS_FILE,
    PREFERENCES_FILE,
];

const CURRENT_VERSION: &str = "v3";
const LEGACY_EXPIRY_DAYS: u32 = 30;

struct Manifest {
    version: &'static str,
    generation: u64,
    tick: u32,
    day: Option<u32>,
    lengths: [u64; 5],
    wubi86_length: Option<u64>,
}

/// A present but unreadable manifest never falls back to the legacy root files.
pub fn load_into(dir: &Path, mut accept: impl FnMut(LoadRow) -> bool) -> LoadReport {
    let path = dir.join(CURRENT_MANIFEST);
    let mut report = LoadReport::default();
    match path.symlink_metadata() {
        Err(err) if matches!(err.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => {
            return super::read::load_into(dir, accept);
        }
        Err(err) => {
            report.block(
                CURRENT_MANIFEST,
                LoadBlockReason::Read(err.kind()),
                err.to_string(),
            );
            return report;
        }
        Ok(_) => {}
    }
    let manifest = match std::fs::read_to_string(&path) {
        Ok(content) => match parse_manifest(&content) {
            Some(manifest) => manifest,
            None => {
                report.block(
                    CURRENT_MANIFEST,
                    LoadBlockReason::UnsupportedVersion("learning manifest".into()),
                    "invalid or truncated current manifest".into(),
                );
                return report;
            }
        },
        Err(err) => {
            report.block(
                CURRENT_MANIFEST,
                LoadBlockReason::Read(err.kind()),
                err.to_string(),
            );
            return report;
        }
    };
    report.statistics_clear_pending = match dir.join(STATISTICS_CLEAR_FILE).try_exists() {
        Ok(pending) => pending,
        Err(err) => {
            report.block(
                STATISTICS_CLEAR_FILE,
                LoadBlockReason::Read(err.kind()),
                err.to_string(),
            );
            return report;
        }
    };
    let generation_dir = dir.join(format!("{GENERATION_PREFIX}{}", manifest.generation));
    let expected = header(
        manifest.version,
        manifest.tick,
        manifest.day,
        manifest.generation,
    );
    let mut readers = Vec::with_capacity(FILES.len() + 1);
    // Validate every table before admitting any row from the generation.
    let tables = FILES
        .into_iter()
        .zip(manifest.lengths)
        .chain(manifest.wubi86_length.map(|length| (WUBI86_FILE, length)));
    for (name, length) in tables {
        let opened = (|| -> io::Result<_> {
            let file = std::fs::File::open(generation_dir.join(name))?;
            if file.metadata()?.len() != length {
                return Err(io::Error::new(
                    ErrorKind::InvalidData,
                    "truncated learning table",
                ));
            }
            let mut reader = BufReader::new(file);
            let mut first = String::new();
            reader.read_line(&mut first)?;
            if first != expected {
                return Err(io::Error::new(
                    ErrorKind::InvalidData,
                    "learning table metadata mismatch",
                ));
            }
            let mut body = Vec::new();
            if name == WUBI86_FILE {
                reader
                    .take(crate::wubi::MAX_FILE_BYTES + 1)
                    .read_to_end(&mut body)?;
                if body.len() as u64 > crate::wubi::MAX_FILE_BYTES
                    || std::str::from_utf8(&body).is_err()
                {
                    return Err(io::Error::new(
                        ErrorKind::InvalidData,
                        "invalid Wubi table body",
                    ));
                }
                Ok(Box::new(io::Cursor::new(body)) as Box<dyn BufRead>)
            } else {
                Ok(Box::new(reader) as Box<dyn BufRead>)
            }
        })();
        match opened {
            Ok(reader) => readers.push((name, reader)),
            Err(err) => report.block(name, LoadBlockReason::Read(err.kind()), err.to_string()),
        }
    }
    if !report.blocked_files.is_empty() {
        return report;
    }
    accept(LoadRow::Tick(manifest.tick));
    if let Some(day) = manifest.day {
        accept(LoadRow::Day(day));
    }
    for (name, reader) in readers {
        if report.statistics_clear_pending
            && matches!(
                name,
                COUNTS_FILE | NGRAM_FILE | PREFERENCES_FILE | WUBI86_FILE
            )
        {
            continue;
        }
        for line in reader.lines() {
            let line = match line {
                Ok(line) => line,
                Err(err) => {
                    report.block(name, LoadBlockReason::Read(err.kind()), err.to_string());
                    break;
                }
            };
            if line.is_empty() {
                continue;
            }
            let row = match name {
                WORDS_FILE => parse_word(&line).map(LoadRow::Word),
                COUNTS_FILE => parse_count(&line).map(LoadRow::DatedCount),
                NGRAM_FILE => parse_ngram(&line).map(LoadRow::DatedNgram),
                EXPRESSIONS_FILE => parse_expression(&line).map(|mut row| {
                    if report.statistics_clear_pending {
                        row.expression.uses = 0;
                        row.expression.last_tick = 0;
                        row.mass = 0.0;
                    }
                    LoadRow::DatedExpression(row)
                }),
                PREFERENCES_FILE => match parse_preference(&line, &manifest) {
                    Some((_, true)) => continue,
                    Some((row, false)) => Some(LoadRow::Preference(row)),
                    None => None,
                },
                WUBI86_FILE => crate::wubi::parse(&line).map(LoadRow::Wubi86),
                _ => None,
            };
            if let Some(row) = row {
                if !accept(row) {
                    report.dropped_entries = report.dropped_entries.saturating_add(1);
                }
            } else {
                report.skipped_lines = report.skipped_lines.saturating_add(1);
            }
        }
    }
    report
}

/// Root v1 files remain untouched; failed publication leaves the previous manifest intact.
pub fn persist(dir: &Path, rows: &Rows) -> Result<u32, LearnError> {
    std::fs::create_dir_all(dir).map_err(|source| failure(dir, source))?;
    let previous = std::fs::read_to_string(dir.join(CURRENT_MANIFEST))
        .ok()
        .and_then(|content| parse_manifest(&content))
        .map(|manifest| manifest.generation);
    let generation = next_generation(dir).map_err(|source| failure(dir, source))?;
    let staging = dir.join(format!("{STAGING_PREFIX}{generation}"));
    let destination = dir.join(format!("{GENERATION_PREFIX}{generation}"));
    std::fs::create_dir(&staging).map_err(|source| failure(&staging, source))?;
    let (files, mut dropped) = render(rows, generation);
    let mut wubi86 = header(CURRENT_VERSION, rows.tick, rows.day, generation);
    let header_len = wubi86.len();
    for (index, row) in rows.wubi86.iter().enumerate() {
        if index >= crate::wubi::MAX_ENTRIES || !crate::wubi::valid_row(row) {
            dropped = dropped.saturating_add(1);
            continue;
        }
        use std::fmt::Write as _;
        let _ = writeln!(wubi86, "{}\t{}\t{}", row.code, row.text, row.count);
    }
    let files = FILES
        .into_iter()
        .zip(files.iter())
        .chain((wubi86.len() > header_len).then_some((WUBI86_FILE, &wubi86)));
    for (name, content) in files.clone() {
        write_atomic(&staging, name, content)?;
    }
    std::fs::rename(&staging, &destination).map_err(|source| failure(&destination, source))?;
    let mut manifest = format!(
        "# learning current {CURRENT_VERSION}\ngeneration={generation}\ntick={}\nday={}\n",
        rows.tick,
        day_text(rows.day)
    );
    for (name, content) in files {
        manifest.push_str(&format!("{name}={}\n", content.len()));
    }
    write_atomic(dir, CURRENT_MANIFEST, &manifest)?;
    retire_generations(dir, generation, previous);
    Ok(dropped)
}

fn retire_generations(dir: &Path, current: u64, previous: Option<u64>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.filter_map(Result::ok) {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        let suffix = name
            .strip_prefix(GENERATION_PREFIX)
            .map(|suffix| (suffix, false))
            .or_else(|| {
                name.strip_prefix(STAGING_PREFIX)
                    .map(|suffix| (suffix, true))
            });
        let Some((suffix, staging)) = suffix else {
            continue;
        };
        let Ok(number) = suffix.parse::<u64>() else {
            continue;
        };
        if number == 0 || number >= current || (!staging && Some(number) == previous) {
            continue;
        }
        if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            continue;
        }
        // Publication already succeeded. Open readers retain their file handles;
        // a cleanup refusal must not turn a durable save into a reported failure.
        let _ = std::fs::remove_dir_all(entry.path());
    }
}

fn failure(path: &Path, source: io::Error) -> LearnError {
    LearnError::Persist {
        file: path.display().to_string(),
        source,
    }
}

fn next_generation(dir: &Path) -> io::Result<u64> {
    let mut maximum = 0;
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if let Some(suffix) = name
            .strip_prefix(GENERATION_PREFIX)
            .or_else(|| name.strip_prefix(STAGING_PREFIX))
            && let Ok(number) = suffix.parse::<u64>()
        {
            maximum = maximum.max(number);
        }
    }
    maximum
        .checked_add(1)
        .ok_or_else(|| io::Error::new(ErrorKind::InvalidData, "learning generation overflow"))
}

fn parse_manifest(content: &str) -> Option<Manifest> {
    let mut lines = content.lines();
    let version = match lines.next()?.strip_prefix("# learning current ")? {
        "v2" => "v2",
        CURRENT_VERSION => CURRENT_VERSION,
        _ => return None,
    };
    let generation = lines
        .next()?
        .strip_prefix("generation=")?
        .parse::<u64>()
        .ok()?;
    if generation == 0 {
        return None;
    }
    let tick = lines.next()?.strip_prefix("tick=")?.parse().ok()?;
    let day = parse_day(lines.next()?.strip_prefix("day=")?)?;
    let lengths = FILES
        .into_iter()
        .map(|name| {
            let (key, value) = lines.next()?.split_once('=')?;
            (key == name).then_some(())?;
            value.parse::<u64>().ok()
        })
        .collect::<Option<Vec<_>>>()?
        .try_into()
        .ok()?;
    let wubi86_length = match lines.next() {
        None => None,
        Some(line) => {
            let (key, value) = line.split_once('=')?;
            let length = value.parse::<u64>().ok()?;
            if key != WUBI86_FILE || length > crate::wubi::MAX_FILE_BYTES {
                return None;
            }
            Some(length)
        }
    };
    if lines.next().is_some() {
        return None;
    }
    Some(Manifest {
        version,
        generation,
        tick,
        day,
        lengths,
        wubi86_length,
    })
}

fn day_text(day: Option<u32>) -> String {
    day.map_or_else(|| "-".into(), |day| day.to_string())
}
fn parse_day(value: &str) -> Option<Option<u32>> {
    if value == "-" {
        Some(None)
    } else {
        Some(Some(value.parse().ok()?))
    }
}
fn header(version: &str, tick: u32, day: Option<u32>, generation: u64) -> String {
    format!(
        "# learning {version} tick={tick} day={} generation={generation}\n",
        day_text(day)
    )
}

fn render(rows: &Rows, generation: u64) -> ([String; 5], u32) {
    let mut files =
        std::array::from_fn(|_| header(CURRENT_VERSION, rows.tick, rows.day, generation));
    let mut dropped = 0u32;
    for row in &rows.words {
        if let Some(line) = super::write::word_line(&row.syllables, &row.text, row.tick) {
            files[1].push_str(&line);
        } else {
            dropped = dropped.saturating_add(1);
        }
    }
    for row in &rows.dated_counts {
        if word_ok(&row.text) && row.mass.is_finite() && row.mass >= 0.0 {
            files[0].push_str(&format!(
                "{}\t{:.17}\t{}\t{}\n",
                row.text,
                row.mass,
                day_text(row.day),
                row.last_tick
            ));
        } else {
            dropped = dropped.saturating_add(1);
        }
    }
    for row in &rows.dated_ngrams {
        if valid_ngram(row) {
            files[2].push_str(&format!(
                "{}\t{}\t{}\t{:.17}\t{}\n",
                row.context.join(" "),
                row.word,
                row.count,
                row.mass,
                day_text(row.day)
            ));
        } else {
            dropped = dropped.saturating_add(1);
        }
    }
    for row in &rows.dated_expressions {
        if let Some(line) = super::expressions::line(&row.expression)
            && row.mass.is_finite()
            && row.mass >= 0.0
        {
            files[3].push_str(&format!(
                "{}\t{:.17}\t{}\n",
                line.trim_end_matches('\n'),
                row.mass,
                day_text(row.day)
            ));
        } else {
            dropped = dropped.saturating_add(1);
        }
    }
    for row in &rows.preferences {
        if let Some(line) = super::preferences::line_current(row) {
            files[4].push_str(&line);
        } else {
            dropped = dropped.saturating_add(1);
        }
    }
    (files, dropped)
}

fn parse_word(line: &str) -> Option<WordRow> {
    let mut fields = line.split('\t');
    let syllables = fields
        .next()?
        .split(' ')
        .map(syllable_id)
        .collect::<Option<Vec<_>>>()?;
    let text = fields.next()?.to_string();
    let tick = fields.next()?.parse().ok()?;
    if fields.next().is_some() || super::write::word_line(&syllables, &text, tick).is_none() {
        return None;
    }
    Some(WordRow {
        syllables,
        text,
        tick,
    })
}
fn parse_count(line: &str) -> Option<DatedCountRow> {
    let mut fields = line.split('\t');
    let text = fields.next()?.to_string();
    let mass: f64 = fields.next()?.parse().ok()?;
    let day = parse_day(fields.next()?)?;
    let last_tick = fields.next()?.parse().ok()?;
    (fields.next().is_none() && word_ok(&text) && mass.is_finite() && mass >= 0.0).then_some(
        DatedCountRow {
            text,
            mass,
            day,
            last_tick,
        },
    )
}
fn valid_ngram(row: &DatedNgramRow) -> bool {
    (1..=2).contains(&row.context.len())
        && row
            .context
            .iter()
            .enumerate()
            .all(|(i, word)| context_word_ok(word, i))
        && word_ok(&row.word)
        && row.count > 0
        && row.mass.is_finite()
        && row.mass >= 0.0
}
fn parse_ngram(line: &str) -> Option<DatedNgramRow> {
    let mut fields = line.split('\t');
    let row = DatedNgramRow {
        context: fields.next()?.split(' ').map(str::to_string).collect(),
        word: fields.next()?.to_string(),
        count: fields.next()?.parse().ok()?,
        mass: fields.next()?.parse().ok()?,
        day: parse_day(fields.next()?)?,
    };
    (fields.next().is_none() && valid_ngram(&row)).then_some(row)
}
fn parse_expression(line: &str) -> Option<DatedExpressionRow> {
    let (base, day) = line.rsplit_once('\t')?;
    let (base, mass) = base.rsplit_once('\t')?;
    let mass: f64 = mass.parse().ok()?;
    (mass.is_finite() && mass >= 0.0).then_some(())?;
    Some(DatedExpressionRow {
        expression: super::expressions::parse(base)?,
        mass,
        day: parse_day(day)?,
    })
}
/// Only a v2 snapshot can prove a P had already expired. Never use the upgrade date.
fn parse_preference(
    line: &str,
    manifest: &Manifest,
) -> Option<(crate::preferences::PreferenceRow, bool)> {
    let (row, expired) = if manifest.version == "v2" {
        let (base, day) = line.rsplit_once('\t')?;
        let row = super::preferences::parse(base)?;
        let expired = manifest
            .day
            .zip(parse_day(day)?)
            .is_some_and(|(snapshot, last)| {
                row.role == crate::preferences::PreferenceRole::Established
                    && snapshot.saturating_sub(last) >= LEGACY_EXPIRY_DAYS
            });
        (row, expired)
    } else {
        (super::preferences::parse_current(line)?, false)
    };
    (row.last_explicit_tick <= manifest.tick).then_some((row, expired))
}
