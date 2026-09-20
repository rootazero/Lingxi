//! seed.lx 的词表：pinyin-data 的 kTGHZ2013（8105 字全读音）、kMandarin_8105（主读音）
//! 与 phrase-pinyin-data 的 pinyin.txt（短语）。权重一律 100，先验：主读音 `primary_prior`、其余均分。
use std::path::Path;

use foldhash::HashMap;
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::infer::parse_codepoint_line;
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
}

pub fn build_seed(
    tghz: &Path,
    primary: &Path,
    phrases: &Path,
    primary_prior: f32,
) -> Result<(Vec<VocabEntry>, SeedStats)> {
    let mut stats = SeedStats::default();
    let primaries = load_primaries(primary, &mut stats)?;
    let mut entries = Vec::new();
    for line in read_to_string(tghz)?.lines() {
        let Some((ch, names)) = parse_codepoint_line(line) else {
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
        if let Some(&first) = primaries.get(&ch) {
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
            primaries.contains_key(&ch),
            primary_prior,
            &mut stats,
        );
    }
    push_phrases(&mut entries, phrases, &mut stats)?;
    Ok((entries, stats))
}

fn load_primaries(path: &Path, stats: &mut SeedStats) -> Result<HashMap<char, u16>> {
    let mut map = HashMap::default();
    for line in read_to_string(path)?.lines() {
        let Some((ch, names)) = parse_codepoint_line(line) else {
            continue;
        };
        match names.first().and_then(|n| syllable_id(n)) {
            Some(id) => {
                map.insert(ch, id);
            }
            None => stats.unmappable += 1,
        }
    }
    Ok(map)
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
    let mut grouped: Vec<(String, Vec<Vec<u16>>)> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::default();
    for line in read_to_string(path)?.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        let Some((phrase, pinyin)) = line.split_once(':') else {
            continue;
        };
        let phrase = phrase.trim();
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
        if check_entry(phrase, &ids) == Some(DropReason::TooLong) {
            stats.too_long += 1;
            continue;
        }
        let slot = *index.entry(phrase.to_string()).or_insert_with(|| {
            grouped.push((phrase.to_string(), Vec::new()));
            grouped.len() - 1
        });
        if !grouped[slot].1.contains(&ids) {
            grouped[slot].1.push(ids);
        }
    }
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
    Ok(())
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
    fn chars_get_primary_prior_and_phrases_share() {
        let (entries, stats) = build_seed(
            &fixtures().join("chars.txt"),
            &fixtures().join("primary.txt"),
            &fixtures().join("phrases.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(stats.chars, 7);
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
}
