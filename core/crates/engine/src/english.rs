//! Versioned English resource parsing and exact lookup.
//!
//! English words deliberately live outside the Chinese `.lx` container.  This
//! module owns only the immutable resource/index contract; candidate assembly,
//! FFI and learning are left to later phases.

use std::cmp::Ordering;
use std::fs;
use std::path::Path;

/// The only resource format accepted by this parser.
pub const ENGLISH_RESOURCE_VERSION: &str = "english-resource-v2";
/// Required first line of an English resource.
pub const ENGLISH_RESOURCE_HEADER: &str = "# english-resource-v2";

/// Maximum encoded resource size accepted by the loader.
pub const MAX_ENGLISH_FILE_BYTES: usize = 16 * 1024 * 1024;
/// Maximum number of English records in one resource.
pub const MAX_ENGLISH_ENTRIES: usize = 250_000;
/// Maximum byte length of either a key or display string.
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
    #[error("line {line}: expected key<TAB>display<TAB>zipf_milli")]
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
    #[error("line {line}: zipf_milli is not a non-negative integer")]
    InvalidFrequency { line: usize },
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

#[derive(Clone, Copy, Debug)]
struct Record {
    key_start: u32,
    key_len: u16,
    display_start: u32,
    display_len: u16,
    zipf_milli: u32,
    base_logp: f32,
}

/// A borrowed view of one canonical English resource entry.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EnglishEntry<'a> {
    /// The canonical lower-case ASCII lookup key.
    pub key: &'a str,
    /// The display/commit spelling from the resource.
    pub display: &'a str,
    /// The source Zipf value in milli-units.
    pub zipf_milli: u32,
    /// The normalized unigram score used by later candidate scoring.
    pub base_logp: f32,
}

/// Immutable exact-match English index.
///
/// `open`/`load` are deliberately fail-closed: an unreadable or malformed
/// resource produces an empty index and retains the error in `error()`.  Use
/// `from_bytes` when the caller needs a fallible parser for tooling/tests.
pub struct EnglishIndex {
    arena: Vec<u8>,
    records: Vec<Record>,
    error: Option<EnglishResourceError>,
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
        let mut previous_key: Option<Vec<u8>> = None;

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
            if columns.next().is_some() {
                return Err(EnglishResourceError::InvalidColumns { line: line_number });
            }

            validate_component(raw_key, line_number, "key")?;
            validate_component(display, line_number, "display")?;
            let frequency = raw_frequency
                .parse::<u32>()
                .map_err(|_| EnglishResourceError::InvalidFrequency { line: line_number })?;
            let key = raw_key
                .bytes()
                .map(|byte| byte.to_ascii_lowercase())
                .collect::<Vec<_>>();

