//! TSV 导入：`文本 \t 注音 \t 权重`，`#` 开头是注释，权重缺省 100。
use crate::dictionary::Dictionary;
use crate::entry::{Entry, parse_pinyin};
use crate::error::Error;

pub const DEFAULT_WEIGHT: u32 = 100;

pub fn parse_tsv(src: &str) -> Result<Vec<Entry>, Error> {
    let mut entries = Vec::new();
    for (index, raw) in src.lines().enumerate() {
        let line = raw.trim_end();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        entries.push(parse_line(line).map_err(|msg| Error::Parse {
            line: index + 1,
            msg,
        })?);
    }
    Ok(entries)
}

fn parse_line(line: &str) -> Result<Entry, String> {
    let mut columns = line.split('\t');
    let text = columns
        .next()
        .filter(|t| !t.is_empty())
        .ok_or("missing text")?;
    let pinyin = columns.next().ok_or("missing pinyin")?;
    let weight = match columns.next() {
        None | Some("") => DEFAULT_WEIGHT,
        Some(raw) => raw.parse().map_err(|_| format!("bad weight `{raw}`"))?,
    };
    let syllables = parse_pinyin(pinyin).map_err(|e| e.to_string())?;
    Ok(Entry {
        syllables,
        text: text.to_string(),
        weight,
    })
}

impl Dictionary {
    pub fn parse_tsv(src: &str) -> Result<Dictionary, Error> {
        Dictionary::from_entries(parse_tsv(src)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    #[test]
    fn parses_sample_dictionary() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        assert_eq!(dict.len(), 52);
        assert_eq!(dict.text(0), Some("啊")); // 键 [a] 排最前
    }

    #[test]
    fn default_weight_comments_and_blank_lines() {
        let entries = parse_tsv("# 注释\n\n你\tni\n").unwrap();
        assert_eq!(
            entries,
            vec![Entry {
                syllables: vec![221],
                text: "你".into(),
                weight: 100
            }]
        );
    }

    #[test]
    fn reports_line_numbers() {
        assert!(matches!(
            parse_tsv("你\tni\n好\tzzz\t1\n"),
            Err(Error::Parse { line: 2, .. })
        ));
        assert!(matches!(
            parse_tsv("你\n"),
            Err(Error::Parse { line: 1, .. })
        ));
        assert!(matches!(
            parse_tsv("你\tni\tabc\n"),
            Err(Error::Parse { line: 1, .. })
        ));
        assert!(matches!(
            parse_tsv("\tni\n"),
            Err(Error::Parse { line: 1, .. })
        ));
    }
}
