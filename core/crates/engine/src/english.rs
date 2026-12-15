//! Versioned English resource parsing and exact lookup.
//!
//! English words deliberately live outside the Chinese `.lx` container.  This
//! module owns only the immutable resource/index contract; candidate assembly,
//! FFI and learning are left to later phases.
//!
//! # Resource contract: `english-resource-v2`
//!
//! (`\t` below is a literal TAB; the header line itself has none.)
//!
//! ```text
//! # lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories
//! app\tApp\t-\trank-fallback\tesdb,cspell-software-terms\tesdb-70,cspell-software-terms
//! ```
//!
//! * The first line must equal [`ENGLISH_RESOURCE_HEADER`] byte for byte (it contains no
//!   TAB on purpose: a legacy two-column reader skips it instead of reading a bogus word).
//! * Every data line has exactly six TAB-separated columns. Blank lines and lines starting
//!   with `#` are skipped, so a resource may carry trailing comments.
//! * `key` is the already folded lookup key: `^[a-z0-9][a-z0-9'.-]*$` with at least one
//!   letter, at most [`MAX_ENGLISH_WORD_BYTES`] bytes. Keys must be strictly increasing by
//!   byte order and unique. The loader does not fold them itself — a non-canonical resource
//!   is rejected rather than silently repaired.
//! * `display` is the canonical resource spelling: printable ASCII, at most
//!   [`MAX_ENGLISH_WORD_BYTES`] bytes, and equal to `key` after ASCII lower-casing.
//! * `frequency_milli` is either a measured non-negative integer in Zipf milli-units or the
//!   sentinel `-`. `frequency_source` is a single token. `-` pairs *only* with
//!   [`RANK_FALLBACK_SOURCE`], and a measured integer must name some other source. A
//!   rank-fallback line becomes [`EnglishFrequency::RankFallback`]: the index never
//!   fabricates a log-probability for a word that has no measured frequency.
//! * `provenance` and `categories` are sorted, comma-joined, duplicate-free lists of
//!   printable ASCII tokens (dataset ids and upstream categories respectively). They are
//!   validated and then dropped — the index retains only key/display/frequency, and no
//!   scoring path reads them yet. Retaining category ids for rank fallback is a later
//!   scoring concern and deliberately not smuggled in here.
//! * Any violation rejects the whole resource. `open`/`load` are fail-closed: the index is
//!   empty and keeps the error for diagnostics instead of degrading entry by entry.
//!
//! Prefix completions never come from the whole word list: it is a spelling dictionary
//! (SCOWL/ESDB), so key order surfaces `Zouave`/`zouk` for `zou`. A rank-fallback word is a
//! completion only when the sibling CEFR table ([`LEVELS_FILE_NAME`]) lists it, ordered by
//! level, then length. Without that table only measured and approved words complete.

use std::cmp::Ordering;
use std::fs;
use std::path::Path;

use statistics::LevelTable;

/// The magic word of the only resource version accepted by this parser.
pub const ENGLISH_RESOURCE_VERSION: &str = "lingxi-english-resource-v2";
/// Required first line of an English resource (header only, no TAB).
pub const ENGLISH_RESOURCE_HEADER: &str = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories";
/// `frequency_milli` sentinel meaning "no audited frequency source".
pub const RANK_FALLBACK_FREQUENCY: &str = "-";
/// `frequency_source` marker that must accompany [`RANK_FALLBACK_FREQUENCY`].
pub const RANK_FALLBACK_SOURCE: &str = "rank-fallback";

/// A product-approved completion preference for a resource without measured frequency.
///
/// This is not a frequency: it only orders a named rank-fallback word ahead of the other
/// rank-fallback completions of `trigger` (and of longer inputs that extend it). Measured
/// completions still come first, and the word must exist in the loaded resource.
#[derive(Clone, Copy, Debug)]
pub struct FallbackCompletionPreference {
    /// Lowest raw input that activates the preference (lowercase ASCII, at least 2 bytes).
    pub trigger: &'static str,
    /// Canonical resource key preferred for inputs that start with `trigger`.
    pub key: &'static str,
}

/// Approved preferences, in priority order. Each entry needs an explicit product decision;
/// `applic → application` is the example approved in the English completion design.
pub const FALLBACK_COMPLETION_PREFERENCES: &[FallbackCompletionPreference] =
    &[FallbackCompletionPreference {
        trigger: "applic",
        key: "application",
    }];

/// CEFR word list shipped next to the English resource; it gates rank-fallback completions.
pub const LEVELS_FILE_NAME: &str = "levels-en.tsv";

/// Maximum encoded resource size accepted by the loader.
pub const MAX_ENGLISH_FILE_BYTES: usize = 16 * 1024 * 1024;
/// Maximum number of English records in one resource.
pub const MAX_ENGLISH_ENTRIES: usize = 250_000;
/// Maximum byte length of a key, display string or provenance/category token.
pub const MAX_ENGLISH_WORD_BYTES: usize = 128;

const MIN_PRINTABLE_ASCII: u8 = 0x21;
const MAX_PRINTABLE_ASCII: u8 = 0x7e;

