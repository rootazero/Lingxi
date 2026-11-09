//! 文本级二元计数 → 槽级 CSR：按读音先验拆分、最小次数、每行上限、JM 插值。
use std::path::Path;

use dict::{Dictionary, WordId};
use foldhash::HashMap;
use lm::LmTables;

use crate::counts::{START, for_each_bigram};
use crate::error::Result;

pub struct LmParams {
    pub lambda: f32,
    pub min_bigram: u32,
    pub max_successors: usize,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LmStageStats {
    pub input_text_pairs: u64,
    pub unknown_text_pairs: u64,
    pub pruned_reading_pairs_min: u64,
    pub pruned_reading_pairs_cap: u64,
    pub kept_reading_pairs: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LmStats {
    pub text_pairs: u64,
    pub split_pairs: u64,
    pub pruned_min: u64,
    pub pruned_cap: u64,
    pub kept_pairs: u64,
    pub rows_with_successors: usize,
    pub start_pairs: usize,
    pub unknown_text: u64,
    pub start: LmStageStats,
    pub ordinary: LmStageStats,
}

pub type SlotMap = HashMap<String, Vec<(WordId, f32)>>;

/// 文本 → 各槽 (id, 先验)。词库里有而 `priors` 里没有的条目先验按 1。
pub fn slot_map(dict: &Dictionary, priors: &HashMap<(String, Vec<u16>), f32>) -> SlotMap {
    let mut map: SlotMap = HashMap::default();
    for entry in dict.entries() {
        let key: Vec<u16> = entry.key.iter().map(|s| s.get()).collect();
        let prior = priors
            .get(&(entry.text.to_string(), key))
            .copied()
            .unwrap_or(1.0);
        map.entry(entry.text.to_string())
            .or_default()
            .push((entry.id, prior));
    }
    map
}

/// 流式读 bigram.tsv，累积每个前槽的 (后槽, 拆分后次数)，再剪枝、插值。
pub fn build_lm(
    path: &Path,
    slots: &SlotMap,
    unigram_logp: &[f32],
    params: &LmParams,
) -> Result<(LmTables, LmStats)> {
    let mut stats = LmStats::default();
    let mut rows: Vec<Vec<(u32, f64)>> = vec![Vec::new(); unigram_logp.len()];
    let mut start: Vec<(u32, f64)> = Vec::new();
    for_each_bigram(path, |prev, next, count| {
        stats.text_pairs += 1;
        if prev == START {
            stats.start.input_text_pairs += 1;
        } else {
            stats.ordinary.input_text_pairs += 1;
        }
        let Some(nexts) = slots.get(next) else {
            stats.unknown_text += 1;
            if prev == START {
                stats.start.unknown_text_pairs += 1;
            } else {
                stats.ordinary.unknown_text_pairs += 1;
            }
            return Ok(());
        };
        if prev == START {
            let (split, pruned) = split_into(
                &mut start,
                1.0,
                nexts,
                count,
                params.min_bigram,
                &mut stats.start,
            );
            stats.split_pairs += split;
            stats.pruned_min += pruned;
            return Ok(());
        }
        let Some(prevs) = slots.get(prev) else {
            stats.unknown_text += 1;
            stats.ordinary.unknown_text_pairs += 1;
            return Ok(());
        };
        for &(prev_id, prev_prior) in prevs {
            if let Some(row) = rows.get_mut(prev_id as usize) {
                let (split, pruned) = split_into(
                    row,
                    prev_prior,
                    nexts,
                    count,
                    params.min_bigram,
                    &mut stats.ordinary,
                );
                stats.split_pairs += split;
                stats.pruned_min += pruned;
            }
        }
        Ok(())
    })?;
    let mut encoded = Vec::with_capacity(rows.len());
    for row in rows {
        let done = finish_row(row, unigram_logp, params, &mut stats.ordinary);
        stats.rows_with_successors += usize::from(!done.is_empty());
        stats.kept_pairs += done.len() as u64;
        stats.ordinary.kept_reading_pairs += done.len() as u64;
        encoded.push(done);
    }
    let start = finish_row(start, unigram_logp, params, &mut stats.start);
    stats.start_pairs = start.len();
    stats.start.kept_reading_pairs = start.len() as u64;
    stats.pruned_cap =
        stats.start.pruned_reading_pairs_cap + stats.ordinary.pruned_reading_pairs_cap;
    Ok((LmTables::from_rows(encoded, start)?, stats))
}

/// 把一条文本级二元 (prev, next, count) 按 prev/next 各自的槽先验拆开，累进 `row`。
fn split_into(
    row: &mut Vec<(u32, f64)>,
    prev_prior: f32,
    nexts: &[(WordId, f32)],
    count: u32,
    min: u32,
    stage: &mut LmStageStats,
) -> (u64, u64) {
    let mut split = 0;
    let mut pruned = 0;
    for &(next_id, next_prior) in nexts {
        split += 1;
        let c = f64::from(count) * f64::from(prev_prior) * f64::from(next_prior);
        if c < f64::from(min) {
            pruned += 1;
            stage.pruned_reading_pairs_min += 1;
            continue;
        }
        row.push((next_id, c));
    }
    (split, pruned)
}

/// 按次数降序截到上限，再插值：`P = λ·c/Σc + (1−λ)·P(w)`。`Σc` 按剪枝前（过了
/// 最小次数）的行总和算，截上限只影响留哪些后继，不改分母。
fn finish_row(
    mut row: Vec<(u32, f64)>,
    unigram_logp: &[f32],
    params: &LmParams,
    stage: &mut LmStageStats,
) -> Vec<(u32, f32)> {
    if row.is_empty() {
        return Vec::new();
    }
    let total: f64 = row.iter().map(|(_, c)| c).sum();
    // 次数降序；同次数按 id 升序，保证跟 HashMap 迭代顺序无关的确定性截断。
    row.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    if row.len() > params.max_successors {
        stage.pruned_reading_pairs_cap += (row.len() - params.max_successors) as u64;
        row.truncate(params.max_successors);
    }
    let lambda = f64::from(params.lambda);
    row.into_iter()
        .map(|(next, c)| {
            let unigram = unigram_logp
                .get(next as usize)
                .map_or(0.0, |&logp| f64::from(logp).exp());
            let p = lambda * c / total + (1.0 - lambda) * unigram;
            (next, p.ln() as f32)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use dict::ScoredEntry;
    use lm::LanguageModel;

    fn ids(pinyin: &str) -> Vec<u16> {
        crate::reading::syllable_ids(pinyin).unwrap()
    }

    fn dict() -> Dictionary {
        Dictionary::from_scored(vec![
            ScoredEntry {
                syllables: ids("de"),
                text: "的".into(),
                logp: (0.5_f32).ln(),
                flags: 0,
            },
            ScoredEntry {
                syllables: ids("di"),
                text: "的".into(),
                logp: (0.05_f32).ln(),
                flags: 0,
            },
            ScoredEntry {
                syllables: ids("hao"),
                text: "好".into(),
                logp: (0.25_f32).ln(),
                flags: 0,
            },
            ScoredEntry {
                syllables: ids("ni hao"),
                text: "你好".into(),
                logp: (0.2_f32).ln(),
                flags: 0,
            },
        ])
        .unwrap()
    }

    fn priors() -> HashMap<(String, Vec<u16>), f32> {
        [
            (("的".to_string(), ids("de")), 0.9),
            (("的".to_string(), ids("di")), 0.1),
            (("好".to_string(), ids("hao")), 1.0),
            (("你好".to_string(), ids("ni hao")), 1.0),
        ]
        .into_iter()
        .collect()
    }

    fn write_bigrams(dir: &std::path::Path, rows: &str) -> std::path::PathBuf {
        let path = dir.join("bigram.tsv");
        std::fs::write(&path, rows).unwrap();
        path
    }

    fn unigram_logp(dict: &Dictionary) -> Vec<f32> {
        (0..dict.len() as u32)
            .map(|id| dict.logp(id).unwrap())
            .collect()
    }

    #[test]
    fn slot_map_groups_slots_by_text_with_priors() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        assert_eq!(map.len(), 3);
        let de = &map["的"];
        assert_eq!(de.len(), 2);
        let id_de = dict
            .entries()
            .find(|e| e.text == "的" && e.key.len() == 1 && e.key[0].get() == ids("de")[0])
            .unwrap()
            .id;
        assert!(
            de.iter()
                .any(|(id, p)| *id == id_de && (*p - 0.9).abs() < 1e-6)
        );
    }

    #[test]
    fn splits_prunes_interpolates_and_writes_start_row() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        let dir = tempfile::tempdir().unwrap();
        // 你好→的 100；好→的 20；<s>→你好 50；未知词 X 忽略
        let path = write_bigrams(
            dir.path(),
            "<s>\t你好\t50\n你好\t的\t100\n好\t的\t20\n好\tX\t9\n",
        );
        let params = LmParams {
            lambda: 0.8,
            min_bigram: 3,
            max_successors: 512,
        };
        let (tables, stats) = build_lm(&path, &map, &unigram_logp(&dict), &params).unwrap();
        assert_eq!(stats.text_pairs, 4); // 含未知词那行
        assert_eq!(stats.unknown_text, 1);
        // <s>→你好 1 条；你好→的 拆成 de 90、di 10；好→的 拆成 de 18、di 2（2 < 3 被剪）
        assert_eq!(stats.split_pairs, 5);
        assert_eq!(stats.pruned_min, 1);
        assert_eq!(stats.kept_pairs, 3);
        assert_eq!(stats.start_pairs, 1);
        assert_eq!(stats.start.input_text_pairs, 1);
        assert_eq!(stats.start.unknown_text_pairs, 0);
        assert_eq!(stats.start.pruned_reading_pairs_min, 0);
        assert_eq!(stats.start.pruned_reading_pairs_cap, 0);
        assert_eq!(stats.start.kept_reading_pairs, 1);
        assert_eq!(stats.ordinary.input_text_pairs, 3);
        assert_eq!(stats.ordinary.unknown_text_pairs, 1);
        assert_eq!(stats.ordinary.pruned_reading_pairs_min, 1);
        assert_eq!(stats.ordinary.pruned_reading_pairs_cap, 0);
        assert_eq!(stats.ordinary.kept_reading_pairs, 3);
        let model = LanguageModel::from_tables(tables);
        let nihao = dict.entries().find(|e| e.text == "你好").unwrap().id;
        let de = dict
            .entries()
            .find(|e| e.text == "的" && e.key[0].get() == ids("de")[0])
            .unwrap()
            .id;
        let di = dict
            .entries()
            .find(|e| e.text == "的" && e.key[0].get() == ids("di")[0])
            .unwrap()
            .id;
        let hao = dict.entries().find(|e| e.text == "好").unwrap().id;
        // P(de|你好) = 0.8·90/100 + 0.2·0.5 = 0.82；P(di|你好) = 0.8·10/100 + 0.2·0.05 = 0.09
        assert!((model.bigram(nihao, de).unwrap() - 0.82_f32.ln()).abs() < 0.002);
        assert!((model.bigram(nihao, di).unwrap() - 0.09_f32.ln()).abs() < 0.002);
        // 好 行：只剩 de 18，行总和按过了最小次数的 18 算 → 0.8·1 + 0.2·0.5 = 0.9
        assert!((model.bigram(hao, de).unwrap() - 0.9_f32.ln()).abs() < 0.002);
        assert_eq!(model.bigram(hao, di), None);
        assert!((model.start_bigram(nihao).unwrap() - (0.8 + 0.2 * 0.2_f32).ln()).abs() < 0.002);
    }

    #[test]
    fn successor_cap_keeps_the_most_frequent() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        let dir = tempfile::tempdir().unwrap();
        let path = write_bigrams(dir.path(), "你好\t的\t100\n你好\t好\t30\n你好\t你好\t5\n");
        let params = LmParams {
            lambda: 0.8,
            min_bigram: 1,
            max_successors: 2,
        };
        let (tables, stats) = build_lm(&path, &map, &unigram_logp(&dict), &params).unwrap();
        assert_eq!(stats.pruned_cap, 2); // de 90、hao 30 留下；di 10、你好 5 被砍
        let model = LanguageModel::from_tables(tables);
        let nihao = dict.entries().find(|e| e.text == "你好").unwrap().id;
        assert_eq!(model.successors(Some(nihao), 10).len(), 2);
    }
}
