//! 无注音词的读音推导：短语表优先；否则按字取权重 ≥ 最高读音 5% 的读音做笛卡尔积，
//! 先验按各字权重乘积归一化，积大于 1 的打 AMBIGUOUS。
use std::path::Path;

use foldhash::HashMap;
use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::reading::{normalize_syllable, syllable_ids};
use crate::rime::RimeDict;

/// Rime 的规则：多音字里权重低于最高读音 5% 的读音不参与自动注音。
pub const MIN_READING_SHARE: f32 = 0.05;
/// 笛卡尔积的上限；超过时只留先验最高的这么多条。
pub const MAX_PRODUCT: usize = 32;
/// 每个文件打印坏行告警的上限；超过的部分汇总成一行。
const MAX_LINE_WARNINGS: usize = 20;

/// `add_fallback`/`PhraseTable::load`/`seed` 共用：跳过一行不能解析的内容时打一条 stderr 告警，
/// 超过 `MAX_LINE_WARNINGS` 条后只计数，`finish` 时补一行汇总。空行、整行注释不算坏行，不经过它。
pub(crate) struct SkippedLines<'a> {
    path: &'a Path,
    count: usize,
}

impl<'a> SkippedLines<'a> {
    pub(crate) fn new(path: &'a Path) -> SkippedLines<'a> {
        SkippedLines { path, count: 0 }
    }

    pub(crate) fn warn(&mut self, line: usize) {
        self.count += 1;
        if self.count <= MAX_LINE_WARNINGS {
            eprintln!(
                "warning: {}:{line}: skipped unparsable line",
                self.path.display()
            );
        }
    }

    pub(crate) fn finish(self) {
        if self.count > MAX_LINE_WARNINGS {
            eprintln!(
                "warning: {}: {} more unparsable lines skipped",
                self.path.display(),
                self.count - MAX_LINE_WARNINGS
            );
        }
    }
}

/// 空白或整行以 `#` 开头的注释：字表、短语表、种子表三种格式都拿它跳过表头/注释，不算坏行。
pub(crate) fn is_blank_or_comment(line: &str) -> bool {
    let trimmed = line.trim();
    trimmed.is_empty() || trimmed.starts_with('#')
}

#[derive(Default)]
pub struct CharTable {
    readings: HashMap<char, Vec<(u16, f32)>>,
}

impl CharTable {
    /// 同字同读音重复取最大权重；权重 0 按 1 计；套 5% 规则后先验按权重占比。
    pub fn from_weighted(rows: impl IntoIterator<Item = (char, u16, u32)>) -> CharTable {
        let mut raw: HashMap<char, Vec<(u16, u32)>> = HashMap::default();
        for (ch, syllable, weight) in rows {
            let list = raw.entry(ch).or_default();
            match list.iter_mut().find(|(s, _)| *s == syllable) {
                Some(existing) => existing.1 = existing.1.max(weight.max(1)),
                None => list.push((syllable, weight.max(1))),
            }
        }
        let readings = raw
            .into_iter()
            .map(|(ch, list)| (ch, finish_char(list)))
            .collect();
        CharTable { readings }
    }

    /// 从 Rime 字表（单字、有注音、有权重）建表。
    pub fn from_rime(dict: &RimeDict) -> CharTable {
        CharTable::from_weighted(dict.rows.iter().filter_map(|row| {
            let mut chars = row.text.chars();
            let ch = chars.next()?;
            if chars.next().is_some() {
                return None;
            }
            let ids = syllable_ids(row.code.as_deref()?).ok()?;
            match ids.as_slice() {
                [single] => Some((ch, *single, row.weight.unwrap_or(1))),
                _ => None,
            }
        }))
    }

