//! 构建输入：一条词、它的音节 id 序列、相对权重。
use lingxi_pinyin::syllable_id;

use crate::error::Error;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    pub syllables: Vec<u16>,
    pub text: String,
    pub weight: u32,
}

impl Entry {
    pub fn new(text: &str, pinyin: &str, weight: u32) -> Result<Entry, Error> {
        Ok(Entry {
            syllables: parse_pinyin(pinyin)?,
            text: text.to_string(),
            weight,
        })
    }
}

/// 已经算好对数概率的条目：`lx-build pack` 的输出、`from_scored` 的输入。
#[derive(Clone, Debug, PartialEq)]
pub struct ScoredEntry {
    pub syllables: Vec<u16>,
    pub text: String,
    pub logp: f32,
    pub flags: u8,
}

/// 空格分隔的音节串 → id 序列；任何一个音节不认识就整体失败。
pub fn parse_pinyin(pinyin: &str) -> Result<Vec<u16>, Error> {
    pinyin
        .split_whitespace()
        .map(|s| syllable_id(s).ok_or_else(|| Error::InvalidSyllable(s.to_string())))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_pinyin() {
        assert_eq!(parse_pinyin("hao de").unwrap(), vec![119, 63]);
        assert_eq!(parse_pinyin("  ni  ").unwrap(), vec![221]);
        assert!(parse_pinyin("").unwrap().is_empty());
        assert!(matches!(parse_pinyin("hao xx"), Err(Error::InvalidSyllable(s)) if s == "xx"));
    }
}