/// A failure is retained by a fail-closed index so the host can diagnose a
/// bad resource without losing the rest of the engine.
#[derive(Debug, thiserror::Error)]
pub enum EnglishResourceError {
    #[error("English resource is {actual} bytes, over the {limit}-byte limit")]
    FileTooLarge { actual: usize, limit: usize },
    #[error("English resource is missing the `{expected}` header")]
    MissingHeader { expected: &'static str },
    #[error("English resource is not valid UTF-8")]
    InvalidUtf8,
    #[error(
        "line {line}: expected 6 tab-separated columns \
         (key, display, frequency_milli, frequency_source, provenance, categories)"
    )]
    InvalidColumns { line: usize },
    #[error("line {line}: {field} is empty")]
    EmptyField { line: usize, field: &'static str },
    #[error("line {line}: {field} exceeds {limit} bytes")]
    FieldTooLarge {
        line: usize,
        field: &'static str,
        limit: usize,
    },
    #[error("line {line}: {field} must contain printable ASCII only")]
    InvalidAscii { line: usize, field: &'static str },
    #[error("line {line}: key must match ^[a-z0-9][a-z0-9'.-]*$ and contain a letter")]
    InvalidKey { line: usize },
    #[error("line {line}: display `{display}` does not fold onto key `{key}`")]
    DisplayMismatch {
        line: usize,
        key: String,
        display: String,
    },
    #[error("line {line}: frequency_milli must be a non-negative integer or the `-` sentinel")]
    InvalidFrequency { line: usize },
    #[error(
        "line {line}: frequency_milli `{frequency}` does not pair with frequency_source \
         `{source_token}` (`-` requires `rank-fallback`, a measured value must not use it)"
    )]
    FrequencySourceMismatch {
        line: usize,
        frequency: String,
        source_token: String,
    },
    #[error(
        "line {line}: {field} must be a sorted, comma-separated list of printable ASCII tokens"
    )]
    InvalidTokenList { line: usize, field: &'static str },
    #[error("line {line}: key `{key}` is not sorted after `{previous}`")]
    Unsorted {
        line: usize,
        key: String,
        previous: String,
    },
    #[error("line {line}: duplicate key `{key}`")]
    Duplicate { line: usize, key: String },
    #[error("English resource contains more than {limit} entries")]
    TooManyEntries { limit: usize },
    #[error("failed to read English resource `{path}`: {source}")]
    Io {
        path: String,
        #[source]
        source: std::io::Error,
    },
}

/// Frequency payload as stored in a record.
#[derive(Clone, Copy, Debug)]
enum FrequencyRecord {
    Measured { zipf_milli: u32, base_logp: f32 },
    RankFallback,
}

#[derive(Clone, Copy, Debug)]
struct Record {
    key_start: u32,
    key_len: u16,
    display_start: u32,
    display_len: u16,
    frequency: FrequencyRecord,
}

/// Frequency information for one canonical English resource entry.
///
/// The variants are deliberately distinct: a resource without an audited frequency source
/// must not be presented as if it carried measured counts. Candidate scoring has to branch
/// on [`EnglishFrequency::RankFallback`] instead of reading a default number.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum EnglishFrequency {
    /// Measured Zipf milli-units plus the normalized unigram score.
    Measured { zipf_milli: u32, base_logp: f32 },
    /// The resource declared the explicit `-` / `rank-fallback` pair.
    RankFallback,
}

/// A borrowed view of one canonical English resource entry.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EnglishEntry<'a> {
    /// The folded, lower-case ASCII lookup identity used for exact/prefix lookup and coverage.
    pub key: &'a str,
    /// The canonical resource spelling shown and committed by normal candidates.
    pub display: &'a str,
    /// Measured frequency, or the explicit rank-fallback marker.
    pub frequency: EnglishFrequency,
}

impl EnglishEntry<'_> {
    /// True when the resource carried no measured frequency for this word.
    pub fn is_rank_fallback(&self) -> bool {
        matches!(self.frequency, EnglishFrequency::RankFallback)
    }
}

/// Immutable exact-match English index.
///
/// `open`/`load` are deliberately fail-closed: an unreadable or malformed
/// resource produces an empty index and retains the error in `error()`.  Use
/// `from_bytes` when the caller needs a fallible parser for tooling/tests.
pub struct EnglishIndex {
    arena: Vec<u8>,
    records: Vec<Record>,
    /// Ascending indices of measured records; bounds the measured part of a prefix scan.
    measured: Vec<u32>,
    /// Rank-fallback records listed in the CEFR table, ascending by record index. Only these
    /// rank-fallback rows can be completions.
    common: Vec<CommonRecord>,
    error: Option<EnglishResourceError>,
}

/// A rank-fallback record with its CEFR level (0 = A1 … 5 = C2).
#[derive(Clone, Copy, Debug)]
struct CommonRecord {
    record: u32,
    level: u8,
}

impl std::fmt::Debug for EnglishIndex {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("EnglishIndex")
            .field("len", &self.records.len())
            .field("has_error", &self.error.is_some())
            .finish()
    }
}

impl EnglishIndex {
    /// Parse a complete `english-resource-v2` payload.
    pub fn from_bytes(bytes: &[u8]) -> Result<EnglishIndex, EnglishResourceError> {
        if bytes.len() > MAX_ENGLISH_FILE_BYTES {
            return Err(EnglishResourceError::FileTooLarge {
                actual: bytes.len(),
                limit: MAX_ENGLISH_FILE_BYTES,
            });
        }
        let text = std::str::from_utf8(bytes).map_err(|_| EnglishResourceError::InvalidUtf8)?;
        let mut lines = text.lines();
        if lines.next() != Some(ENGLISH_RESOURCE_HEADER) {
            return Err(EnglishResourceError::MissingHeader {
                expected: ENGLISH_RESOURCE_HEADER,
            });
        }

        let mut arena = Vec::with_capacity(bytes.len());
        let mut records = Vec::new();
        let mut previous_key: Option<&str> = None;

        for (index, raw_line) in lines.enumerate() {
            let line_number = index + 2;
            let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let mut columns = line.split('\t');
            let raw_key = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            let display = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            let raw_frequency = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            let frequency_source = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            let provenance = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            let categories = columns
                .next()
                .ok_or(EnglishResourceError::InvalidColumns { line: line_number })?;
            if columns.next().is_some() {
                return Err(EnglishResourceError::InvalidColumns { line: line_number });
            }

            validate_key(raw_key, line_number)?;
            validate_component(display, line_number, "display")?;
            validate_display(raw_key, display, line_number)?;
            validate_component(frequency_source, line_number, "frequency_source")?;
            let frequency = parse_frequency(raw_frequency, frequency_source, line_number)?;
            // Provenance and categories are validated against the same list contract the
            // generator emits, then dropped: nothing downstream reads them yet.
            validate_token_list(provenance, line_number, "provenance")?;
            validate_token_list(categories, line_number, "categories")?;

            if let Some(previous) = previous_key {
                match previous.cmp(raw_key) {
                    Ordering::Greater => {
                        return Err(EnglishResourceError::Unsorted {
                            line: line_number,
                            key: raw_key.to_owned(),
                            previous: previous.to_owned(),
                        });
                    }
                    Ordering::Equal => {
                        return Err(EnglishResourceError::Duplicate {
                            line: line_number,
                            key: raw_key.to_owned(),
                        });
                    }
                    Ordering::Less => {}
                }
            }
            if records.len() == MAX_ENGLISH_ENTRIES {
                return Err(EnglishResourceError::TooManyEntries {
                    limit: MAX_ENGLISH_ENTRIES,
                });
            }

            let key_start = push_component(&mut arena, raw_key.as_bytes());
            let display_start = push_component(&mut arena, display.as_bytes());
            records.push(Record {
                key_start,
                key_len: raw_key.len() as u16,
                display_start,
                display_len: display.len() as u16,
                frequency,
            });
            previous_key = Some(raw_key);
        }

        let measured = records
            .iter()
            .enumerate()
            .filter(|(_, record)| matches!(record.frequency, FrequencyRecord::Measured { .. }))
            .map(|(index, _)| index as u32)
            .collect();
        Ok(EnglishIndex {
            arena,
            records,
            measured,
            common: Vec::new(),
            error: None,
        })
    }

