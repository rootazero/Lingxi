//! Standalone Wubi 86 snapshots. The sole section, `W86T`, contains a
//! little-endian u16 version (1), u16 scheme (86), and u32 row count.
//! Each row is a u8 code byte length, u32 text byte length, u32 weight,
//! then the code and text bytes, with no padding or trailing bytes.
//! Codes are 1–4 lowercase ASCII letters; texts are nonempty UTF-8.
use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};
use std::path::Path;

use format::{Container, Kind, Writer};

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

#[derive(Debug)]
pub struct Wubi86Table {
    exact: HashMap<String, Vec<Wubi86Row>>,
    prefix: HashMap<String, Vec<Wubi86Row>>,
}

impl Wubi86Table {
    pub fn encode(rows: &[Wubi86Row], build_id: u64) -> Result<Vec<u8>, Wubi86Error> {
        let count = u32::try_from(rows.len()).map_err(|_| Wubi86Error::Invalid("row count"))?;
        let mut section = Vec::new();
        section.extend_from_slice(&VERSION.to_le_bytes());
        section.extend_from_slice(&SCHEME.to_le_bytes());
        section.extend_from_slice(&count.to_le_bytes());
        for row in rows {
            validate(&row.code, &row.text)?;
            let len =
                u32::try_from(row.text.len()).map_err(|_| Wubi86Error::Invalid("text length"))?;
            section.push(row.code.len() as u8);
            section.extend_from_slice(&len.to_le_bytes());
            section.extend_from_slice(&row.weight.to_le_bytes());
            section.extend_from_slice(row.code.as_bytes());
            section.extend_from_slice(row.text.as_bytes());
        }
        let mut writer = Writer::new(Kind::Wubi86, build_id, 0);
        writer.add_bytes(TAG, section);
        Ok(writer.finish())
    }

    pub fn open(path: &Path) -> Result<Self, Wubi86Error> {
        Self::from_container(&Container::open(path)?)
    }

    pub fn from_bytes(bytes: Vec<u8>) -> Result<Self, Wubi86Error> {
        Self::from_container(&Container::from_vec(bytes)?)
    }

    fn from_container(container: &Container) -> Result<Self, Wubi86Error> {
        if container.header().kind() != Kind::Wubi86 || container.header().syllable_hash.get() != 0
        {
            return Err(Wubi86Error::Invalid("container kind or syllable hash"));
        }
        // The generic reader checks bounds/alignment; exactly one section also
        // rules out duplicate tags, extra sections and inter-section overlaps.
        if container.sections().len() != 1 {
            return Err(Wubi86Error::Invalid("expected exactly one section"));
        }
        let mut bytes = container.require(TAG)?;
        if u16::from_le_bytes(take_array(&mut bytes)?) != VERSION
            || u16::from_le_bytes(take_array(&mut bytes)?) != SCHEME
        {
            return Err(Wubi86Error::Invalid("version or scheme"));
        }
        let count = read_u32(&mut bytes)? as usize;
        if count > bytes.len() / MIN_ROW_BYTES {
            return Err(Wubi86Error::Invalid("row count exceeds section capacity"));
        }
        let mut exact: HashMap<String, Vec<Wubi86Row>> = HashMap::new();
        let mut positions = HashMap::new();
        for _ in 0..count {
            let [code_len] = take_array(&mut bytes)?;
            let text_len = read_u32(&mut bytes)? as usize;
            let weight = read_u32(&mut bytes)?;
            let code = read_str(&mut bytes, usize::from(code_len))?;
            let text = read_str(&mut bytes, text_len)?;
            validate(code, text)?;
            let bucket = exact.entry(code.to_owned()).or_default();
            let index = positions.entry((code, text)).or_insert(bucket.len());
            if *index == bucket.len() {
                bucket.push(Wubi86Row {
                    code: code.to_owned(),
                    text: text.to_owned(),
                    weight,
                });
            } else {
                bucket[*index].weight = bucket[*index].weight.max(weight);
            }
        }
        if !bytes.is_empty() {
            return Err(Wubi86Error::Invalid("trailing section bytes"));
        }

        // Each normalized row contributes to at most three strict prefix
        // buckets. Stable sorting preserves source order within the same code.
        let mut ranked: Vec<_> = exact.values().flatten().collect();
        ranked.sort_by_key(|row| (Reverse(row.weight), row.code.as_str()));
        let mut seen: HashMap<&str, HashSet<&str>> = HashMap::new();
        let mut prefix: HashMap<String, Vec<Wubi86Row>> = HashMap::new();
        for row in ranked {
            for len in 1..row.code.len() {
                let code = &row.code[..len];
                if seen.entry(code).or_default().insert(&row.text) {
                    prefix.entry(code.to_owned()).or_default().push(row.clone());
                }
            }
        }
        Ok(Self { exact, prefix })
    }

    pub fn exact(&self, code: &str) -> &[Wubi86Row] {
        self.exact.get(code).map_or(&[], Vec::as_slice)
    }

    pub fn prefix(&self, code: &str) -> &[Wubi86Row] {
        self.prefix.get(code).map_or(&[], Vec::as_slice)
    }
}

fn validate(code: &str, text: &str) -> Result<(), Wubi86Error> {
    if !(1..=4).contains(&code.len()) || !code.bytes().all(|byte| byte.is_ascii_lowercase()) {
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
