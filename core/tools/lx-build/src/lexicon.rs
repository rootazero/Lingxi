//! 类别词表合并：基础词表 + 类别词表（文本、类别）→ 合并词表与独立的类别层词表。
//!
//! 基础词表是唯一事实源：类别词表里的词若基础词表已有，内容一律不动（读音、权重、先验
//! 仍是基础词表的），只给它补上 `FLAG_CATEGORY`——「基础 ⊂ 类别」要求这个词在类别层里
//! 也在，只是不该由类别词表改写它。`--base-flag` 另外给基础词表的每一行打层级位（基础
//! 词库当 base 时用 `basic`）。其余词按「短语表整词命中 → 逐字主读音」的顺序取读音：
//! 短语表命中的是词本身的读音（不是推出来的），逐字主读音是推出来的（打 `FLAG_INFERRED`）。
//! 两种来源的条目都打 `FLAG_CATEGORY`，标明它属于类别层而不是综合层。
//!
//! 词表数据只进词表文件与 `--samples`；`--report` 只写统计数字与新增词，绝不写基础词表
//! 的任何文本、读音或权重（基础词表当前是 rime-wanxiang 派生，受其上游许可约束）。
use std::collections::HashSet;
use std::path::Path;

use dict::{FLAG_CATEGORY, FLAG_INFERRED};

use crate::error::{Result, parse_error};
use crate::infer::PhraseTable;
use crate::primary::Primaries;
use crate::seed::SEED_WEIGHT;
use crate::vocab::{VocabEntry, check_entry};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LexiconStats {
    /// 类别词表文件读到的行数。
    pub input_lines: usize,
    /// 去重后的唯一词数。
    pub unique_words: usize,
    /// 基础词表已有、因而不新增条目、只补 `FLAG_CATEGORY` 的词数。
    pub tagged_in_base: usize,
    /// 短语表整词命中而新增的条目数。
    pub from_phrases: usize,
    /// 逐字主读音推得而新增的条目数。
    pub inferred: usize,
    /// 找不到读音而丢弃的词数。
    pub no_reading: usize,
    /// 新增条目总数（= `from_phrases` + `inferred`）。
    pub added: usize,
}

/// 合并结果：新增条目与找不到读音的新词。
pub struct Lexicon {
    /// 新增条目，按文本的 UTF-8 字节升序。
    pub entries: Vec<VocabEntry>,
    /// 找不到读音的新词，按首次出现顺序。
    pub unresolved: Vec<String>,
}

/// 读类别词表：每行 `文本<TAB>类别`（类别是逗号分隔的类别 id，本工具不用）。
///
/// 返回按首次出现顺序的唯一文本；同一词出现在多行时只留一条——去重按文本，与类别无关。
///
/// 行格式不对（没类别列、多出第三列、文本为空）一律硬报错退出，**不**允许部分导入：
/// 上游格式一改（比如加一列）就会整张表静默丢掉，产物少一整批词而没人发现。错误信息带
/// 行号与原始行前 80 字符，定位到具体是哪一行。
pub fn parse_words(path: &Path, src: &str, stats: &mut LexiconStats) -> Result<Vec<String>> {
    let mut seen: HashSet<&str> = HashSet::new();
    let mut words: Vec<String> = Vec::new();
    for (index, raw) in src.lines().enumerate() {
        stats.input_lines += 1;
        // CRLF 与 vocab 词表一样硬报错：行尾 \r 会被切分器当成词的一部分，
        // 静默吃掉会让词表里多出一批带 \r 的词。
        if raw.contains('\r') {
            return Err(parse_error(
                path,
                index + 1,
                "file has CRLF (or lone CR) line endings; lexicon word files must use LF"
                    .to_string(),
            ));
        }
        let line = raw;
        let fields: Vec<&str> = line.split('\t').collect();
        let text = fields.first().copied().unwrap_or("").trim();
        let categories = fields.get(1);
        let extra = fields.get(2);
        // 类别列必须存在（内容忽略），第三列说明格式不对。
        if categories.is_none() || extra.is_some() || text.is_empty() {
            let head: String = raw.chars().take(80).collect();
            return Err(parse_error(
                path,
                index + 1,
                format!(
                    "malformed line: {} tab-separated fields (expected `text<TAB>categories`), got `{head}`",
                    fields.len()
                ),
            ));
        }
        if seen.insert(text) {
            words.push(text.to_string());
        }
    }
    stats.unique_words = words.len();
    Ok(words)
}