    /// Open a resource and return an empty index on every failure.
    pub fn open(path: &Path) -> EnglishIndex {
        let result = match fs::metadata(path) {
            Ok(metadata) if metadata.len() > MAX_ENGLISH_FILE_BYTES as u64 => {
                Err(EnglishResourceError::FileTooLarge {
                    actual: metadata.len().min(usize::MAX as u64) as usize,
                    limit: MAX_ENGLISH_FILE_BYTES,
                })
            }
            Ok(_) => fs::read(path)
                .map_err(|source| EnglishResourceError::Io {
                    path: path.display().to_string(),
                    source,
                })
                .and_then(|bytes| Self::from_bytes(&bytes)),
            Err(source) => Err(EnglishResourceError::Io {
                path: path.display().to_string(),
                source,
            }),
        };

        match result {
            Ok(index) => match fs::read_to_string(path.with_file_name(LEVELS_FILE_NAME))
                .ok()
                .and_then(|text| LevelTable::parse(&text).ok())
            {
                Some(levels) => index.with_levels(&levels),
                None => index,
            },
            Err(error) => Self::empty_with_error(error),
        }
    }

    /// Let the rank-fallback words listed in `levels` complete prefixes (see module docs).
    pub fn with_levels(mut self, levels: &LevelTable) -> EnglishIndex {
        let mut common = levels
            .ranked_words()
            .filter_map(|(word, level)| {
                let record = self.fallback_record(word)?;
                Some(CommonRecord {
                    record: record as u32,
                    level,
                })
            })
            .collect::<Vec<_>>();
        common.sort_unstable_by_key(|common| common.record);
        self.common = common;
        self
    }

    /// Alias for callers that use resource-loading terminology.
    pub fn load(path: &Path) -> EnglishIndex {
        Self::open(path)
    }

    /// An explicitly empty, valid index.
    pub fn empty() -> EnglishIndex {
        EnglishIndex {
            arena: Vec::new(),
            records: Vec::new(),
            measured: Vec::new(),
            common: Vec::new(),
            error: None,
        }
    }

    fn empty_with_error(error: EnglishResourceError) -> EnglishIndex {
        EnglishIndex {
            arena: Vec::new(),
            records: Vec::new(),
            measured: Vec::new(),
            common: Vec::new(),
            error: Some(error),
        }
    }

    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    /// The load/parse error, if this index failed closed.
    pub fn error(&self) -> Option<&EnglishResourceError> {
        self.error.as_ref()
    }