    /// pinyin-data 格式（`U+4E00: yī,yí  # 一`）只补表里没有的字，各读音先验均分；返回补入的字数。
    /// 非空、非注释但解析不出来的行打印告警后跳过（每个文件最多 20 条，其余汇总一行）。
    pub fn add_fallback(&mut self, path: &Path) -> Result<usize> {
        let src = read_to_string(path)?;
        let mut added = 0;
        let mut skipped = SkippedLines::new(path);
        for (number, line) in src.lines().enumerate() {
            if is_blank_or_comment(line) {
                continue;
            }
            let Some((ch, names)) = parse_codepoint_line(line) else {
                skipped.warn(number + 1);
                continue;
            };
            if self.readings.contains_key(&ch) {
                continue;
            }
            let ids: Vec<u16> = names.iter().filter_map(|n| syllable_id(n)).collect();
            if ids.is_empty() {
                skipped.warn(number + 1);
                continue;
            }
            let share = 1.0 / ids.len() as f32;
            self.readings
                .insert(ch, ids.into_iter().map(|id| (id, share)).collect());
            added += 1;
        }
        skipped.finish();
        Ok(added)
    }

    pub fn get(&self, ch: char) -> Option<&[(u16, f32)]> {
        self.readings.get(&ch).map(Vec::as_slice)
    }

    /// 以 `self` 为准，只并入 `other` 里 `self` 没有的字。
    pub fn merge(mut self, other: CharTable) -> CharTable {
        for (ch, readings) in other.readings {
            self.readings.entry(ch).or_insert(readings);
        }
        self
    }

    pub fn len(&self) -> usize {
        self.readings.len()
    }

    /// clippy `len_without_is_empty` 的配对方法；没有调用方，只为满足该 lint 而留着。
    #[allow(dead_code)]
    pub fn is_empty(&self) -> bool {
        self.readings.is_empty()
    }
}

fn finish_char(mut list: Vec<(u16, u32)>) -> Vec<(u16, f32)> {
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    let top = list.first().map_or(1, |(_, w)| *w) as f32;
    let kept: Vec<(u16, u32)> = list
        .into_iter()
        .filter(|(_, w)| *w as f32 >= top * MIN_READING_SHARE)
        .collect();
    let total: f32 = kept.iter().map(|(_, w)| *w as f32).sum();
    kept.into_iter()
        .map(|(id, w)| (id, w as f32 / total))
        .collect()
}

/// `U+957F: cháng,zhǎng  # 长` → ('长', ["chang", "zhang"])；注释行与坏行 None。
pub fn parse_codepoint_line(line: &str) -> Option<(char, Vec<String>)> {
    let line = line.split('#').next()?.trim();
    let (code, readings) = line.split_once(':')?;
    let value = u32::from_str_radix(code.trim().strip_prefix("U+")?, 16).ok()?;
    let ch = char::from_u32(value)?;
    let names = readings
        .split(',')
        .filter_map(|r| normalize_syllable(r.trim()))
        .collect::<Vec<_>>();
    (!names.is_empty()).then_some((ch, names))
}

#[derive(Default)]
pub struct PhraseTable {
    map: HashMap<String, Vec<Vec<u16>>>,
}

impl PhraseTable {
    /// phrase-pinyin-data 格式：`中国: zhōng guó`，`#` 后是注释，同一词多行是多个读音。
    /// 音节数与字数不等、含未知音节的行打印告警后跳过（每个文件最多 20 条，其余汇总一行）。
    pub fn load(path: &Path) -> Result<PhraseTable> {
        let src = read_to_string(path)?;
        let mut map: HashMap<String, Vec<Vec<u16>>> = HashMap::default();
        let mut skipped = SkippedLines::new(path);
        for (number, raw) in src.lines().enumerate() {
            if is_blank_or_comment(raw) {
                continue;
            }
            let line = raw.split('#').next().unwrap_or("").trim();
            let Some((phrase, pinyin)) = line.split_once(':') else {
                skipped.warn(number + 1);
                continue;
            };
            let phrase = phrase.trim();
            let Ok(ids) = syllable_ids(pinyin) else {
                skipped.warn(number + 1);
                continue;
            };
            if ids.len() != phrase.chars().count() {
                skipped.warn(number + 1);
                continue;
            }
            let list = map.entry(phrase.to_string()).or_default();
            if !list.contains(&ids) {
                list.push(ids);
            }
        }
        skipped.finish();
        Ok(PhraseTable { map })
    }

