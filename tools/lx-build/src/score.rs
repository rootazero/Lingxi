//! 把文本级语料计数落到读音槽：乘先验、加 rime 权重伪计数、多音阈值、裁剪，得到每槽 logp。
use foldhash::HashMap;
use lingxi_dict::{FLAG_AMBIGUOUS, ScoredEntry};

use crate::vocab::VocabEntry;

// Task 15 (`pack`) is the first caller; these are exercised only by this file's
// tests until then.
#[cfg_attr(not(test), allow(dead_code))]
pub struct ScoreParams {
    pub kappa: f32,
    pub ambiguous_min_count: u64,
    pub max_entries: usize,
}

#[cfg_attr(not(test), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ScoreStats {
    pub input: usize,
    pub dropped_ambiguous: usize,
    pub pruned: usize,
    pub kept: usize,
    /// 语料计数为 0 的保留条目数（只靠伪计数）。
    pub zero_count: usize,
    pub total_c_eff: f64,
}

#[cfg_attr(not(test), allow(dead_code))]
pub struct Scored {
    pub entries: Vec<ScoredEntry>,
    /// (文本, 音节) → 先验，打包二元时按它拆分。
    pub priors: HashMap<(String, Vec<u16>), f32>,
    pub stats: ScoreStats,
}

struct Effective {
    entry: VocabEntry,
    c_eff: f64,
    zero: bool,
}

#[cfg_attr(not(test), allow(dead_code))]
pub fn score(
    vocab: Vec<VocabEntry>,
    counts: &HashMap<String, u64>,
    params: &ScoreParams,
) -> Scored {
    let mut stats = ScoreStats {
        input: vocab.len(),
        ..ScoreStats::default()
    };
    let mean = vocab.iter().map(|e| f64::from(e.weight)).sum::<f64>() / vocab.len().max(1) as f64;
    let mut effective = Vec::with_capacity(vocab.len());
    for entry in vocab {
        let count = counts.get(&entry.text).copied().unwrap_or(0);
        if entry.flags & FLAG_AMBIGUOUS != 0 && count < params.ambiguous_min_count {
            stats.dropped_ambiguous += 1;
            continue;
        }
        let pseudo = f64::from(params.kappa) * f64::from(entry.weight) / mean.max(1.0);
        let c_eff = count as f64 * f64::from(entry.prior) + pseudo;
        effective.push(Effective {
            entry,
            c_eff,
            zero: count == 0,
        });
    }
    let kept = prune(effective, params.max_entries, &mut stats);
    finish(kept, &mut stats)
}

/// 1–2 字词全留；≥ 3 字按 c_eff 降序补到总数上限。
fn prune(effective: Vec<Effective>, max_entries: usize, stats: &mut ScoreStats) -> Vec<Effective> {
    let (short, mut long): (Vec<Effective>, Vec<Effective>) = effective
        .into_iter()
        .partition(|e| e.entry.text.chars().count() <= 2);
    long.sort_by(|a, b| {
        b.c_eff
            .total_cmp(&a.c_eff)
            .then(a.entry.text.cmp(&b.entry.text))
    });
    let room = max_entries.saturating_sub(short.len());
    stats.pruned = long.len().saturating_sub(room);
    long.truncate(room);
    let mut kept = short;
    kept.extend(long);
    kept
}