    /// Exact case-insensitive ASCII lookup in O(log n).
    pub fn lookup(&self, raw_key: &str) -> Option<EnglishEntry<'_>> {
        if raw_key.len() > MAX_ENGLISH_WORD_BYTES || !is_valid_component(raw_key) {
            return None;
        }
        let record_index = self
            .records
            .binary_search_by(|record| self.key(*record).cmp_ignore_ascii_case(raw_key))
            .ok()?;
        Some(self.entry(record_index))
    }

    /// Return at most `limit` entries whose keys have `raw` as a lowercase ASCII prefix.
    ///
    /// The resource is already sorted by key, so two binary searches bound the prefix range.
    /// Order: measured rows (Zipf descending, key ascending), then approved
    /// [`FALLBACK_COMPLETION_PREFERENCES`], then CEFR-listed rank-fallback rows (level, then
    /// length, then key). Other rank-fallback rows never complete. Only the measured and
    /// CEFR-listed rows inside the range are scanned, so a large range of rare words costs
    /// O(log n).
    pub fn completions(&self, raw: &str, limit: usize) -> Vec<EnglishEntry<'_>> {
        if limit == 0 || raw.len() < 2 || !raw.bytes().all(|byte| byte.is_ascii_lowercase()) {
            return Vec::new();
        }

        let start = self
            .records
            .partition_point(|record| self.key(*record).as_bytes() < raw.as_bytes());
        let end = prefix_upper_bound(raw).map_or(self.records.len(), |upper| {
            start
                + self.records[start..]
                    .partition_point(|record| self.key(*record).as_bytes() < upper.as_slice())
        });
        let mut best = self.measured_completions(raw, start..end, limit);
        let preferred = FALLBACK_COMPLETION_PREFERENCES
            .iter()
            .filter(|preference| raw.starts_with(preference.trigger))
            .filter_map(|preference| self.fallback_record(preference.key))
            .filter(|record_index| (start..end).contains(record_index));
        if best.len() < limit {
            let common = self.common_completions(
                raw,
                start..end,
                limit + FALLBACK_COMPLETION_PREFERENCES.len(),
            );
            for record_index in preferred.chain(common) {
                if self.key(self.records[record_index]) != raw && !best.contains(&record_index) {
                    best.push(record_index);
                    if best.len() == limit {
                        break;
                    }
                }
            }
        }

        best.into_iter().map(|index| self.entry(index)).collect()
    }

    /// Top `limit` measured rows inside `range`, found through the measured-only index.
    fn measured_completions(
        &self,
        raw: &str,
        range: std::ops::Range<usize>,
        limit: usize,
    ) -> Vec<usize> {
        let first = self
            .measured
            .partition_point(|index| (*index as usize) < range.start);
        let last =
            first + self.measured[first..].partition_point(|index| (*index as usize) < range.end);
        let mut best: Vec<usize> = Vec::with_capacity(limit.min(last - first));
        for record_index in self.measured[first..last]
            .iter()
            .map(|index| *index as usize)
        {
            note_record_visit();
            if self.key(self.records[record_index]) == raw {
                continue;
            }
            let insertion = best
                .partition_point(|best_index| !self.measured_precedes(record_index, *best_index));
            if insertion < limit {
                best.insert(insertion, record_index);
                best.truncate(limit);
            }
        }
        best
    }

    /// Top `limit` CEFR-listed rows inside `range`: lower level, then shorter key, then key.
    fn common_completions(
        &self,
        raw: &str,
        range: std::ops::Range<usize>,
        limit: usize,
    ) -> Vec<usize> {
        let first = self
            .common
            .partition_point(|common| (common.record as usize) < range.start);
        let last = first
            + self.common[first..].partition_point(|common| (common.record as usize) < range.end);
        let rank = |common: &CommonRecord| {
            let record = self.records[common.record as usize];
            (common.level, record.key_len, common.record)
        };
        let mut best: Vec<&CommonRecord> = Vec::with_capacity(limit.min(last - first));
        for common in &self.common[first..last] {
            note_record_visit();
            if self.key(self.records[common.record as usize]) == raw {
                continue;
            }
            let insertion = best.partition_point(|kept| rank(kept) < rank(common));
            if insertion < limit {
                best.insert(insertion, common);
                best.truncate(limit);
            }
        }
        best.into_iter()
            .map(|common| common.record as usize)
            .collect()
    }

    /// Both records are measured; higher Zipf first, then key ascending.
    fn measured_precedes(&self, left: usize, right: usize) -> bool {
        let zipf = |index: usize| match self.records[index].frequency {
            FrequencyRecord::Measured { zipf_milli, .. } => zipf_milli,
            FrequencyRecord::RankFallback => 0,
        };
        zipf(left) > zipf(right)
            || (zipf(left) == zipf(right)
                && self.key(self.records[left]) < self.key(self.records[right]))
    }

    /// Record index of `key` when it exists as a rank-fallback entry.
    fn fallback_record(&self, key: &str) -> Option<usize> {
        self.records
            .binary_search_by(|record| self.key(*record).cmp(key))
            .ok()
            .filter(|index| {
                matches!(
                    self.records[*index].frequency,
                    FrequencyRecord::RankFallback
                )
            })
    }

    /// Iterate entries in canonical key order. This is intended for diagnostics
    /// and tests; formal candidate assembly should use `lookup`.
    pub fn entries(&self) -> impl Iterator<Item = EnglishEntry<'_>> + '_ {
        (0..self.records.len()).map(|index| self.entry(index))
    }

    fn entry(&self, index: usize) -> EnglishEntry<'_> {
        let record = self.records[index];
        let frequency = match record.frequency {
            FrequencyRecord::Measured {
                zipf_milli,
                base_logp,
            } => EnglishFrequency::Measured {
                zipf_milli,
                base_logp,
            },
            FrequencyRecord::RankFallback => EnglishFrequency::RankFallback,
        };
        EnglishEntry {
            key: self.key(record),
            display: self.display(record),
            frequency,
        }
    }

    fn key(&self, record: Record) -> &str {
        let bytes = &self.arena
            [record.key_start as usize..record.key_start as usize + record.key_len as usize];
        // Components are validated before insertion, so this conversion cannot fail.
        std::str::from_utf8(bytes).unwrap_or_default()
    }

    fn display(&self, record: Record) -> &str {
        let bytes = &self.arena[record.display_start as usize
            ..record.display_start as usize + record.display_len as usize];
        // Components are validated before insertion, so this conversion cannot fail.
        std::str::from_utf8(bytes).unwrap_or_default()
    }
}

#[cfg(test)]
thread_local! {
    /// Records inspected by `completions` on this thread; lets tests prove bounded work.
    static RECORD_VISITS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
fn note_record_visit() {
    RECORD_VISITS.with(|visits| visits.set(visits.get() + 1));
}

#[cfg(not(test))]
fn note_record_visit() {}

/// Convert Zipf milli-units into the shared log-probability range.
pub fn zipf_milli_to_logp(zipf_milli: u32) -> f32 {
    ((zipf_milli as f32 / 1000.0 - 9.0) * std::f32::consts::LN_10).clamp(-20.0, 0.0)
}

/// Parse the `frequency_milli` / `frequency_source` pair under the v2 pairing rule.
fn parse_frequency(
    raw_frequency: &str,
    source: &str,
    line: usize,
) -> Result<FrequencyRecord, EnglishResourceError> {
    if raw_frequency == RANK_FALLBACK_FREQUENCY {
        if source != RANK_FALLBACK_SOURCE {
            return Err(EnglishResourceError::FrequencySourceMismatch {
                line,
                frequency: raw_frequency.to_owned(),
                source_token: source.to_owned(),
            });
        }
        return Ok(FrequencyRecord::RankFallback);
    }
    if source == RANK_FALLBACK_SOURCE {
        return Err(EnglishResourceError::FrequencySourceMismatch {
            line,
            frequency: raw_frequency.to_owned(),
            source_token: source.to_owned(),
        });
    }
    // `u32::from_str` accepts a leading `+`; the generator never emits one, so require
    // plain digits to keep the wire format canonical.
    if !raw_frequency.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(EnglishResourceError::InvalidFrequency { line });
    }
    let zipf_milli = raw_frequency
        .parse::<u32>()
        .map_err(|_| EnglishResourceError::InvalidFrequency { line })?;
    Ok(FrequencyRecord::Measured {
        zipf_milli,
        base_logp: zipf_milli_to_logp(zipf_milli),
    })
}

