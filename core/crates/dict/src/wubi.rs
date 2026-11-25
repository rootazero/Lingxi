//! Standalone Wubi 86 snapshots. The sole section, `W86T`, contains a
//! little-endian u16 version (1), u16 scheme (86), and u32 row count.
//! Each row is a u8 code byte length, u32 text byte length, u32 weight,
//! then the code and text bytes, with no padding or trailing bytes.
//! Codes are 1–4 ASCII letters in a–y; texts are nonempty UTF-8.
use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::mem::size_of;
use std::ops::Range;
use std::path::Path;

use format::{Container, Header, Kind, Writer};

const TAG: [u8; 4] = *b"W86T";
const VERSION: u16 = 1;
const SCHEME: u16 = 86;
const MIN_ROW_BYTES: usize = 11;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wubi86Row {
    pub code: String,
    pub text: String,
    pub weight: u32,
}

#[derive(Debug, thiserror::Error)]
pub enum Wubi86Error {
    #[error(transparent)]
    Format(#[from] format::Error),
    #[error("invalid W86T: {0}")]
    Invalid(&'static str),
}

// Limit both on-wire bytes and retained payload (not allocator bookkeeping
// or transient sort/hash scratch). A section occupies at most 32 MiB; the
// file allowance adds only the aligned header plus one directory entry.
const MAX_SECTION_BYTES: usize = 32 * 1024 * 1024;
const BODY_START: usize =
    (format::HEADER_LEN + format::SECTION_ENTRY_LEN).next_multiple_of(format::ALIGN);
const MAX_FILE_BYTES: usize = BODY_START + MAX_SECTION_BYTES;
const MAX_SNAPSHOT_BYTES: usize = 64 * 1024 * 1024;

type PrefixRange = (u16, Range<u32>);
type PackedPrefix = (Box<[PrefixRange]>, Box<[u32]>);
type WireRow<'a> = (&'a str, &'a str, u32);

#[derive(Debug)]
pub struct Wubi86Table {
    rows: Box<[Wubi86Row]>,
    prefix_ranges: Box<[PrefixRange]>,
    prefix_indices: Box<[u32]>,
}

impl Wubi86Table {
    pub fn encode(rows: &[Wubi86Row], build_id: u64) -> Result<Vec<u8>, Wubi86Error> {
        let mut canonical: Vec<WireRow<'_>> = Vec::new();
        let mut positions = HashMap::new();
        let mut section_size = 8;
        let mut snapshot_size = size_of::<Self>();
        for row in rows {
            let (code, text) = (row.code.as_str(), row.text.as_str());
            validate(code, text)?;
            let index = positions.entry((code, text)).or_insert(canonical.len());
            if *index == canonical.len() {
                let strings = code
                    .len()
                    .checked_add(text.len())
                    .ok_or(Wubi86Error::Invalid("string size overflow"))?;
                charge(&mut section_size, 9, MAX_SECTION_BYTES)?;
                charge(&mut section_size, strings, MAX_SECTION_BYTES)?;
                charge_row(&mut snapshot_size, code, text)?;
                canonical.push((code, text, row.weight));
            } else {
                canonical[*index].2 = canonical[*index].2.max(row.weight);
            }
        }
        // Verify the same retained index budget as the loader before emitting.
        let mut grouped = canonical.clone();
        grouped.sort_by_key(|&(code, _, _)| code);
        build_prefix(&grouped, snapshot_size)?;
        let count = index_u32(canonical.len())?;
        let mut section = Vec::with_capacity(section_size);
        section.extend_from_slice(&VERSION.to_le_bytes());
        section.extend_from_slice(&SCHEME.to_le_bytes());
        section.extend_from_slice(&count.to_le_bytes());
        for (code, text, weight) in canonical {
            section.push(code.len() as u8);
            section.extend_from_slice(&index_u32(text.len())?.to_le_bytes());
            section.extend_from_slice(&weight.to_le_bytes());
            section.extend_from_slice(code.as_bytes());
            section.extend_from_slice(text.as_bytes());
        }
        let mut writer = Writer::new(Kind::Wubi86, build_id, 0);
        writer.add_bytes(TAG, section);
        Ok(writer.finish())
    }

    pub fn open(path: &Path) -> Result<Self, Wubi86Error> {
        Self::from_container(&Container::open_checked(path, check_header)?)
    }

    /// Compare the decoded payload on the adoption path, never during key handling.
    pub fn same_rows(&self, other: &Self) -> bool {
        // Prefix indices are deterministic derivatives of the same grouped rows.
        self.rows == other.rows
    }

    pub fn from_bytes(bytes: Vec<u8>) -> Result<Self, Wubi86Error> {
        Self::from_container(&Container::from_vec_checked(bytes, check_header)?)
    }

    fn from_container(container: &Container) -> Result<Self, Wubi86Error> {
        let mut bytes = container.require(TAG)?;
        charge(&mut 0, bytes.len(), MAX_SECTION_BYTES)?;
        if u16::from_le_bytes(take_array(&mut bytes)?) != VERSION
            || u16::from_le_bytes(take_array(&mut bytes)?) != SCHEME
        {
            return Err(Wubi86Error::Invalid("version or scheme"));
        }
        let count = read_u32(&mut bytes)? as usize;
        if count > bytes.len() / MIN_ROW_BYTES {
            return Err(Wubi86Error::Invalid("row count exceeds section capacity"));
        }
        let mut canonical: Vec<WireRow<'_>> = Vec::new();
        let mut positions = HashMap::new();
        let mut snapshot_size = size_of::<Self>();
        for _ in 0..count {
            let [code_len] = take_array(&mut bytes)?;
            let text_len = read_u32(&mut bytes)? as usize;
            let weight = read_u32(&mut bytes)?;
            let code = read_str(&mut bytes, usize::from(code_len))?;
            let text = read_str(&mut bytes, text_len)?;
            validate(code, text)?;
            let index = positions.entry((code, text)).or_insert(canonical.len());
            if *index == canonical.len() {
                charge_row(&mut snapshot_size, code, text)?;
                canonical.push((code, text, weight));
            } else {
                canonical[*index].2 = canonical[*index].2.max(weight);
            }
        }
        if !bytes.is_empty() {
            return Err(Wubi86Error::Invalid("trailing section bytes"));
        }
        Self::pack(canonical, snapshot_size)
    }

    fn pack(mut rows: Vec<WireRow<'_>>, snapshot_size: usize) -> Result<Self, Wubi86Error> {
        // Stable code grouping gives exact contiguous slices in source order.
        rows.sort_by_key(|&(code, _, _)| code);
        let (prefix_ranges, prefix_indices) = build_prefix(&rows, snapshot_size)?;
        let rows = rows
            .into_iter()
            .map(|(code, text, weight)| Wubi86Row {
                code: code.to_owned(),
                text: text.to_owned(),
                weight,
            })
            .collect();
        Ok(Self {
            rows,
            prefix_ranges,
            prefix_indices,
        })
    }

    pub fn is_empty(&self) -> bool {
        self.rows.is_empty()
    }

    pub fn exact(&self, code: &str) -> &[Wubi86Row] {
        let start = self.rows.partition_point(|row| row.code.as_str() < code);
        let end = self.rows.partition_point(|row| row.code.as_str() <= code);
        &self.rows[start..end]
    }

    pub fn prefix(&self, code: &str) -> impl ExactSizeIterator<Item = &Wubi86Row> {
        let range = prefix_key(code)
            .and_then(|key| {
                self.prefix_ranges
                    .binary_search_by_key(&key, |entry| entry.0)
                    .ok()
            })
            .map(|index| &self.prefix_ranges[index].1);
        let indices = range.map_or(&[][..], |range| {
            &self.prefix_indices[range.start as usize..range.end as usize]
        });
        indices.iter().map(|&index| &self.rows[index as usize])
    }
}

fn check_header(header: &Header, len: usize) -> Result<(), Wubi86Error> {
    charge(&mut 0, len, MAX_FILE_BYTES)?;
    if header.kind() != Kind::Wubi86 || header.syllable_hash.get() != 0 {
        return Err(Wubi86Error::Invalid("container kind or syllable hash"));
    }
    if header.section_count.get() != 1 {
        return Err(Wubi86Error::Invalid("expected exactly one section"));
    }
    Ok(())
}

fn charge(used: &mut usize, bytes: usize, limit: usize) -> Result<(), Wubi86Error> {
    *used = used
        .checked_add(bytes)
        .filter(|&total| total <= limit)
        .ok_or(Wubi86Error::Invalid("byte budget exceeded"))?;
    Ok(())
}

fn charge_row(used: &mut usize, code: &str, text: &str) -> Result<(), Wubi86Error> {
    for bytes in [size_of::<Wubi86Row>(), code.len(), text.len()] {
        charge(used, bytes, MAX_SNAPSHOT_BYTES)?;
    }
    Ok(())
}

fn index_u32(index: usize) -> Result<u32, Wubi86Error> {
    u32::try_from(index).map_err(|_| Wubi86Error::Invalid("index overflow"))
}

// Nonzero base-26 digits preserve the prefix length without a stored string.
fn prefix_key(code: &str) -> Option<u16> {
    if !(1..=3).contains(&code.len()) {
        return None;
    }
    code.bytes().try_fold(0, |key, b| {
        (b'a'..=b'y')
            .contains(&b)
            .then(|| key * 26 + u16::from(b - b'a' + 1))
    })
}

fn build_prefix(rows: &[WireRow<'_>], mut used: usize) -> Result<PackedPrefix, Wubi86Error> {
    let mut ranked: Vec<_> = (0..rows.len()).collect();
    // Stable sort keeps the grouped code and source order for equal weight.
    ranked.sort_by_key(|&index| Reverse(rows[index].2));
    let mut buckets: BTreeMap<u16, (HashSet<&str>, Vec<u32>)> = BTreeMap::new();
    for index in ranked {
        let (code, text, _) = rows[index];
        for len in 1..code.len() {
            let key = prefix_key(&code[..len]).ok_or(Wubi86Error::Invalid("invalid prefix"))?;
            let (seen, indices) = buckets.entry(key).or_default();
            if seen.insert(text) {
                if indices.is_empty() {
                    charge(&mut used, size_of::<PrefixRange>(), MAX_SNAPSHOT_BYTES)?;
                }
                charge(&mut used, size_of::<u32>(), MAX_SNAPSHOT_BYTES)?;
                indices.push(index_u32(index)?);
            }
        }
    }
    let mut ranges = Vec::with_capacity(buckets.len());
    let mut packed = Vec::new();
    for (key, (_, indices)) in buckets {
        let start = index_u32(packed.len())?;
        packed.extend(indices);
        ranges.push((key, start..index_u32(packed.len())?));
    }
    Ok((ranges.into_boxed_slice(), packed.into_boxed_slice()))
}

fn validate(code: &str, text: &str) -> Result<(), Wubi86Error> {
    if !(1..=4).contains(&code.len()) || !code.bytes().all(|byte| (b'a'..=b'y').contains(&byte)) {
        return Err(Wubi86Error::Invalid("invalid code"));
    }
    if text.is_empty() {
        return Err(Wubi86Error::Invalid("empty text"));
    }
    Ok(())
}

fn take_array<const N: usize>(bytes: &mut &[u8]) -> Result<[u8; N], Wubi86Error> {
    let (value, rest) = bytes
        .split_first_chunk()
        .ok_or(Wubi86Error::Invalid("truncated field"))?;
    *bytes = rest;
    Ok(*value)
}

fn read_u32(bytes: &mut &[u8]) -> Result<u32, Wubi86Error> {
    Ok(u32::from_le_bytes(take_array(bytes)?))
}

fn read_str<'a>(bytes: &mut &'a [u8], len: usize) -> Result<&'a str, Wubi86Error> {
    let (value, rest) = bytes
        .split_at_checked(len)
        .ok_or(Wubi86Error::Invalid("truncated string"))?;
    *bytes = rest;
    std::str::from_utf8(value).map_err(|_| Wubi86Error::Invalid("invalid UTF-8"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn budgets_reject_one_byte_past_limit_and_checked_overflow() -> Result<(), Wubi86Error> {
        let header = Header::new(Kind::Wubi86, 1, 1, 0);
        check_header(&header, MAX_FILE_BYTES)?;
        assert!(check_header(&header, MAX_FILE_BYTES + 1).is_err());
        let mut section = MAX_SECTION_BYTES - 1;
        charge(&mut section, 1, MAX_SECTION_BYTES)?;
        assert!(charge(&mut section, 1, MAX_SECTION_BYTES).is_err());
        let mut maximum = usize::MAX;
        assert!(charge(&mut maximum, 1, usize::MAX).is_err());
        let mut used = MAX_SNAPSHOT_BYTES - size_of::<Wubi86Row>() - 2;
        charge_row(&mut used, "a", "X")?;
        assert_eq!(used, MAX_SNAPSHOT_BYTES);
        assert!(charge_row(&mut used, "a", "X").is_err());
        let index_bytes = size_of::<PrefixRange>() + size_of::<u32>();
        assert!(build_prefix(&[("aa", "X", 1)], MAX_SNAPSHOT_BYTES - index_bytes).is_ok());
        assert!(build_prefix(&[("aa", "X", 1)], MAX_SNAPSHOT_BYTES - index_bytes + 1).is_err());
        Ok(())
    }
}
