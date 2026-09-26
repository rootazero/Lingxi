//! seed.lx 的词表：pinyin-data 的 kTGHZ2013（8105 字全读音）、kMandarin_8105（主读音）
//! 与 phrase-pinyin-data 的 pinyin.txt（短语）。权重一律 100，先验：主读音 `primary_prior`、其余均分。
use std::path::Path;

use foldhash::HashMap;
use lingxi_format::SENTENCE_START;
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::infer::{SkippedLines, is_blank_or_comment, parse_codepoint_line};
use crate::primary::Primaries;
use crate::reading::syllable_ids;
use crate::vocab::{DropReason, VocabEntry, check_entry};

pub const SEED_WEIGHT: u32 = 100;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SeedStats {
    pub chars: usize,
    pub char_readings: usize,
    pub phrases: usize,
    pub phrase_readings: usize,
    pub unmappable: usize,
    pub mismatch: usize,
    pub too_long: usize,
    pub reserved_text: usize,
}

pub fn build_seed(
    tghz: &Path,
    primary: &Path,
    phrases: &Path,
    primary_prior: f32,
) -> Result<(Vec<VocabEntry>, SeedStats)> {
    let mut stats = SeedStats::default();
    let (primaries, unmappable) = Primaries::load(primary)?;
    stats.unmappable += unmappable;
    let mut entries = Vec::new();
    let mut skipped = SkippedLines::new(tghz);
    for (number, line) in read_to_string(tghz)?.lines().enumerate() {
        if is_blank_or_comment(line) {
            continue;
        }
        let Some((ch, names)) = parse_codepoint_line(line) else {
            skipped.warn(number + 1);
            continue;
        };
        let mut ids = Vec::new();
        for name in &names {
            match syllable_id(name) {
                Some(id) if !ids.contains(&id) => ids.push(id),
                Some(_) => {}
                None => stats.unmappable += 1,
            }
        }
        if let Some(first) = primaries.get(ch) {
            ids.retain(|&id| id != first);
            ids.insert(0, first);
        }
        if ids.is_empty() {
            continue;
        }
        stats.chars += 1;
        push_char(
            &mut entries,
            ch,
            &ids,
            primaries.get(ch).is_some(),
            primary_prior,
            &mut stats,
        );
    }
    skipped.finish();
    push_phrases(&mut entries, phrases, &mut stats)?;
    Ok((entries, stats))
}

fn push_char(
    entries: &mut Vec<VocabEntry>,
    ch: char,
    ids: &[u16],
    has_primary: bool,
    primary_prior: f32,
    stats: &mut SeedStats,
) {
    let count = ids.len();
    for (index, &id) in ids.iter().enumerate() {
        let prior = if count == 1 {
            1.0
        } else if !has_primary {
            1.0 / count as f32
        } else if index == 0 {
            primary_prior
        } else {
            (1.0 - primary_prior) / (count - 1) as f32
        };
        stats.char_readings += 1;
        entries.push(VocabEntry {
            text: ch.to_string(),
            syllables: vec![id],
            weight: SEED_WEIGHT,
            prior,
            flags: 0,
        });
    }
}

fn push_phrases(entries: &mut Vec<VocabEntry>, path: &Path, stats: &mut SeedStats) -> Result<()> {
    let grouped = collect_phrase_readings(path, stats)?;
    emit_phrase_entries(entries, grouped, stats);
    Ok(())
}

/// 读短语表文件，按短语分组去重后的读音列表；坏行、丢弃行都计入 `stats`。
fn collect_phrase_readings(
    path: &Path,
    stats: &mut SeedStats,
) -> Result<Vec<(String, Vec<Vec<u16>>)>> {
    let mut grouped: Vec<(String, Vec<Vec<u16>>)> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::default();
    let mut skipped = SkippedLines::new(path);
    for (number, raw) in read_to_string(path)?.lines().enumerate() {
        if is_blank_or_comment(raw) {
            continue;
        }
        let line = raw.split('#').next().unwrap_or("").trim();
        let Some((phrase, pinyin)) = line.split_once(':') else {
            skipped.warn(number + 1);
            continue;
        };
        let phrase = phrase.trim();
        if phrase == SENTENCE_START {
            stats.reserved_text += 1;
            continue;
        }
        // 文本先于注音判空：":"、"   :   " 这类行没有词条文本，属于坏行，不该走到 mismatch 那步
        // （0 个字对 0 个音节会被 mismatch 检查放过）。
        if phrase.is_empty() {
            skipped.warn(number + 1);
            continue;
        }
        let ids = match syllable_ids(pinyin) {
            Ok(ids) => ids,
            Err(_) => {
                stats.unmappable += 1;
                continue;
            }
        };
        if ids.len() != phrase.chars().count() {
            stats.mismatch += 1;
            continue;
        }
        match check_entry(phrase, &ids) {
            Some(DropReason::TooLong) => {
                stats.too_long += 1;
                continue;
            }
            // 上面已经保证 phrase 非空、ids 与字数一致，这里理论上到不了；穷尽匹配防止
            // check_entry 的判空条件今后变化时又漏出一条空文本条目。
            Some(DropReason::ReservedText) => {
                stats.reserved_text += 1;
                continue;
            }
            Some(DropReason::Empty) => {
                skipped.warn(number + 1);
                continue;
            }
            None => {}
        }
        let slot = *index.entry(phrase.to_string()).or_insert_with(|| {
            grouped.push((phrase.to_string(), Vec::new()));
            grouped.len() - 1
        });
        if !grouped[slot].1.contains(&ids) {
            grouped[slot].1.push(ids);
        }
    }
    skipped.finish();
    Ok(grouped)
}