fn validate_display(key: &str, display: &str, line: usize) -> Result<(), EnglishResourceError> {
    if !display
        .as_bytes()
        .iter()
        .map(|byte| byte.to_ascii_lowercase())
        .eq(key.as_bytes().iter().copied())
    {
        return Err(EnglishResourceError::DisplayMismatch {
            line,
            key: key.to_owned(),
            display: display.to_owned(),
        });
    }
    Ok(())
}

/// Validate a sorted, comma-joined, duplicate-free token list.
fn validate_token_list(
    value: &str,
    line: usize,
    field: &'static str,
) -> Result<(), EnglishResourceError> {
    if value.is_empty() {
        return Err(EnglishResourceError::EmptyField { line, field });
    }
    let mut previous: Option<&str> = None;
    for token in value.split(',') {
        if token.is_empty() || !is_valid_component(token) {
            return Err(EnglishResourceError::InvalidTokenList { line, field });
        }
        if token.len() > MAX_ENGLISH_WORD_BYTES {
            return Err(EnglishResourceError::FieldTooLarge {
                line,
                field,
                limit: MAX_ENGLISH_WORD_BYTES,
            });
        }
        if previous.is_some_and(|previous| previous >= token) {
            return Err(EnglishResourceError::InvalidTokenList { line, field });
        }
        previous = Some(token);
    }
    Ok(())
}

/// Validate the canonical key shape, reporting length problems before shape problems.
fn validate_key(key: &str, line: usize) -> Result<(), EnglishResourceError> {
    if key.is_empty() {
        return Err(EnglishResourceError::EmptyField { line, field: "key" });
    }
    if key.len() > MAX_ENGLISH_WORD_BYTES {
        return Err(EnglishResourceError::FieldTooLarge {
            line,
            field: "key",
            limit: MAX_ENGLISH_WORD_BYTES,
        });
    }
    if !is_valid_key(key) {
        return Err(EnglishResourceError::InvalidKey { line });
    }
    Ok(())
}

fn validate_component(
    value: &str,
    line: usize,
    field: &'static str,
) -> Result<(), EnglishResourceError> {
    if value.is_empty() {
        return Err(EnglishResourceError::EmptyField { line, field });
    }
    if value.len() > MAX_ENGLISH_WORD_BYTES {
        return Err(EnglishResourceError::FieldTooLarge {
            line,
            field,
            limit: MAX_ENGLISH_WORD_BYTES,
        });
    }
    if !is_valid_component(value) {
        return Err(EnglishResourceError::InvalidAscii { line, field });
    }
    Ok(())
}

/// A printable-ASCII, non-empty raw string.
fn is_valid_component(value: &str) -> bool {
    !value.is_empty()
        && value
            .as_bytes()
            .iter()
            .all(|&byte| (MIN_PRINTABLE_ASCII..=MAX_PRINTABLE_ASCII).contains(&byte))
}

/// The canonical v2 key shape: `^[a-z0-9][a-z0-9'.-]*$` with at least one letter.
fn is_valid_key(key: &str) -> bool {
    let bytes = key.as_bytes();
    let Some(&first) = bytes.first() else {
        return false;
    };
    if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
        return false;
    }
    if !bytes.iter().all(|&byte| {
        byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'\'' | b'.' | b'-')
    }) {
        return false;
    }
    bytes.iter().any(|byte| byte.is_ascii_lowercase())
}

fn prefix_upper_bound(raw: &str) -> Option<Vec<u8>> {
    let mut upper = raw.as_bytes().to_vec();
    for index in (0..upper.len()).rev() {
        if upper[index] != b'z' {
            upper[index] += 1;
            upper.truncate(index + 1);
            return Some(upper);
        }
    }
    None
}

fn push_component(arena: &mut Vec<u8>, component: &[u8]) -> u32 {
    let start = arena.len() as u32;
    arena.extend_from_slice(component);
    start
}

trait AsciiKeyOrdering {
    fn cmp_ignore_ascii_case(&self, other: &str) -> Ordering;
}

