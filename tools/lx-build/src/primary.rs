//! kMandarin_8105 主读音表，与「并列最高先验」的平局修正。seed（主读音先验）与
//! import-rime（`--primary`）共用；取 `#` 前的声明值，忽略 `->`/`?` 校验标注。
//!
//! 规则（spec §9.2）：一个文本的读音里并列最高先验的集合 T（|T| ≥ 2）才动；T 内每个读音按
//! 「音节与该位汉字主读音相同的位数」打分，唯一最大者拿 T 总质量的 `share`，其余 T 成员均分
//! 剩下的，T 以外的读音不动；无唯一最大者保持平局并计数。
use std::path::Path;

use foldhash::HashMap;
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::infer::{SkippedLines, is_blank_or_comment, parse_codepoint_line};
use crate::vocab::{VocabEntry, syllable_names};

#[allow(dead_code)]
pub const DEFAULT_SHARE: f32 = 0.8;
#[allow(dead_code)]
const MAX_KEPT_SAMPLES: usize = 20;
#[allow(dead_code)]
const TIE_EPSILON: f32 = 1e-6;

#[derive(Default)]
pub struct Primaries {
    map: HashMap<char, u16>,
}

#[derive(Clone, Debug, Default, PartialEq)]
#[allow(dead_code)]
pub struct TieStats {
    /// 有 ≥ 2 个读音并列最高先验的文本数
    pub groups: usize,
    pub broken: usize,
    pub kept: usize,
    /// 残余平局样例「文本: 读音1 | 读音2」，最多 20 条。可能含 rime 词条，只准进 `--samples`。
    pub kept_samples: Vec<String>,
}

impl Primaries {
    /// 读 kMandarin_8105 格式；返回表与「首读音映射不到音节表」的行数。坏行告警跳过。
    pub fn load(path: &Path) -> Result<(Primaries, usize)> {
        let mut map = HashMap::default();
        let mut unmappable = 0;
        let mut skipped = SkippedLines::new(path);
        for (number, line) in read_to_string(path)?.lines().enumerate() {
            if is_blank_or_comment(line) {
                continue;
            }
            let Some((ch, names)) = parse_codepoint_line(line) else {
                skipped.warn(number + 1);
                continue;
            };
            match names.first().and_then(|n| syllable_id(n)) {
                Some(id) => {
                    map.insert(ch, id);
                }
                None => unmappable += 1,
            }
        }
        skipped.finish();
        Ok((Primaries { map }, unmappable))
    }

    #[allow(dead_code)]
    pub fn from_pairs(pairs: impl IntoIterator<Item = (char, u16)>) -> Primaries {
        Primaries {
            map: pairs.into_iter().collect(),
        }
    }

    pub fn get(&self, ch: char) -> Option<u16> {
        self.map.get(&ch).copied()
    }

    #[allow(dead_code)]
    pub fn len(&self) -> usize {
        self.map.len()
    }

    #[allow(dead_code)]
    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }
}

/// 原地改先验。`entries` 应已由 `assign_priors` 赋好先验（同文本之和为 1）；本函数只在并列
/// 最高先验的集合内部重新分配质量，所以之和不变。
#[allow(dead_code)]
pub fn break_ties(entries: &mut [VocabEntry], primaries: &Primaries, share: f32) -> TieStats {
    let mut stats = TieStats::default();
    for group in groups_by_text(entries) {
        let top = group
            .iter()
            .map(|&i| entries[i].prior)
            .fold(f32::MIN, f32::max);
        let tied: Vec<usize> = group
            .iter()
            .copied()
            .filter(|&i| (entries[i].prior - top).abs() < TIE_EPSILON)
            .collect();
        if tied.len() < 2 {
            continue;
        }
        stats.groups += 1;
        let scores: Vec<usize> = tied
            .iter()
            .map(|&i| primary_matches(&entries[i], primaries))
            .collect();
        let best = scores.iter().copied().max().unwrap_or(0);
        if scores.iter().filter(|&&s| s == best).count() != 1 {
            stats.kept += 1;
            if stats.kept_samples.len() < MAX_KEPT_SAMPLES {
                stats.kept_samples.push(sample_line(entries, &tied));
            }
            continue;
        }
        let mass = top * tied.len() as f32;
        let rest = mass * (1.0 - share) / (tied.len() - 1) as f32;
        for (&i, &score) in tied.iter().zip(&scores) {
            entries[i].prior = if score == best { mass * share } else { rest };
        }
        stats.broken += 1;
    }
    stats
}

/// 同文本条目的下标分组，按文本首次出现顺序，保证输出确定。
#[allow(dead_code)]
fn groups_by_text(entries: &[VocabEntry]) -> Vec<Vec<usize>> {
    let mut index: HashMap<&str, usize> = HashMap::default();
    let mut groups: Vec<Vec<usize>> = Vec::new();
    for (i, entry) in entries.iter().enumerate() {
        match index.get(entry.text.as_str()) {
            Some(&g) => groups[g].push(i),
            None => {
                index.insert(entry.text.as_str(), groups.len());
                groups.push(vec![i]);
            }
        }
    }
    groups
}