fn finish(kept: Vec<Effective>, stats: &mut ScoreStats) -> Scored {
    let total: f64 = kept.iter().map(|e| e.c_eff).sum();
    stats.total_c_eff = total;
    stats.kept = kept.len();
    stats.zero_count = kept.iter().filter(|e| e.zero).count();
    let mut priors = HashMap::default();
    let entries = kept
        .into_iter()
        .map(|e| {
            priors.insert(
                (e.entry.text.clone(), e.entry.syllables.clone()),
                e.entry.prior,
            );
            ScoredEntry {
                syllables: e.entry.syllables,
                text: e.entry.text,
                logp: (e.c_eff / total).ln() as f32,
                flags: e.entry.flags,
            }
        })
        .collect();
    Scored {
        entries,
        priors,
        stats: *stats,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};

    fn entry(text: &str, pinyin: &str, weight: u32, prior: f32, flags: u8) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior,
            flags,
        }
    }

    fn counts(pairs: &[(&str, u64)]) -> HashMap<String, u64> {
        pairs.iter().map(|(t, c)| (t.to_string(), *c)).collect()
    }

    fn params() -> ScoreParams {
        ScoreParams {
            kappa: 1.0,
            ambiguous_min_count: 5,
            max_entries: 1000,
        }
    }

    fn logp_of(scored: &Scored, text: &str, pinyin: &str) -> f32 {
        let ids = crate::reading::syllable_ids(pinyin).unwrap();
        scored
            .entries
            .iter()
            .find(|e| e.text == text && e.syllables == ids)
            .map(|e| e.logp)
            .unwrap_or_else(|| panic!("{text} {pinyin}"))
    }

    #[test]
    fn splits_counts_by_prior_and_adds_pseudo_counts() {
        // 平均权重 = (900 + 100 + 200) / 3 = 400
        let vocab = vec![
            entry("的", "de", 900, 0.9, 0),
            entry("的", "di", 100, 0.1, 0),
            entry("好", "hao", 200, 1.0, 0),
        ];
        let scored = score(vocab, &counts(&[("的", 1000)]), &params());
        // 的 de: 900 + 900/400 = 902.25；的 di: 100 + 0.25 = 100.25；好: 0 + 0.5 = 0.5
        let total = 902.25 + 100.25 + 0.5;
        assert!((logp_of(&scored, "的", "de") - (902.25_f32 / total).ln()).abs() < 1e-4);
        assert!((logp_of(&scored, "的", "di") - (100.25_f32 / total).ln()).abs() < 1e-4);
        assert!((logp_of(&scored, "好", "hao") - (0.5_f32 / total).ln()).abs() < 1e-4);
        assert_eq!(scored.stats.kept, 3);
        assert_eq!(scored.stats.zero_count, 1);
        assert!((scored.stats.total_c_eff - f64::from(total)).abs() < 1e-3);
        assert_eq!(
            scored.priors[&(
                "的".to_string(),
                crate::reading::syllable_ids("di").unwrap()
            )],
            0.1
        );
    }

    #[test]
    fn ambiguous_rare_words_are_dropped() {
        let vocab = vec![
            entry("长大", "chang da", 100, 0.5, FLAG_INFERRED | FLAG_AMBIGUOUS),
            entry("长大", "zhang da", 100, 0.5, FLAG_INFERRED | FLAG_AMBIGUOUS),
            entry("好了", "hao le", 100, 1.0, FLAG_INFERRED),
            entry("大", "da", 100, 1.0, 0),
        ];
        let scored = score(vocab, &counts(&[("长大", 4), ("好了", 0)]), &params());
        assert_eq!(scored.stats.dropped_ambiguous, 2);
        assert_eq!(scored.entries.len(), 2);
        assert!(scored.entries.iter().all(|e| e.text != "长大"));
        assert_eq!(
            scored
                .entries
                .iter()
                .find(|e| e.text == "好了")
                .unwrap()
                .flags,
            FLAG_INFERRED
        );
    }

    #[test]
    fn pruning_keeps_short_words_and_top_long_words() {
        let mut vocab = vec![
            entry("大", "da", 1, 1.0, 0),
            entry("你好", "ni hao", 1, 1.0, 0),
        ];
        for i in 0..5 {
            let text = format!("长词{}", char::from_u32(0x4E00 + i).unwrap());
            vocab.push(entry(&text, "chang ci yi", 10 * (i + 1), 1.0, 0));
        }
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 4,
            },
        );
        assert_eq!(scored.stats.pruned, 3);
        assert_eq!(scored.entries.len(), 4);
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"大") && texts.contains(&"你好"));
        assert!(texts.iter().any(|t| t.ends_with('\u{4E04}'))); // 权重 50
        assert!(texts.iter().any(|t| t.ends_with('\u{4E03}'))); // 权重 40
        assert!(!texts.iter().any(|t| t.ends_with('\u{4E00}')));
    }

    #[test]
    fn max_entries_below_short_words_keeps_all_short_words() {
        let vocab = vec![entry("大", "da", 1, 1.0, 0), entry("小", "xiao", 1, 1.0, 0)];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 1,
            },
        );
        assert_eq!(scored.entries.len(), 2);
    }
}
