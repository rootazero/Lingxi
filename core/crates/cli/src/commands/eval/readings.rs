//! CLI 对规范读音协议的消费；与 lx-build 用共同数据文件验证契约。
use super::set::Case;
use pinyin::shuangpin::xiaohe::XIAOHE;
use pinyin::{BuiltinDoublePinyin, InputScheme, syllable, syllable_id};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Clone, Debug)]
pub(super) struct CanonicalReading {
    pub syllables: Vec<u16>,
    pub quanpin: String,
    pub xiaohe: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct File {
    schema_version: u32,
    rows: Vec<Row>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Row {
    data_row: usize,
    sentence: String,
    syllables: Vec<String>,
    canonical_quanpin: String,
    canonical_xiaohe: String,
    tags: Vec<String>,
    source: String,
}

pub(super) fn encode(ids: &[u16]) -> Option<(String, String)> {
    let mut q = String::new();
    let mut x = String::new();
    for &id in ids {
        q.push_str(syllable(id)?);
        let pair = XIAOHE.encode(id)?;
        x.push(char::from(pair[0]));
        x.push(char::from(pair[1]));
    }
    Some((q, x))
}

pub(super) fn encode_for_layout(ids: &[u16], scheme: &InputScheme) -> Option<String> {
    if matches!(scheme, InputScheme::QuanPin) {
        return ids.iter().map(|&id| syllable(id)).collect();
    }
    let table = BuiltinDoublePinyin::from_name(scheme.canonical_name()?)?.table();
    let mut keys = String::with_capacity(ids.len() * 2);
    for &id in ids {
        let pair = table.encode(id)?;
        if table.decode_pair(pair[0], pair[1]) != Some(id) {
            return None;
        }
        keys.extend(pair.map(char::from));
    }
    Some(keys)
}

pub(super) fn attach(path: &Path, cases: &mut [Case]) -> Result<(), Box<dyn std::error::Error>> {
    let file: File = serde_json::from_str(&std::fs::read_to_string(path)?)?;
    if file.schema_version != 1 || file.rows.len() != cases.len() {
        return Err("reading schema/coverage mismatch".into());
    }
    let mut index = BTreeMap::new();
    for row in file.rows {
        if row.data_row == 0 || index.insert(row.data_row, row).is_some() {
            return Err("duplicate/zero reading data row".into());
        }
    }
    for case in cases {
        let row = index
            .get(&case.data_row)
            .ok_or("missing reading data row")?;
        if row.sentence != case.sentence
            || row.syllables.is_empty()
            || !matches!(row.source.as_str(), "manual" | "legacy-keys")
            || row.tags.iter().any(|tag| tag.is_empty())
        {
            return Err(format!("invalid reading row {}", case.data_row).into());
        }
        let ids: Vec<u16> = row
            .syllables
            .iter()
            .map(|name| syllable_id(name).ok_or_else(|| format!("unknown syllable {name}")))
            .collect::<Result<_, _>>()?;
        if encode(&ids) != Some((row.canonical_quanpin.clone(), row.canonical_xiaohe.clone())) {
            return Err(
                format!("canonical encoding mismatch at data row {}", case.data_row).into(),
            );
        }
        case.canonical = Some(CanonicalReading {
            syllables: ids,
            quanpin: row.canonical_quanpin.clone(),
            xiaohe: row.canonical_xiaohe.clone(),
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unrepresentable_canonical_syllable() {
        let id = syllable_id("lo").unwrap();
        let scheme = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(encode_for_layout(&[id], &scheme), None);
        assert_eq!(
            encode_for_layout(&[id], &InputScheme::QuanPin).as_deref(),
            Some("lo")
        );
    }
}