/// 音节与该位汉字主读音相同的位数；字数与音节数不等的条目按 zip 截断。
#[allow(dead_code)]
fn primary_matches(entry: &VocabEntry, primaries: &Primaries) -> usize {
    entry
        .text
        .chars()
        .zip(&entry.syllables)
        .filter(|(ch, id)| primaries.get(*ch) == Some(**id))
        .count()
}

#[allow(dead_code)]
fn sample_line(entries: &[VocabEntry], tied: &[usize]) -> String {
    let text = tied.first().map_or("", |&i| entries[i].text.as_str());
    let readings: Vec<String> = tied
        .iter()
        .map(|&i| syllable_names(&entries[i].syllables))
        .collect();
    format!("{text}: {}", readings.join(" | "))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::reading::syllable_ids;

    fn entry(text: &str, pinyin: &str, prior: f32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: syllable_ids(pinyin).unwrap(),
            weight: 100,
            prior,
            flags: 0,
        }
    }

    fn id(name: &str) -> u16 {
        lingxi_pinyin::syllable_id(name).unwrap()
    }

    fn priors(entries: &[VocabEntry]) -> Vec<f32> {
        entries.iter().map(|e| e.prior).collect()
    }

    #[test]
    fn tie_between_char_readings_goes_to_primary() {
        let mut entries = vec![entry("长", "chang", 0.5), entry("长", "zhang", 0.5)];
        let primaries = Primaries::from_pairs([('长', id("zhang"))]);
        let stats = break_ties(&mut entries, &primaries, 0.8);
        let p = priors(&entries);
        assert!((p[0] - 0.2).abs() < 1e-6 && (p[1] - 0.8).abs() < 1e-6);
        assert_eq!(
            stats,
            TieStats {
                groups: 1,
                broken: 1,
                kept: 0,
                kept_samples: vec![]
            }
        );
    }

    #[test]
    fn inferred_word_tie_is_broken_per_char() {
        let mut entries = vec![
            entry("这一天", "zhei yi tian", 0.5),
            entry("这一天", "zhe yi tian", 0.5),
        ];
        let primaries =
            Primaries::from_pairs([('这', id("zhe")), ('一', id("yi")), ('天', id("tian"))]);
        break_ties(&mut entries, &primaries, 0.8);
        let p = priors(&entries);
        assert!((p[0] - 0.2).abs() < 1e-6 && (p[1] - 0.8).abs() < 1e-6);
    }

    #[test]
    fn informative_priors_and_single_readings_are_untouched() {
        let mut entries = vec![
            entry("着", "zhe", 0.9),
            entry("着", "zhao", 0.05),
            entry("着", "zhuo", 0.05),
            entry("好", "hao", 1.0),
        ];
        let primaries = Primaries::from_pairs([('着', id("zhuo")), ('好', id("hao"))]);
        let stats = break_ties(&mut entries, &primaries, 0.8);
        assert_eq!(priors(&entries), vec![0.9, 0.05, 0.05, 1.0]);
        assert_eq!(stats.groups, 0);
    }

    #[test]
    fn no_unique_winner_keeps_the_tie_and_samples_it() {
        let mut entries = vec![entry("行", "hang", 0.5), entry("行", "xing", 0.5)];
        let stats = break_ties(&mut entries, &Primaries::default(), 0.8);
        assert_eq!(priors(&entries), vec![0.5, 0.5]);
        assert_eq!(stats.groups, 1);
        assert_eq!(stats.kept, 1);
        assert_eq!(stats.kept_samples, vec!["行: hang | xing".to_string()]);
    }

    #[test]
    fn lower_readings_outside_the_tie_keep_their_prior() {
        let mut entries = vec![
            entry("行", "hang", 0.5),
            entry("行", "heng", 0.0),
            entry("行", "xing", 0.5),
        ];
        let primaries = Primaries::from_pairs([('行', id("xing"))]);
        break_ties(&mut entries, &primaries, 0.8);
        let p = priors(&entries);
        assert!((p[0] - 0.2).abs() < 1e-6 && p[1] == 0.0 && (p[2] - 0.8).abs() < 1e-6);
    }

    #[test]
    fn loads_declared_reading_and_ignores_annotations() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("primary.txt");
        std::fs::write(
            &path,
            "# 注释\nU+957F: zhǎng  # 长 -> cháng\nU+4E3A: wèi  # 为 ? -> wéi\nU+0041: xyz\nbad line\n",
        )
        .unwrap();
        let (primaries, unmappable) = Primaries::load(&path).unwrap();
        assert_eq!(primaries.get('长'), Some(id("zhang")));
        assert_eq!(primaries.get('为'), Some(id("wei")));
        assert_eq!(primaries.get('A'), None);
        assert_eq!(unmappable, 1);
        assert_eq!(primaries.len(), 2);
    }
}