    pub fn get(&self, text: &str) -> Option<&[Vec<u16>]> {
        self.map.get(text).map(Vec::as_slice)
    }

    pub fn len(&self) -> usize {
        self.map.len()
    }

    /// clippy `len_without_is_empty` 的配对方法；没有调用方，只为满足该 lint 而留着。
    #[allow(dead_code)]
    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }
}

pub struct Inferred {
    pub readings: Vec<(Vec<u16>, f32)>,
    pub flags: u8,
}

/// 推导 `text` 的读音；任一字不在字表且短语表也没有时返回 None。
pub fn infer(text: &str, chars: &CharTable, phrases: Option<&PhraseTable>) -> Option<Inferred> {
    if text.is_empty() {
        return None;
    }
    if let Some(list) = phrases.and_then(|p| p.get(text)) {
        let share = 1.0 / list.len() as f32;
        let flags = FLAG_INFERRED | if list.len() > 1 { FLAG_AMBIGUOUS } else { 0 };
        return Some(Inferred {
            readings: list.iter().map(|ids| (ids.clone(), share)).collect(),
            flags,
        });
    }
    let mut combos: Vec<(Vec<u16>, f32)> = vec![(Vec::new(), 1.0)];
    for ch in text.chars() {
        let options = chars.get(ch)?;
        let mut next = Vec::with_capacity(combos.len() * options.len());
        for (prefix, prior) in &combos {
            for (id, share) in options {
                let mut ids = prefix.clone();
                ids.push(*id);
                next.push((ids, prior * share));
            }
        }
        if next.len() > MAX_PRODUCT {
            next.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
            next.truncate(MAX_PRODUCT);
        }
        combos = next;
    }
    let total: f32 = combos.iter().map(|c| c.1).sum();
    for combo in &mut combos {
        combo.1 /= total;
    }
    let flags = FLAG_INFERRED | if combos.len() > 1 { FLAG_AMBIGUOUS } else { 0 };
    Some(Inferred {
        readings: combos,
        flags,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};
    use lingxi_pinyin::syllable_id;

    fn id(name: &str) -> u16 {
        syllable_id(name).unwrap()
    }

    fn chars() -> CharTable {
        CharTable::from_weighted([
            ('的', id("de"), 9900),
            ('的', id("di"), 100),
            ('长', id("chang"), 50),
            ('长', id("zhang"), 50),
            ('大', id("da"), 100),
            ('好', id("hao"), 100),
            ('了', id("le"), 1000),
            ('了', id("liao"), 10),
            ('零', id("ling"), 0),
        ])
    }

    #[test]
    fn five_percent_rule_and_priors() {
        let table = chars();
        assert_eq!(table.len(), 6);
        assert_eq!(table.get('的'), Some(&[(id("de"), 1.0)][..]));
        let chang = table.get('长').unwrap();
        assert_eq!(chang.len(), 2);
        assert!((chang[0].1 - 0.5).abs() < 1e-6);
        assert_eq!(table.get('了').unwrap().len(), 1);
        assert_eq!(table.get('零'), Some(&[(id("ling"), 1.0)][..])); // 权重 0 按 1 计
        assert_eq!(table.get('X'), None);
    }

    #[test]
    fn infers_products_phrases_and_unknowns() {
        let table = chars();
        let inferred = infer("长大", &table, None).unwrap();
        assert_eq!(inferred.flags, FLAG_INFERRED | FLAG_AMBIGUOUS);
        assert_eq!(inferred.readings.len(), 2);
        assert!((inferred.readings[0].1 - 0.5).abs() < 1e-6);
        assert_eq!(inferred.readings[0].0, vec![id("chang"), id("da")]);

        let single = infer("好了", &table, None).unwrap();
        assert_eq!(single.flags, FLAG_INFERRED);
        assert_eq!(single.readings, vec![(vec![id("hao"), id("le")], 1.0)]);

        assert!(infer("好X", &table, None).is_none());
        assert!(infer("", &table, None).is_none());
    }

    #[test]
    fn phrase_table_overrides_product() {
        let table = chars();
        let fixtures = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let phrases = PhraseTable::load(&fixtures.join("phrases.txt")).unwrap();
        assert_eq!(phrases.len(), 3);
        let inferred = infer("长大", &table, Some(&phrases)).unwrap();
        assert_eq!(inferred.flags, FLAG_INFERRED);
        assert_eq!(inferred.readings, vec![(vec![id("zhang"), id("da")], 1.0)]);
        assert_eq!(phrases.get("好了"), Some(&[vec![id("hao"), id("le")]][..]));
    }

    #[test]
    fn product_is_capped_and_renormalised() {
        let table = CharTable::from_weighted((0..8).flat_map(|i| {
            let ch = char::from_u32(0x4E00 + i).unwrap();
            [(ch, id("a"), 100), (ch, id("e"), 100)]
        }));
        let text: String = (0..8)
            .map(|i| char::from_u32(0x4E00 + i).unwrap())
            .collect();
        let inferred = infer(&text, &table, None).unwrap();
        assert_eq!(inferred.readings.len(), MAX_PRODUCT);
        let total: f32 = inferred.readings.iter().map(|r| r.1).sum();
        assert!((total - 1.0).abs() < 1e-4);
    }

    #[test]
    fn fallback_file_adds_only_missing_chars() {
        let mut table = chars();
        let fixtures = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let added = table.add_fallback(&fixtures.join("chars.txt")).unwrap();
        assert_eq!(added, 2); // 你、高
        assert_eq!(table.get('的').unwrap().len(), 1); // 已有的不覆盖
        assert_eq!(table.get('你'), Some(&[(id("ni"), 1.0)][..]));
    }

    #[test]
    fn phrase_table_multiple_readings_are_ambiguous() {
        let table = chars();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("phrases.txt");
        std::fs::write(&path, "重重: chong chong\n重重: zhong zhong\n").unwrap();
        let phrases = PhraseTable::load(&path).unwrap();
        let inferred = infer("重重", &table, Some(&phrases)).unwrap();
        assert_eq!(inferred.flags, FLAG_INFERRED | FLAG_AMBIGUOUS);
        assert_eq!(inferred.readings.len(), 2);
        for (_, prior) in &inferred.readings {
            assert!((prior - 0.5).abs() < 1e-6);
        }
    }

    #[test]
    fn add_fallback_skips_malformed_lines() {
        let mut table = CharTable::default();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("chars.txt");
        std::fs::write(&path, "# comment\nU+4E2D: zhong  # 中\nnot a valid line\n").unwrap();
        let added = table.add_fallback(&path).unwrap();
        assert_eq!(added, 1);
        assert_eq!(table.get('中'), Some(&[(id("zhong"), 1.0)][..]));
    }

    #[test]
    fn phrase_table_load_skips_malformed_lines() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("phrases.txt");
        std::fs::write(&path, "# comment\n你好: ni hao\nnot a valid line\n").unwrap();
        let phrases = PhraseTable::load(&path).unwrap();
        assert_eq!(phrases.len(), 1);
        assert_eq!(phrases.get("你好"), Some(&[vec![id("ni"), id("hao")]][..]));
    }

    #[test]
    fn parses_codepoint_lines() {
        assert_eq!(
            parse_codepoint_line("U+957F: cháng,zhǎng  # 长"),
            Some(('长', vec!["chang".to_string(), "zhang".to_string()]))
        );
        assert_eq!(parse_codepoint_line("# comment"), None);
        assert_eq!(parse_codepoint_line("U+ZZZZ: a"), None);
    }
}