/// 合并：基础词表已有的一律不新增（内容不动，只补 `FLAG_CATEGORY`）；其余按短语表
/// 整词命中 → 逐字主读音取读音。
///
/// `base_flag` 非 0 时给基础词表的**每一行**置上该位（基础词库自己当 base 时传 `FLAG_BASIC`）。
/// 新条目权重 `SEED_WEIGHT`（100，与 seed 词表同值）、先验 1.0（每个词只有一条读音，
/// 同文本先验之和仍是 1）。
pub fn merge(
    base: &mut [VocabEntry],
    words: &[String],
    phrases: &PhraseTable,
    primaries: &Primaries,
    base_flag: u8,
    stats: &mut LexiconStats,
) -> Lexicon {
    let word_set: HashSet<&str> = words.iter().map(String::as_str).collect();
    // 先在不持有 base 借用的前提下算出「base 里已有的类别词」：只克隆命中的那些（≤ 词表
    // 行数），这样才能随后可变地遍历 base 打标记。
    let present: HashSet<String> = base
        .iter()
        .filter(|entry| word_set.contains(entry.text.as_str()))
        .map(|entry| entry.text.clone())
        .collect();
    // 基础词表已有的词：读音、权重、先验、既有的层级位都不动，只补类别位。
    for entry in base.iter_mut() {
        entry.flags |= base_flag;
        if present.contains(entry.text.as_str()) {
            entry.flags |= FLAG_CATEGORY;
        }
    }
    stats.tagged_in_base = present.len();
    let mut entries: Vec<VocabEntry> = Vec::new();
    let mut unresolved: Vec<String> = Vec::new();
    for word in words {
        if present.contains(word.as_str()) {
            continue;
        }
        match resolve(word, phrases, primaries) {
            Some((syllables, flags)) => {
                if flags & FLAG_INFERRED != 0 {
                    stats.inferred += 1;
                } else {
                    stats.from_phrases += 1;
                }
                entries.push(VocabEntry {
                    text: word.clone(),
                    syllables,
                    weight: SEED_WEIGHT,
                    prior: 1.0,
                    flags,
                });
            }
            None => {
                stats.no_reading += 1;
                unresolved.push(word.clone());
            }
        }
    }
    entries.sort_by(|a, b| a.text.as_bytes().cmp(b.text.as_bytes()));
    stats.added = entries.len();
    Lexicon {
        entries,
        unresolved,
    }
}

