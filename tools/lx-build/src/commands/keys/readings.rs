//! 版本 1 的规范读音标注；解析后再逐行验证，错误不能降级为词库推断。
use crate::error::{Error, Result, read_to_string};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReadingFile {
    pub schema_version: u32,
    pub rows: Vec<ReadingRow>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReadingRow {
    pub data_row: usize,
    pub sentence: String,
    pub syllables: Vec<String>,
    pub canonical_quanpin: String,
    pub canonical_xiaohe: String,
    pub tags: Vec<String>,
    pub source: String,
}

pub struct InputRow {
    pub data_row: usize,
    pub sentence: String,
}

pub fn input_rows(src: &str) -> Vec<InputRow> {
    src.lines()
        .filter(|line| !line.trim().is_empty() && !line.trim_start().starts_with('#'))
        .enumerate()
        .map(|(i, line)| InputRow {
            data_row: i + 1,
            sentence: line.split('\t').next().unwrap_or("").trim().to_string(),
        })
        .collect()
}

pub fn load(path: &Path) -> Result<ReadingFile> {
    let file: ReadingFile = serde_json::from_str(&read_to_string(path)?)
        .map_err(|e| Error::Invalid(format!("{}: {e}", path.display())))?;
    if file.schema_version != 1 {
        return Err(Error::Invalid(format!(
            "unsupported reading schema {}",
            file.schema_version
        )));
    }
    Ok(file)
}

impl ReadingFile {
    pub fn validate_rows(&self, rows: &[InputRow]) -> Result<Vec<Vec<u16>>> {
        let mut index = BTreeMap::new();
        for row in &self.rows {
            if row.data_row == 0 || index.insert(row.data_row, row).is_some() {
                return Err(Error::Invalid(format!(
                    "duplicate or zero reading row {}",
                    row.data_row
                )));
            }
        }
        if index.len() != rows.len() {
            return Err(Error::Invalid("readings must cover every data row".into()));
        }
        rows.iter()
            .map(|input| {
                let row = index.get(&input.data_row).ok_or_else(|| {
                    Error::Invalid(format!("missing reading row {}", input.data_row))
                })?;
                row.validate(input)
            })
            .collect()
    }
}

impl ReadingRow {
    fn validate(&self, input: &InputRow) -> Result<Vec<u16>> {
        if self.sentence != input.sentence || self.syllables.is_empty() {
            return Err(Error::Invalid(format!(
                "reading sentence mismatch/empty at data row {}",
                input.data_row
            )));
        }
        if !matches!(self.source.as_str(), "manual" | "legacy-keys")
            || self.tags.iter().any(|tag| tag.is_empty())
        {
            return Err(Error::Invalid(format!(
                "invalid reading metadata at data row {}",
                input.data_row
            )));
        }
        let ids = self
            .syllables
            .iter()
            .map(|s| {
                lingxi_pinyin::syllable_id(s).ok_or_else(|| {
                    Error::Invalid(format!(
                        "unknown syllable {s} at data row {}",
                        input.data_row
                    ))
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let encoded =
            super::encode(&ids).ok_or_else(|| Error::Invalid("unencodable reading".into()))?;
        if encoded
            != (
                self.canonical_quanpin.clone(),
                self.canonical_xiaohe.clone(),
            )
        {
            return Err(Error::Invalid(format!(
                "canonical encoding mismatch at data row {}",
                input.data_row
            )));
        }
        Ok(ids)
    }
}