/// 每个短语的多个读音均分先验，写入 `entries`；统计短语数与读音数。
fn emit_phrase_entries(
    entries: &mut Vec<VocabEntry>,
    grouped: Vec<(String, Vec<Vec<u16>>)>,
    stats: &mut SeedStats,
) {
    for (phrase, readings) in grouped {
        stats.phrases += 1;
        let share = 1.0 / readings.len() as f32;
        for ids in readings {
            stats.phrase_readings += 1;
            entries.push(VocabEntry {
                text: phrase.clone(),
                syllables: ids,
                weight: SEED_WEIGHT,
                prior: share,
                flags: 0,
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixtures() -> std::path::PathBuf {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
    }

    fn find<'a>(entries: &'a [VocabEntry], text: &str, name: &str) -> &'a VocabEntry {
        let ids = crate::reading::syllable_ids(name).unwrap();
        entries
            .iter()
            .find(|e| e.text == text && e.syllables == ids)
            .unwrap_or_else(|| panic!("{text} {name}"))
    }

    #[test]
    fn reserved_phrases_count_before_parsing_readings() {
        let dir = tempfile::tempdir().unwrap();
        let phrases = dir.path().join("phrases.txt");
        std::fs::write(&phrases, "<s>: hao\n<s>: invalid\n云灯: yun deng\n").unwrap();
        let mut stats = SeedStats::default();
        let mut entries = Vec::new();
        push_phrases(&mut entries, &phrases, &mut stats).unwrap();
        assert_eq!(stats.reserved_text, 2);
        assert_eq!(stats.mismatch, 0);
        assert_eq!(stats.unmappable, 0);
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].text, "云灯");
    }

    #[test]
    fn chars_get_primary_prior_and_phrases_share() {
        let (entries, stats) = build_seed(
            &fixtures().join("chars.txt"),
            &fixtures().join("primary.txt"),
            &fixtures().join("phrases.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(stats.chars, 7);
        assert_eq!(stats.reserved_text, 0);
        // 10, not 11: 好 的两个注音 hǎo/hào 去声调后都是 "hao"，按去重规则只算一个读音。
        assert_eq!(stats.char_readings, 10);
        assert_eq!(stats.phrases, 3);
        assert_eq!(stats.phrase_readings, 3);
        assert!((find(&entries, "长", "zhang").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "长", "chang").prior - 0.2).abs() < 1e-6);
        assert!((find(&entries, "的", "de").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "的", "di").prior - 0.2).abs() < 1e-6);
        assert!((find(&entries, "你", "ni").prior - 1.0).abs() < 1e-6); // 无主读音、单读音
        assert!((find(&entries, "长大", "zhang da").prior - 1.0).abs() < 1e-6);
        assert!(entries.iter().all(|e| e.weight == 100 && e.flags == 0));
        assert_eq!(entries.len(), 13); // char_readings(10) + phrase_readings(3)
    }

    #[test]
    fn primary_missing_from_reading_list_is_added_in_front() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("t.txt"), "U+4E00: yī  # 一\n").unwrap();
        std::fs::write(dir.path().join("p.txt"), "U+4E00: yāo  # 一\n").unwrap();
        std::fs::write(dir.path().join("ph.txt"), "").unwrap();
        let (entries, _) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 2);
        assert!((find(&entries, "一", "yao").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "一", "yi").prior - 0.2).abs() < 1e-6);
    }

    #[test]
    fn unmappable_and_mismatched_are_counted() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("t.txt"),
            "U+5417: ma,ḿ  # 吗\nU+55EF: ńg  # 嗯\n",
        )
        .unwrap();
        std::fs::write(dir.path().join("p.txt"), "").unwrap();
        std::fs::write(dir.path().join("ph.txt"), "阿Q: ā q\n吗吗: ma\n").unwrap();
        let (entries, stats) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 1); // 吗 ma
        assert_eq!(stats.unmappable, 3); // ḿ、ńg、q
        assert_eq!(stats.mismatch, 1);
    }

    #[test]
    fn phrase_line_with_empty_text_is_skipped() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("t.txt"), "").unwrap();
        std::fs::write(dir.path().join("p.txt"), "").unwrap();
        std::fs::write(dir.path().join("ph.txt"), "   :   \n你好: ni hao\n").unwrap();
        let (entries, _) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 1); // 只有 你好，空文本行被丢弃
        assert!(entries.iter().all(|e| !e.text.is_empty()));
        assert_eq!(entries[0].text, "你好");
    }

    #[test]
    fn codepoint_files_skip_comment_and_malformed_lines() {
        let dir = tempfile::tempdir().unwrap();
        let content = "# comment\nU+4E2D: zhong  # 中\nnot a valid line\n";
        std::fs::write(dir.path().join("t.txt"), content).unwrap();
        std::fs::write(dir.path().join("p.txt"), content).unwrap(); // 同样是主读音表，格式相同
        std::fs::write(dir.path().join("ph.txt"), "").unwrap();
        let (entries, stats) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(stats.chars, 1);
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].text, "中");
        assert!((entries[0].prior - 1.0).abs() < 1e-6); // 主读音命中、单读音
    }

    #[test]
    fn phrase_file_skips_comment_and_malformed_lines() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("t.txt"), "").unwrap();
        std::fs::write(dir.path().join("p.txt"), "").unwrap();
        std::fs::write(
            dir.path().join("ph.txt"),
            "# comment\n你好: ni hao\nnot a valid line\n",
        )
        .unwrap();
        let (entries, _) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].text, "你好");
    }
}