/// 一个词的读音与 flags：短语表整词命中优先（flags = `FLAG_CATEGORY`，不是推音），
/// 否则逐字取主读音（flags = `FLAG_CATEGORY | FLAG_INFERRED`）。任一字没有主读音，
/// 或读音过不了 `check_entry`（字数/音节数越界），都返回 None——这个词不产出条目。
fn resolve(word: &str, phrases: &PhraseTable, primaries: &Primaries) -> Option<(Vec<u16>, u8)> {
    if let Some(readings) = phrases.get(word)
        && let Some(ids) = readings.first()
    {
        let ids = ids.clone();
        return check_entry(word, &ids)
            .is_none()
            .then_some((ids, FLAG_CATEGORY));
    }
    let ids: Vec<u16> = word
        .chars()
        .map(|ch| primaries.get(ch))
        .collect::<Option<_>>()?;
    check_entry(word, &ids)
        .is_none()
        .then_some((ids, FLAG_CATEGORY | FLAG_INFERRED))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::reading::syllable_ids;
    use dict::FLAG_BASIC;

    fn primary_file(dir: &std::path::Path, content: &str) -> std::path::PathBuf {
        let path = dir.join("primary.txt");
        std::fs::write(&path, content).unwrap();
        path
    }

    fn phrase_file(dir: &std::path::Path, content: &str) -> std::path::PathBuf {
        let path = dir.join("phrases.txt");
        std::fs::write(&path, content).unwrap();
        path
    }

    fn primaries(dir: &std::path::Path, content: &str) -> Primaries {
        let path = primary_file(dir, content);
        Primaries::load(&path).unwrap().0
    }

    fn phrases(dir: &std::path::Path, content: &str) -> PhraseTable {
        let path = phrase_file(dir, content);
        PhraseTable::load(&path).unwrap()
    }

    fn base_entry(text: &str, pinyin: &str, weight: u32, prior: f32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: syllable_ids(pinyin).unwrap(),
            weight,
            prior,
            flags: 0,
        }
    }

    /// 测试用：源文本先落盘再解析（错误信息要带路径与行号）。
    fn parse_text(src: &str, stats: &mut LexiconStats) -> crate::error::Result<Vec<String>> {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("words.txt");
        std::fs::write(&path, src).unwrap();
        parse_words(&path, src, stats)
    }

    #[test]
    fn parse_words_dedups_by_text() {
        let mut stats = LexiconStats::default();
        let words = parse_text("编译\tit,chengyu\n编译\tit\n", &mut stats).unwrap();
        assert_eq!(words, vec!["编译".to_string()]);
        assert_eq!(stats.input_lines, 2);
        assert_eq!(stats.unique_words, 1);
    }

    /// 上游格式一变（缺列 / 多一列 / 空文本）就硬报错退出，不允许部分导入：一列错整表
    /// 被静默丢掉的话，产物少一整批类别词没人发现。
    #[test]
    fn malformed_lines_abort_instead_of_being_skipped() {
        for (src, line, fields) in [
            ("编译\tit\n缺列\n", 2, 1),
            ("多\t列\t多余\n", 1, 3),
            ("\tit\n", 1, 2),
        ] {
            let mut stats = LexiconStats::default();
            let err = parse_text(src, &mut stats).unwrap_err();
            let msg = err.to_string();
            assert!(msg.contains(&format!(":{line}:")), "{msg}");
            assert!(
                msg.contains(&format!("{fields} tab-separated fields")),
                "{msg}"
            );
        }
    }

    #[test]
    fn phrase_hit_keeps_its_own_reading_and_gets_category_flag() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "计算机: jì suàn jī\n");
        let prim = primaries(dir.path(), "U+8BA1: jì\n");
        let mut stats = LexiconStats::default();
        let words = parse_text("计算机\tit\n", &mut stats).unwrap();
        let result = merge(&mut [], &words, &table, &prim, 0, &mut stats);
        assert_eq!(result.entries.len(), 1);
        assert_eq!(result.entries[0].text, "计算机");
        assert_eq!(
            result.entries[0].syllables,
            syllable_ids("ji suan ji").unwrap()
        );
        assert_eq!(result.entries[0].flags, FLAG_CATEGORY);
        assert_eq!(result.entries[0].weight, SEED_WEIGHT);
        assert_eq!(result.entries[0].prior, 1.0);
        assert_eq!(stats.from_phrases, 1);
        assert_eq!(stats.inferred, 0);
        assert_eq!(stats.added, 1);
    }

    #[test]
    fn char_by_char_fallback_marks_inferred() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "");
        let prim = primaries(dir.path(), "U+4E2D: zhōng\nU+6587: wén\n");
        let mut stats = LexiconStats::default();
        let words = parse_text("中文\tit\n", &mut stats).unwrap();
        let result = merge(&mut [], &words, &table, &prim, 0, &mut stats);
        assert_eq!(result.entries.len(), 1);
        assert_eq!(
            result.entries[0].syllables,
            syllable_ids("zhong wen").unwrap()
        );
        assert_eq!(result.entries[0].flags, FLAG_CATEGORY | FLAG_INFERRED);
        assert_eq!(stats.inferred, 1);
        assert_eq!(stats.from_phrases, 0);
    }

    #[test]
    fn base_dictionary_wins_and_is_left_untouched() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "中文: zhōng wén\n");
        let prim = primaries(dir.path(), "U+4E2D: zhōng\nU+6587: wén\n");
        let mut base = vec![base_entry("中文", "zhong wen", 9000, 1.0)];
        let mut stats = LexiconStats::default();
        let words = parse_text("中文\tit\n", &mut stats).unwrap();
        let result = merge(&mut base, &words, &table, &prim, 0, &mut stats);
        assert!(result.entries.is_empty());
        assert_eq!(stats.tagged_in_base, 1);
        assert_eq!(stats.added, 0);
        // 基础条目的内容原样保留：读音、权重、先验都不动，只多出类别位。
        assert_eq!(base[0].weight, 9000);
        assert_eq!(base[0].prior, 1.0);
        assert_eq!(base[0].flags, FLAG_CATEGORY);
        assert_eq!(base[0].syllables, syllable_ids("zhong wen").unwrap());
    }

    #[test]
    fn every_reading_of_a_base_word_gets_the_category_flag() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "");
        let prim = primaries(dir.path(), "");
        let mut base = vec![
            base_entry("长", "chang", 90, 0.9),
            base_entry("长", "zhang", 10, 0.1),
            base_entry("短", "duan", 50, 1.0),
        ];
        let mut stats = LexiconStats::default();
        let words = parse_text("长\tit\n", &mut stats).unwrap();
        let result = merge(&mut base, &words, &table, &prim, 0, &mut stats);
        assert!(result.entries.is_empty());
        // 两个读音都打上位，「短」不动。
        assert_eq!(base[0].flags, FLAG_CATEGORY);
        assert_eq!(base[1].flags, FLAG_CATEGORY);
        assert_eq!(base[2].flags, 0);
        assert_eq!(stats.tagged_in_base, 1);
    }

    #[test]
    fn base_flag_marks_every_base_row_and_keeps_existing_bits() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "");
        let prim = primaries(dir.path(), "");
        let mut base = vec![
            base_entry("大", "da", 100, 1.0),
            VocabEntry {
                flags: FLAG_INFERRED,
                ..base_entry("小", "xiao", 100, 1.0)
            },
        ];
        let mut stats = LexiconStats::default();
        let words = parse_text("大\tit\n", &mut stats).unwrap();
        let _ = merge(&mut base, &words, &table, &prim, FLAG_BASIC, &mut stats);
        assert_eq!(base[0].flags, FLAG_BASIC | FLAG_CATEGORY);
        assert_eq!(base[1].flags, FLAG_BASIC | FLAG_INFERRED);
    }

    #[test]
    fn word_without_primary_reading_is_skipped() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "");
        let prim = primaries(dir.path(), "U+4E2D: zhōng\n");
        let mut stats = LexiconStats::default();
        let words = parse_text("中X\tit\n", &mut stats).unwrap();
        let result = merge(&mut [], &words, &table, &prim, 0, &mut stats);
        assert!(result.entries.is_empty());
        assert_eq!(result.unresolved, vec!["中X".to_string()]);
        assert_eq!(stats.no_reading, 1);
        assert_eq!(stats.added, 0);
    }

    #[test]
    fn new_entries_are_sorted_by_utf8_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let table = phrases(dir.path(), "");
        let prim = primaries(
            dir.path(),
            "U+4E2D: zhōng\nU+6587: wén\nU+5317: běi\nU+4EAC: jīng\n",
        );
        let mut stats = LexiconStats::default();
        let words = parse_text("中文\tit\n北京\tit\n中\tit\n", &mut stats).unwrap();
        let result = merge(&mut [], &words, &table, &prim, 0, &mut stats);
        let texts: Vec<&str> = result.entries.iter().map(|e| e.text.as_str()).collect();
        assert_eq!(texts, vec!["中", "中文", "北京"]);
    }
}