impl AsciiKeyOrdering for str {
    fn cmp_ignore_ascii_case(&self, other: &str) -> Ordering {
        self.as_bytes()
            .iter()
            .map(|byte| byte.to_ascii_lowercase())
            .cmp(
                other
                    .as_bytes()
                    .iter()
                    .map(|byte| byte.to_ascii_lowercase()),
            )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    /// A rank-fallback row with the canonical provenance/categories shape.
    fn rank_row(key: &str, display: &str) -> String {
        format!("{key}\t{display}\t-\trank-fallback\tesdb\tesdb-70")
    }

    /// A measured row; the source token must not be the fallback marker.
    fn measured_row(key: &str, display: &str, zipf_milli: u32, source: &str) -> String {
        format!("{key}\t{display}\t{zipf_milli}\t{source}\tesdb\tesdb-70")
    }

    fn resource(rows: &[String]) -> Vec<u8> {
        let mut text = String::from(ENGLISH_RESOURCE_HEADER);
        text.push('\n');
        for row in rows {
            text.push_str(row);
            text.push('\n');
        }
        text.into_bytes()
    }

    /// A CEFR table from `LEVEL\tword` lines.
    fn levels(lines: &str) -> LevelTable {
        LevelTable::parse(lines).unwrap()
    }

    fn displays<'a>(completions: Vec<EnglishEntry<'a>>) -> Vec<&'a str> {
        completions.into_iter().map(|entry| entry.display).collect()
    }

    #[test]
    fn returns_bounded_prefix_completions_and_rejects_invalid_raw_input() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("app", "app"),
            rank_row("apple", "apple"),
            rank_row("application", "application"),
            rank_row("apply", "apply"),
        ]))
        .unwrap()
        .with_levels(&levels("A1\tapple\nA2\tapply\nB1\tapplication\nA1\tapp\n"));

        // CEFR level first, so the easier `apply` beats the alphabetically earlier `application`.
        assert_eq!(
            displays(index.completions("appl", 3)),
            ["apple", "apply", "application"]
        );
        assert!(
            !index
                .completions("app", 3)
                .iter()
                .any(|entry| entry.key == "app")
        );
        assert!(index.completions("a", 3).is_empty());
        assert!(index.completions("App", 3).is_empty());
        assert!(index.completions("app'", 3).is_empty());
        assert!(index.completions("app1", 3).is_empty());
    }

    #[test]
    fn rare_dictionary_words_never_complete_a_prefix() {
        // The `zou` screenshot: a spelling dictionary lists these, but nobody means them.
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("zoo", "zoo"),
            rank_row("zouave", "Zouave"),
            rank_row("zouk", "zouk"),
            rank_row("zounds", "zounds"),
        ]))
        .unwrap();
        assert!(index.completions("zou", 3).is_empty());
        assert!(index.completions("zo", 3).is_empty());
        // Exact typing still finds them.
        assert_eq!(index.lookup("zouk").unwrap().display, "zouk");

        let index = index.with_levels(&levels("A1\tzoo\n"));
        assert!(index.completions("zou", 3).is_empty());
        assert_eq!(displays(index.completions("zo", 3)), ["zoo"]);
    }

    #[test]
    fn common_completions_rank_by_level_then_length_then_key() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("aboard", "aboard"),
            rank_row("abode", "abode"),
            rank_row("abort", "abort"),
            rank_row("about", "about"),
            rank_row("above", "above"),
        ]))
        .unwrap()
        .with_levels(&levels("B1\taboard\nA1\tabove\nA1\tabout\nC2\tabort\n"));

        assert_eq!(
            displays(index.completions("abo", 4)),
            ["about", "above", "aboard", "abort"]
        );
        for limit in 0..=4 {
            assert_eq!(
                displays(index.completions("abo", limit)),
                ["about", "above", "aboard", "abort"][..limit]
            );
        }
    }

    #[test]
    fn ranks_measured_entries_before_fallbacks_with_stable_ties_and_limits() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("apex", "apex"),
            measured_row("apple", "apple", 7000, "esdb"),
            measured_row("application", "application", 9000, "esdb"),
            measured_row("apply", "apply", 9000, "esdb"),
            rank_row("apt", "apt"),
        ]))
        .unwrap()
        .with_levels(&levels("B2\tapex\n"));

        let expected = ["application", "apply", "apple", "apex"];
        assert_eq!(displays(index.completions("ap", 4)), expected);
        for limit in 0..=4 {
            assert_eq!(displays(index.completions("ap", limit)), expected[..limit]);
        }
        assert!(index.completions("ap", 0).is_empty());
    }

    fn visits_during<T>(run: impl FnOnce() -> T) -> (T, usize) {
        RECORD_VISITS.with(|visits| visits.set(0));
        let value = run();
        (value, RECORD_VISITS.with(|visits| visits.get()))
    }

    #[test]
    fn rare_prefix_ranges_do_bounded_work() {
        let mut rows = vec![rank_row("co", "co")];
        rows.extend((0..50_000).map(|index| {
            let key = format!("co{index:05}");
            rank_row(&key, &key)
        }));
        let index = EnglishIndex::from_bytes(&resource(&rows))
            .unwrap()
            .with_levels(&levels("A2\tco00007\nA1\tco40000\nA1\tco\n"));

        let (completions, visits) = visits_during(|| index.completions("co", 3));
        assert_eq!(displays(completions), ["co40000", "co00007"]);
        // Only the three CEFR rows are visited; the 50k-row range is never scanned.
        assert!(visits <= 3, "visited {visits} records");
    }

    #[test]
    fn mixed_prefix_ranges_scan_only_measured_and_common_rows() {
        let rows = (0..20_000)
            .map(|index| {
                let key = format!("co{index:05}");
                if index % 5_000 == 4_999 {
                    measured_row(&key, &key, 4_000 + index, "esdb")
                } else {
                    rank_row(&key, &key)
                }
            })
            .collect::<Vec<_>>();
        let index = EnglishIndex::from_bytes(&resource(&rows))
            .unwrap()
            .with_levels(&levels("B1\tco00001\nA1\tco00002\nC1\tco00003\n"));

        let (completions, visits) = visits_during(|| index.completions("co", 6));
        assert_eq!(
            displays(completions),
            [
                "co19999", "co14999", "co09999", "co04999", "co00002", "co00001"
            ]
        );
        assert!(visits <= 4 + 3, "visited {visits} records");
    }

    #[test]
    fn approved_fallback_preference_puts_application_first_for_applic() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("applicability", "applicability"),
            rank_row("applicable", "applicable"),
            rank_row("applicably", "applicably"),
            rank_row("applicant", "applicant"),
            rank_row("application", "application"),
            rank_row("apply", "apply"),
        ]))
        .unwrap()
        .with_levels(&levels(
            "B2\tapplicant\nC1\tapplicable\nB1\tapplication\nA2\tapply\n",
        ));
        let displays = |raw: &str| displays(index.completions(raw, 3));

        assert_eq!(
            displays("applic"),
            ["application", "applicant", "applicable"]
        );
        assert_eq!(
            displays("applica"),
            ["application", "applicant", "applicable"]
        );
        // The preference is scoped to its approved trigger; shorter prefixes use CEFR order.
        assert_eq!(displays("appl"), ["apply", "application", "applicant"]);
        // A typed word never completes onto itself.
        assert!(displays("application").is_empty());
    }

    #[test]
    fn approved_fallback_preference_needs_no_cefr_table() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("applicability", "applicability"),
            rank_row("application", "application"),
        ]))
        .unwrap();
        assert_eq!(displays(index.completions("applic", 3)), ["application"]);
    }

    #[test]
    fn approved_fallback_preference_never_outranks_measured_frequency() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("applicability", "applicability"),
            measured_row("applicable", "applicable", 4_000, "esdb"),
            rank_row("application", "application"),
        ]))
        .unwrap()
        .with_levels(&levels("C2\tapplicability\n"));

        assert_eq!(
            displays(index.completions("applic", 3)),
            ["applicable", "application", "applicability"]
        );
    }

    #[test]
    fn approved_fallback_preference_table_is_canonical() {
        for preference in FALLBACK_COMPLETION_PREFERENCES {
            assert!(preference.trigger.len() >= 2);
            assert!(
                preference
                    .trigger
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase())
            );
            assert!(preference.key.starts_with(preference.trigger));
            assert!(preference.key.len() > preference.trigger.len());
            assert!(is_valid_key(preference.key));
        }
    }

    #[test]
    fn header_constant_matches_the_v2_wire_layout() {
        assert_eq!(
            ENGLISH_RESOURCE_HEADER,
            "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"
        );
        assert!(!ENGLISH_RESOURCE_HEADER.contains('\t'));
        assert!(ENGLISH_RESOURCE_HEADER.starts_with("# "));
        assert_eq!(RANK_FALLBACK_FREQUENCY, "-");
        assert_eq!(RANK_FALLBACK_SOURCE, "rank-fallback");
    }

    #[test]
    fn parses_rank_fallback_entries_and_case_folds_queries() {
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("app", "App"),
            rank_row("application", "application"),
        ]))
        .unwrap();

        let app = index.lookup("APP").unwrap();
        assert_eq!(app.key, "app");
        assert_eq!(app.display, "App");
        assert_eq!(app.frequency, EnglishFrequency::RankFallback);
        assert!(app.is_rank_fallback());
        assert!(index.lookup("ap").is_none());
        assert!(index.lookup("应用").is_none());

        let entries = index.entries().collect::<Vec<_>>();
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[1].key, "application");
    }

    #[test]
    fn parses_measured_frequency_through_the_existing_conversion() {
        let index = EnglishIndex::from_bytes(&resource(&[
            measured_row("app", "app", 9000, "esdb"),
            measured_row("rare", "rare", 2500, "esdb"),
        ]))
        .unwrap();

        assert_eq!(
            index.lookup("app").unwrap().frequency,
            EnglishFrequency::Measured {
                zipf_milli: 9000,
                base_logp: 0.0,
            }
        );
        let EnglishFrequency::Measured { base_logp, .. } = index.lookup("rare").unwrap().frequency
        else {
            panic!("measured row must not be a rank fallback");
        };
        assert!((base_logp - zipf_milli_to_logp(2500)).abs() < f32::EPSILON);
    }

    #[test]
    fn converts_zipf_to_clamped_logp() {
        assert!((zipf_milli_to_logp(9000) - 0.0).abs() < f32::EPSILON);
        assert!((zipf_milli_to_logp(8000) + std::f32::consts::LN_10).abs() < 1e-6);
        assert_eq!(zipf_milli_to_logp(0), -20.0);
        assert_eq!(zipf_milli_to_logp(u32::MAX), 0.0);
    }

    #[test]
    fn rejects_unversioned_and_misversioned_resources() {
        for payload in [
            b"app\twords\n".to_vec(),
            b"# english-resource-v2\napp\tApp\t9000\t-\trank-fallback\n".to_vec(),
            b"# lingxi-english-resource-v2\n".to_vec(),
            b"# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance\n"
                .to_vec(),
        ] {
            assert!(matches!(
                EnglishIndex::from_bytes(&payload),
                Err(EnglishResourceError::MissingHeader { .. })
            ));
        }
    }

    #[test]
    fn accepts_a_header_only_resource_as_empty() {
        let index = EnglishIndex::from_bytes(ENGLISH_RESOURCE_HEADER.as_bytes()).unwrap();
        assert!(index.is_empty());
        assert!(index.error().is_none());
        assert!(index.lookup("app").is_none());
    }

    #[test]
    fn skips_blank_and_comment_lines() {
        let mut payload = resource(&[rank_row("app", "app")]);
        payload.extend_from_slice(b"\n# trailing note\n\n");
        let index = EnglishIndex::from_bytes(&payload).unwrap();
        assert_eq!(index.len(), 1);
    }

    #[test]
    fn rejects_wrong_column_counts() {
        for row in [
            "app\tApp\t9000",
            "app\tApp\t9000\t-\trank-fallback",
            "app\tApp\t9000\tesdb\tesdb\tesdb-70\textra",
        ] {
            let payload = format!("{ENGLISH_RESOURCE_HEADER}\n{row}\n");
            assert!(matches!(
                EnglishIndex::from_bytes(payload.as_bytes()),
                Err(EnglishResourceError::InvalidColumns { .. })
            ));
        }
    }

    #[test]
    fn rejects_non_canonical_keys() {
        for key in ["App", "app ", "-app", "app_", "123", "'app", "应用", "app,"] {
            let payload = resource(&[rank_row(key, "app")]);
            assert!(
                matches!(
                    EnglishIndex::from_bytes(&payload),
                    Err(EnglishResourceError::InvalidKey { .. })
                ),
                "key {key:?} should be rejected"
            );
        }
        // Canonical punctuation-only forms stay valid.
        let index = EnglishIndex::from_bytes(&resource(&[
            rank_row("3-d", "3-D"),
            rank_row("a.", "a."),
            rank_row("aa", "AA"),
            rank_row("o'neil", "O'Neil"),
        ]))
        .unwrap();
        assert_eq!(index.len(), 4);
    }

    #[test]
    fn rejects_display_that_does_not_fold_onto_key() {
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("app", "application")])),
            Err(EnglishResourceError::DisplayMismatch { .. })
        ));
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("aa", "Ab")])),
            Err(EnglishResourceError::DisplayMismatch { .. })
        ));
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("app", "应用")])),
            Err(EnglishResourceError::InvalidAscii { .. })
        ));
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("app", "app\0")])),
            Err(EnglishResourceError::InvalidAscii { .. })
        ));
    }

    #[test]
    fn enforces_the_frequency_source_pairing_rule() {
        for row in [
            // fallback sentinel with a measured source
            "app\tapp\t-\tesdb\tesdb\tesdb-70",
            // measured value with the fallback marker
            "app\tapp\t9000\trank-fallback\tesdb\tesdb-70",
        ] {
            let payload = resource(&[row.to_owned()]);
            assert!(
                matches!(
                    EnglishIndex::from_bytes(&payload),
                    Err(EnglishResourceError::FrequencySourceMismatch { .. })
                ),
                "row {row:?} must be rejected"
            );
        }
    }

    #[test]
    fn rejects_non_canonical_frequency_numbers() {
        for frequency in ["abc", "+9000", "-9000", "9.5", "9000 ", ""] {
            let payload = resource(&[format!("app\tapp\t{frequency}\tesdb\tesdb\tesdb-70")]);
            assert!(
                matches!(
                    EnglishIndex::from_bytes(&payload),
                    Err(EnglishResourceError::EmptyField { .. }
                        | EnglishResourceError::InvalidFrequency { .. })
                ),
                "frequency {frequency:?} must be rejected"
            );
        }
    }

    #[test]
    fn rejects_malformed_provenance_and_category_lists() {
        for row in [
            // unsorted provenance
            "app\tapp\t-\trank-fallback\ttypos,esdb\tesdb-70",
            // duplicate categories
            "app\tapp\t-\trank-fallback\tesdb\tesdb-70,esdb-70",
            // trailing comma
            "app\tapp\t-\trank-fallback\tesdb,\tesdb-70",
            // whitespace inside a token
            "app\tapp\t-\trank-fallback\tesdb\tesdb-70, esdb-90",
            // non-ASCII category
            "app\tapp\t-\trank-fallback\tesdb\tesdb-70,类别",
        ] {
            let payload = resource(&[row.to_owned()]);
            assert!(
                matches!(
                    EnglishIndex::from_bytes(&payload),
                    Err(EnglishResourceError::InvalidTokenList { .. })
                ),
                "row {row:?} must be rejected"
            );
        }

        let empty_provenance = "app\tapp\t-\trank-fallback\t\tesdb-70";
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[empty_provenance.to_owned()])),
            Err(EnglishResourceError::EmptyField {
                field: "provenance",
                ..
            })
        ));

        let long_token = "a".repeat(MAX_ENGLISH_WORD_BYTES + 1);
        let payload = resource(&[format!(
            "app\tapp\t-\trank-fallback\tesdb\tesdb-70,{long_token}"
        )]);
        assert!(matches!(
            EnglishIndex::from_bytes(&payload),
            Err(EnglishResourceError::FieldTooLarge {
                field: "categories",
                ..
            })
        ));
    }

    #[test]
    fn rejects_duplicate_and_unsorted_keys() {
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("app", "app"), rank_row("app", "App")])),
            Err(EnglishResourceError::Duplicate { .. })
        ));
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row("zoo", "zoo"), rank_row("app", "app")])),
            Err(EnglishResourceError::Unsorted { .. })
        ));
    }

    #[test]
    fn enforces_file_entry_and_word_limits() {
        assert!(matches!(
            EnglishIndex::from_bytes(&vec![b'x'; MAX_ENGLISH_FILE_BYTES + 1]),
            Err(EnglishResourceError::FileTooLarge { .. })
        ));

        let long_word = "a".repeat(MAX_ENGLISH_WORD_BYTES + 1);
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&[rank_row(&long_word, "a")])),
            Err(EnglishResourceError::FieldTooLarge { field: "key", .. })
        ));

        let rows = (0..=MAX_ENGLISH_ENTRIES)
            .map(|index| {
                let key = format!("w{index:06}");
                rank_row(&key, &key)
            })
            .collect::<Vec<_>>();
        assert!(matches!(
            EnglishIndex::from_bytes(&resource(&rows)),
            Err(EnglishResourceError::TooManyEntries { .. })
        ));
    }

    #[test]
    fn open_fails_closed_and_keeps_diagnostic() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("english.tsv");
        let mut file = std::fs::File::create(&path).unwrap();
        file.write_all(b"not a v2 resource").unwrap();

        let index = EnglishIndex::open(&path);
        assert!(index.is_empty());
        assert!(index.error().is_some());
        assert!(index.lookup("app").is_none());
    }

    #[test]
    fn open_reads_the_sibling_cefr_table_and_tolerates_its_absence() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("english-words.tsv");
        std::fs::write(
            &path,
            resource(&[
                rank_row("nibble", "nibble"),
                rank_row("nice", "nice"),
                rank_row("night", "night"),
            ]),
        )
        .unwrap();

        // Older dictionary packages have no CEFR table: no guessed completions.
        let index = EnglishIndex::open(&path);
        assert!(index.error().is_none());
        assert!(index.completions("ni", 3).is_empty());

        std::fs::write(
            directory.path().join(LEVELS_FILE_NAME),
            "# levels\tA1\tA2\nA1\tnight\nA1\tnice\n",
        )
        .unwrap();
        let index = EnglishIndex::open(&path);
        assert_eq!(displays(index.completions("ni", 3)), ["nice", "night"]);

        // A malformed table is ignored, never a reason to drop the English resource.
        std::fs::write(directory.path().join(LEVELS_FILE_NAME), "Z9\tnice\n").unwrap();
        let index = EnglishIndex::open(&path);
        assert_eq!(index.len(), 3);
        assert!(index.completions("ni", 3).is_empty());
    }
}