            if let Some(previous) = previous_key.as_deref() {
                match previous.cmp(&key) {
                    Ordering::Greater => {
                        return Err(EnglishResourceError::Unsorted {
                            line: line_number,
                            key: String::from_utf8_lossy(&key).into_owned(),
                            previous: String::from_utf8_lossy(previous).into_owned(),
                        });
                    }
                    Ordering::Equal => {
                        return Err(EnglishResourceError::Duplicate {
                            line: line_number,
                            key: String::from_utf8_lossy(&key).into_owned(),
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

            let key_start = push_component(&mut arena, &key);
            let display_start = push_component(&mut arena, display.as_bytes());
            records.push(Record {
                key_start,
                key_len: key.len() as u16,
                display_start,
                display_len: display.len() as u16,
                zipf_milli: frequency,
                base_logp: zipf_milli_to_logp(frequency),
            });
            previous_key = Some(key);
        }

        Ok(EnglishIndex {
            arena,
            records,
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
            Ok(index) => index,
            Err(error) => Self::empty_with_error(error),
        }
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
            error: None,
        }
    }

    fn empty_with_error(error: EnglishResourceError) -> EnglishIndex {
        EnglishIndex {
            arena: Vec::new(),
            records: Vec::new(),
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
        if !is_valid_component(raw_key) {
            return None;
        }
        let record_index = self
            .records
            .binary_search_by(|record| self.key(*record).cmp_ignore_ascii_case(raw_key))
            .ok()?;
        Some(self.entry(record_index))
    }

    /// Iterate entries in canonical key order. This is intended for diagnostics
    /// and tests; formal candidate assembly should use `lookup`.
    pub fn entries(&self) -> impl Iterator<Item = EnglishEntry<'_>> + '_ {
        (0..self.records.len()).map(|index| self.entry(index))
    }

    fn entry(&self, index: usize) -> EnglishEntry<'_> {
        let record = self.records[index];
        EnglishEntry {
            key: self.key(record),
            display: self.display(record),
            zipf_milli: record.zipf_milli,
            base_logp: record.base_logp,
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

/// Convert Zipf milli-units into the shared log-probability range.
pub fn zipf_milli_to_logp(zipf_milli: u32) -> f32 {
    ((zipf_milli as f32 / 1000.0 - 9.0) * std::f32::consts::LN_10).clamp(-20.0, 0.0)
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

fn is_valid_component(value: &str) -> bool {
    !value.is_empty()
        && value
            .as_bytes()
            .iter()
            .all(|&byte| (MIN_PRINTABLE_ASCII..=MAX_PRINTABLE_ASCII).contains(&byte))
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

    fn resource(rows: &[(&str, &str, u32)]) -> Vec<u8> {
        let mut text = String::from(ENGLISH_RESOURCE_HEADER);
        text.push('\n');
        for (key, display, frequency) in rows {
            text.push_str(&format!("{key}\t{display}\t{frequency}\n"));
        }
        text.into_bytes()
    }

    #[test]
    fn parses_exact_entries_and_case_folds_queries() {
        let index = EnglishIndex::from_bytes(&resource(&[
            ("app", "App", 9000),
            ("application", "application", 7000),
        ]))
        .unwrap();

        let app = index.lookup("APP").unwrap();
        assert_eq!(app.key, "app");
        assert_eq!(app.display, "App");
        assert_eq!(app.zipf_milli, 9000);
        assert_eq!(app.base_logp, 0.0);
        assert!(index.lookup("ap").is_none());
        assert!(index.lookup("应用").is_none());
    }

    #[test]
    fn converts_zipf_to_clamped_logp() {
        assert!((zipf_milli_to_logp(9000) - 0.0).abs() < f32::EPSILON);
        assert!((zipf_milli_to_logp(8000) + std::f32::consts::LN_10).abs() < 1e-6);
        assert_eq!(zipf_milli_to_logp(0), -20.0);
        assert_eq!(zipf_milli_to_logp(u32::MAX), 0.0);
    }

    #[test]
    fn rejects_old_unversioned_two_column_resources() {
        let error = EnglishIndex::from_bytes(b"app\twords\n").unwrap_err();
        assert!(matches!(error, EnglishResourceError::MissingHeader { .. }));
    }

    #[test]
    fn rejects_non_ascii_and_control_characters() {
        for payload in [
            resource(&[("app", "应用", 9000)]),
            resource(&[("app ", "app", 9000)]),
            resource(&[("app", "app\0", 9000)]),
        ] {
            assert!(matches!(
                EnglishIndex::from_bytes(&payload),
                Err(EnglishResourceError::InvalidAscii { .. })
            ));
        }
    }

    #[test]
    fn rejects_duplicate_and_unsorted_normalized_keys() {
        let duplicate = resource(&[("app", "app", 1), ("APP", "App", 2)]);
        assert!(matches!(
            EnglishIndex::from_bytes(&duplicate),
            Err(EnglishResourceError::Duplicate { .. })
        ));

        let unsorted = resource(&[("zoo", "zoo", 1), ("app", "app", 2)]);
        assert!(matches!(
            EnglishIndex::from_bytes(&unsorted),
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
            EnglishIndex::from_bytes(&resource(&[(&long_word, "a", 1)])),
            Err(EnglishResourceError::FieldTooLarge { .. })
        ));

        let rows = (0..=MAX_ENGLISH_ENTRIES)
            .map(|index| (format!("w{index:06}"), "word".to_owned(), 1))
            .collect::<Vec<_>>();
        let mut bytes = String::from(ENGLISH_RESOURCE_HEADER);
        bytes.push('\n');
        for (key, display, frequency) in &rows {
            bytes.push_str(&format!("{key}\t{display}\t{frequency}\n"));
        }
        assert!(matches!(
            EnglishIndex::from_bytes(bytes.as_bytes()),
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
}
