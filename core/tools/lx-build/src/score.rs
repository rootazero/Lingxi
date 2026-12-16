//! 把文本级语料计数落到读音槽：乘先验、加 rime 权重伪计数、多音阈值、裁剪，得到每槽 logp。
use dict::{FLAG_AMBIGUOUS, FLAG_BASIC, FLAG_CATEGORY, ScoredEntry};
use foldhash::HashMap;

use crate::vocab::VocabEntry;

pub struct ScoreParams {
    pub kappa: f32,
    pub ambiguous_min_count: u64,
    /// 最大词条数；`0` 表示**不设上限**（一条都不裁，包括 ≤2 字 / 基础层 / 类别层三档）。
    pub max_entries: usize,
    /// 类别词（`FLAG_CATEGORY`）的原始语料计数门槛；0 表示不启用。
    pub min_category_count: u64,
    /// logp 的分母。`None` = 本包保留条目的 c_eff 之和；扩展词库传基础词库报告里的
    /// `total c_eff`，让旁路词条与基础词条同一量纲（否则小包的分母小，概率被整体抬高）。
    pub logp_total: Option<f64>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ScoreStats {
    pub input: usize,
    pub dropped_ambiguous: usize,
    /// 因为原始语料计数低于 `min_category_count` 而被丢掉的类别词条数。
    pub dropped_category: usize,
    /// 靠「基础层预留名额」保留下来的基础层词条数（≥3 字的才算占名额；≤2 字的基础层词
    /// 本来就在「全部 ≤2 字词都保留」那一档里，不占预留名额）。同时带类别位的词条记在
    /// 这里——预留名额按 基础 → 类别 的顺序认领，同一个词条只算一次。
    pub reserved_basic: usize,
    /// 基础层预留名额装不下而被裁掉的基础层词条数。
    pub pruned_basic: usize,
    /// 靠「类别词预留名额」保留下来的类别词条数（≥3 字、且没被基础层先认领的）。
    pub reserved_category: usize,
    /// 预留名额也装不下而被裁掉的类别词条数。
    pub pruned_category: usize,
    /// 被裁剪丢弃的条目总数：`pruned_basic` + `pruned_category` + 其余档被裁的 ≥3 字词 +
    /// c_eff 恰好为 0 的普通条目。
    pub pruned: usize,
    pub kept: usize,
    /// 语料计数为 0 的保留条目数（只靠伪计数）。
    pub zero_count: usize,
    /// 因带 `FLAG_BASIC` 而豁免 `min_category_count` 的条目数（否则这几条会被门槛删掉）。
    pub exempt_min_category: usize,
    /// 因带 `FLAG_BASIC` / `FLAG_CATEGORY` 而豁免 `ambiguous_min_count` 的条目数。
    pub exempt_ambiguous: usize,
    pub total_c_eff: f64,
}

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

pub fn score(
    vocab: Vec<VocabEntry>,
    counts: &HashMap<String, u64>,
    params: &ScoreParams,
) -> Scored {
    let mut stats = ScoreStats {
        input: vocab.len(),
        ..ScoreStats::default()
    };
    // 按 (text, syllables) 排序后求和：vocab 目前来自 `read_vocab` 的文件行序，已经确定，
    // 但这里的写法跟 segment.rs 的同类改动保持一致——一旦上游改成从 foldhash::HashMap
    // 构造 vocab，累加顺序也不会跟着变成随机的，保证 c_eff/build_id 的字节可复现性。
    let mean = {
        let mut weights: Vec<(&str, &[u16], f64)> = vocab
            .iter()
            .map(|e| (e.text.as_str(), e.syllables.as_slice(), f64::from(e.weight)))
            .collect();
        weights.sort_by(|a, b| a.0.cmp(b.0).then_with(|| a.1.cmp(b.1)));
        let sum: f64 = weights.iter().map(|(_, _, w)| w).sum();
        sum / vocab.len().max(1) as f64
    };
    let mut effective = Vec::with_capacity(vocab.len());
    for entry in vocab {
        let count = counts.get(&entry.text).copied().unwrap_or(0);
        // 预留层的词条（基础层 / 类别层）不受计数门槛裁剪：三层是嵌套的，基础词库的词必须
        // 在每一层都在，类别词是大而全层「必须包含」的部分。门槛的作用是给未分层的
        // 上游词表（当前 rime-wanxiang）的推音词瘦身，不能反过来把已经声明归属的词删掉。
        let reserved = entry.flags & (FLAG_BASIC | FLAG_CATEGORY) != 0;
        if entry.flags & FLAG_AMBIGUOUS != 0 && count < params.ambiguous_min_count {
            if reserved {
                // 豁免是刻意的（见上），但豁免多少条得在报告里有数字，否则没人能审计。
                stats.exempt_ambiguous += 1;
            } else {
                stats.dropped_ambiguous += 1;
                continue;
            }
        }

        // 类别词按**原始语料计数**卡门槛，不用 c_eff：c_eff 带伪计数地板，计数 0 的词
        // 也会活下来，那样门槛就形同虚设。门槛只对 `FLAG_CATEGORY` 生效，且不碰基础层
        // 词条（它们同时带类别位时仍是基础词库的一部分，见上）。
        if params.min_category_count > 0
            && entry.flags & FLAG_CATEGORY != 0
            && count < params.min_category_count
        {
            if entry.flags & FLAG_BASIC != 0 {
                stats.exempt_min_category += 1;
            } else {
                stats.dropped_category += 1;
                continue;
            }
        }
        // 权重 0 按 1 计（segment.rs::weight_sums、Dictionary::from_entries 同一约定），
        // 否则零权重读音会拿到零伪计数，跟计数为 0 的情况叠在一起可能把 c_eff 压到 0。
        let pseudo = f64::from(params.kappa) * f64::from(entry.weight.max(1)) / mean.max(1.0);
        let c_eff = count as f64 * f64::from(entry.prior) + pseudo;
        effective.push(Effective {
            entry,
            c_eff,
            zero: count == 0,
        });
    }
    let kept = prune(effective, params.max_entries, &mut stats);
    finish(kept, &mut stats, params.logp_total)
}

/// 1–2 字词全留；`FLAG_BASIC` 词条预留名额；`FLAG_CATEGORY` 词条再预留名额；其余 ≥ 3 字词
/// 按 c_eff 降序补到上限。
///
/// 三层是嵌套的（基础 ⊂ 类别 ⊂ 大而全），但大而全层里基础层的词来自上游词表（当前
/// rime-wanxiang）行、flags 常为 0，纯按 c_eff 裁剪会把低频的 3+ 字基础词挤掉，「其它词库都是基础词库的扩充」就在产物上
/// 塌了。类别词同理（c_eff 只有伪计数地板）。所以两层都不参与争抢：先给基础层留位置，再给
/// 类别层留，剩下的名额按 c_eff 分给其它词条。一个词条同时带两位时由基础层先认领，
/// 只占一份名额、只统计一次。
///
/// 边界：
/// - `max_entries` 为 0 表示不设上限：在函数入口就返回、一条都不裁；三档（≤ 2 字 /
///   `FLAG_BASIC` / `FLAG_CATEGORY`）因此都不需要特别处理，语义天然一致。
/// - 「≤ 2 字词 + 基础层词 + 类别词」超出 `max_entries` 时，从最后一档往前截断：类别词先
///   按 c_eff 降序截断（并列按文本升序，结果确定），不够再截基础层，其余词条一律不保留。
/// - ≤ 2 字词永远全留（哪怕已经超过上限），这是现状行为，不改。
/// - `stats.pruned` 最终是**所有**被裁丢掉条目的总数，含 `pruned_basic` / `pruned_category`
///   与 `finish` 里因 c_eff 为 0 被丢的普通条目。
fn prune(effective: Vec<Effective>, max_entries: usize, stats: &mut ScoreStats) -> Vec<Effective> {
    if max_entries == 0 {
        // 不设上限：不裁剪。
        return effective;
    }
    let mut short = Vec::new();
    let mut basic = Vec::new();
    let mut category = Vec::new();
    let mut rest = Vec::new();
    for entry in effective {
        let is_short = entry.entry.text.chars().count() <= 2;
        let is_basic = entry.entry.flags & FLAG_BASIC != 0;
        let is_category = entry.entry.flags & FLAG_CATEGORY != 0;
        match (is_short, is_basic, is_category) {
            (true, _, _) => short.push(entry),
            (false, true, _) => basic.push(entry),
            (false, false, true) => category.push(entry),
            (false, false, false) => rest.push(entry),
        }
    }
    // c_eff 的对数降序，压缩极端频率差异（6250× → ~5×）；同分按文本升序确保可复现。
    let by_logp_eff = |a: &Effective, b: &Effective| {
        let a_logp = a.c_eff.ln();
        let b_logp = b.c_eff.ln();
        b_logp
            .total_cmp(&a_logp)
            .then(a.entry.text.cmp(&b.entry.text))
    };
    basic.sort_by(by_logp_eff);
    category.sort_by(by_logp_eff);
    rest.sort_by(by_logp_eff);

    let room = max_entries.saturating_sub(short.len());
    // 基础层先认领名额；装不下就按 c_eff 截断，后面的档次名额归零。
    let basic_room = room.min(basic.len());
    stats.pruned_basic = basic.len() - basic_room;
    basic.truncate(basic_room);
    let room = room - basic_room;
    // 剩下的名额给类别词，规则同上。
    let category_room = room.min(category.len());
    stats.pruned_category = category.len() - category_room;
    category.truncate(category_room);
    let rest_room = room - category_room;
    let pruned_rest = rest.len().saturating_sub(rest_room);
    rest.truncate(rest_room);
    // `pruned` 是总数：三档各被裁多少都算进去，报告里的「pruned total」才对得上账。
    stats.pruned = stats.pruned_basic + stats.pruned_category + pruned_rest;

    let mut kept = short;
    kept.extend(basic);
    kept.extend(category);
    kept.extend(rest);
    kept
}

fn finish(kept: Vec<Effective>, stats: &mut ScoreStats, logp_total: Option<f64>) -> Scored {
    // c_eff <= 0.0 is only reachable when κ = 0 and the text's corpus count and
    // this reading's prior are both 0: ln(0/total) is -inf, which
    // `Dictionary::from_scored` doesn't reject (it only checks NaN), so such
    // entries must never reach `ScoredEntry`. Count them as pruned, not as a
    // separate stat, since they're conceptually "didn't make the cut".
    //
    // 例外：带 FLAG_BASIC / FLAG_CATEGORY 的保留层条目不受这个过滤——它们的存活靠层级
    // 预留，不靠语料计数。三层是嵌套的（基础 ⊂ 类别 ⊂ 大而全），若让 κ=0 时零计数的基础
    // 层词悄悄消失，「基础词库的词在每一层都在」就塌了。它们的 logp 会是 -inf，落盘时被
    // 量化钳到 LOGP_MIN（最差排位），但词在。
    let mut kept_eff: Vec<Effective> = Vec::with_capacity(kept.len());
    let mut zero_eff = 0usize;
    for entry in kept {
        let reserved = entry.entry.flags & (FLAG_BASIC | FLAG_CATEGORY) != 0;
        if entry.c_eff > 0.0 || reserved {
            kept_eff.push(entry);
        } else {
            zero_eff += 1;
        }
    }
    let kept = kept_eff;
    stats.pruned += zero_eff;
    let total: f64 = kept.iter().map(|e| e.c_eff).sum();
    stats.total_c_eff = total;
    let total = logp_total.unwrap_or(total);
    stats.kept = kept.len();
    stats.zero_count = kept.iter().filter(|e| e.zero).count();
    // 按认领顺序统计：基础层先认领，所以带基础位的词条不再计入类别层的预留数。
    stats.reserved_basic = kept
        .iter()
        .filter(|e| e.entry.flags & FLAG_BASIC != 0 && e.entry.text.chars().count() > 2)
        .count();
    stats.reserved_category = kept
        .iter()
        .filter(|e| {
            e.entry.flags & FLAG_CATEGORY != 0
                && e.entry.flags & FLAG_BASIC == 0
                && e.entry.text.chars().count() > 2
        })
        .count();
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
    use dict::{FLAG_AMBIGUOUS, FLAG_BASIC, FLAG_CATEGORY, FLAG_INFERRED};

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
            min_category_count: 0,
            logp_total: None,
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

    /// 门槛只看原始语料计数、只卡 `FLAG_CATEGORY`：非类别词计数为 0 也留，类别词
    /// 计数不够就走。`min_category_count == 0` 表示关闭，同一条目应当留下。
    #[test]
    fn category_threshold_uses_raw_counts_and_only_touches_category_words() {
        let vocab = || {
            vec![
                entry("直播", "zhi bo", 100, 1.0, FLAG_CATEGORY),
                entry("带货", "dai huo", 100, 1.0, FLAG_CATEGORY | FLAG_INFERRED),
                entry("稀见", "xi jian", 100, 1.0, FLAG_CATEGORY),
                entry("独字", "du zi", 100, 1.0, 0),
            ]
        };
        // 计数：「直播」= 3、「带货」= 1、「稀见」不在计数表里（0）、「独字」不在表里（0）。
        let counts = counts(&[("直播", 3), ("带货", 1)]);
        let scored = score(
            vocab(),
            &counts,
            &ScoreParams {
                min_category_count: 2,
                logp_total: None,
                ..params()
            },
        );
        assert_eq!(scored.stats.dropped_category, 2);
        assert_eq!(scored.stats.dropped_ambiguous, 0);
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert_eq!(texts.iter().filter(|t| **t == "直播").count(), 1);
        assert!(texts.contains(&"独字"), "{texts:?}");
        assert!(!texts.contains(&"带货"), "{texts:?}");
        assert!(!texts.contains(&"稀见"), "{texts:?}");
        // 留下的类别词仍带 FLAG_CATEGORY。
        let live = scored.entries.iter().find(|e| e.text == "直播").unwrap();
        assert_eq!(live.flags & FLAG_CATEGORY, FLAG_CATEGORY);

        let off = score(vocab(), &counts, &params());
        assert_eq!(off.stats.dropped_category, 0);
        assert_eq!(off.entries.len(), 4);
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
                min_category_count: 0,
                logp_total: None,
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
                min_category_count: 0,
                logp_total: None,
            },
        );
        assert_eq!(scored.entries.len(), 2);
    }

    #[test]
    fn zero_weight_zero_prior_gets_pseudo_count() {
        // assign_priors 给同文本的读音按权重占比分先验：权重 10 与 0 之和为 10，
        // 所以先验分别是 1.0 与 0.0——权重 0 的读音先验也是 0，靠伪计数撑住。
        let vocab = vec![entry("重", "de", 10, 1.0, 0), entry("重", "di", 0, 0.0, 0)];
        let scored = score(
            vocab,
            &counts(&[("重", 4)]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 1000,
                min_category_count: 0,
                logp_total: None,
            },
        );
        assert_eq!(scored.stats.kept, 2);
        assert_eq!(scored.stats.pruned, 0);
        assert!(scored.entries.iter().all(|e| e.logp.is_finite()));
        // mean = (10 + 0) / 2 = 5；零权重读音 c_eff = 4·0.0 + 1·max(0,1)/5 = 0.2。
        let logp = logp_of(&scored, "重", "di");
        let c_eff = f64::from(logp).exp() * scored.stats.total_c_eff;
        assert!((c_eff - 0.2).abs() < 1e-4, "c_eff={c_eff}");
    }

    #[test]
    fn kappa_zero_drops_zero_c_eff_entries() {
        let vocab = vec![
            entry("好", "hao", 100, 1.0, 0),
            // 计数为 0、先验为 0，且 κ=0 时伪计数也是 0：c_eff 恰好是 0，必须被丢弃。
            entry("怪", "guai", 5, 0.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[("好", 10)]),
            &ScoreParams {
                kappa: 0.0,
                ambiguous_min_count: 5,
                max_entries: 1000,
                min_category_count: 0,
                logp_total: None,
            },
        );
        assert_eq!(scored.stats.pruned, 1);
        assert_eq!(scored.entries.len(), 1);
        assert!(scored.entries.iter().all(|e| e.text == "好"));
        assert!(scored.entries.iter().all(|e| e.logp.is_finite()));
    }

    /// 类别词预留名额：低频类别词要活下来，普通低频词被裁掉。
    #[test]
    fn category_words_get_reserved_slots() {
        // 2 个 ≤2 字词 + 2 个高频 3 字词 + 1 个低频类别词 + 2 个普通低频 3 字词。
        // 上限 5：≤2 字词 2 个 + 类别词 1 个（预留）+ 高频词 2 个 = 5，
        // 普通低频词（c_eff 只有伪计数地板）全部裁掉。
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry("你好", "ni hao", 100, 1.0, 0),
            entry("高频词", "gao pin ci", 100, 1.0, 0),
            entry("另一高", "ling yi gao", 100, 1.0, 0),
            entry("类别甲", "lei bie jia", 10, 1.0, FLAG_CATEGORY),
            entry("普通低", "pu tong di", 10, 1.0, 0),
            entry("普通低二", "pu tong di er", 10, 1.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[("高频词", 200), ("另一高", 100)]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 5,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"类别甲"), "{texts:?}");
        assert!(texts.contains(&"高频词"), "{texts:?}");
        assert!(!texts.contains(&"普通低"), "{texts:?}");
        assert!(!texts.contains(&"普通低二"), "{texts:?}");
        assert_eq!(scored.entries.len(), 5);
        assert_eq!(scored.stats.reserved_category, 1);
        assert_eq!(scored.stats.pruned_category, 0);
        assert_eq!(scored.stats.pruned, 2);
    }

    /// 预留名额也装不下时：类别词按 c_eff 降序截断，其余词条一律不保留（结果确定）。
    #[test]
    fn category_overflow_is_truncated_by_c_eff() {
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry("类别甲", "lei bie jia", 30, 1.0, FLAG_CATEGORY),
            entry("类别乙", "lei bie yi", 20, 1.0, FLAG_CATEGORY),
            entry("类别丙", "lei bie bing", 10, 1.0, FLAG_CATEGORY),
            // 普通词权重最高，但类别词预留名额优先，它拿不到位置。
            entry("普通词", "pu tong ci", 999, 1.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 2,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        // 名额 2 - 1 个 ≤2 字词 = 1：只留 c_eff 最高的类别词。
        assert_eq!(texts, vec!["大", "类别甲"]);
        assert_eq!(scored.stats.reserved_category, 1);
        assert_eq!(scored.stats.pruned_category, 2);
        // 确定性：同样输入再跑一次，结果逐条相同。
        let again = score(
            vec![
                entry("大", "da", 100, 1.0, 0),
                entry("类别甲", "lei bie jia", 30, 1.0, FLAG_CATEGORY),
                entry("类别乙", "lei bie yi", 20, 1.0, FLAG_CATEGORY),
                entry("类别丙", "lei bie bing", 10, 1.0, FLAG_CATEGORY),
                entry("普通词", "pu tong ci", 999, 1.0, 0),
            ],
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 2,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts_again: Vec<&str> = again.entries.iter().map(|e| e.text.as_str()).collect();
        assert_eq!(texts, texts_again);
    }

    /// 门槛不碰预留层：基础层的词即使同时是类别词、语料计数为 0，也必须活下来
    /// （否则「基础 ⊂ 类别」在产物上塌掉）；类别词也不受 ambiguous 门槛裁剪。
    #[test]
    fn reserved_layers_are_exempt_from_count_thresholds() {
        let vocab = vec![
            entry("基础甲", "ji chu jia", 100, 1.0, FLAG_BASIC),
            entry("基础乙", "ji chu yi", 100, 1.0, FLAG_BASIC | FLAG_CATEGORY),
            entry(
                "类别丙",
                "lei bie bing",
                100,
                1.0,
                FLAG_CATEGORY | FLAG_INFERRED | FLAG_AMBIGUOUS,
            ),
            // 未分层普通词：仍然按原规则被裁决。
            entry("普通丁", "pu tong ding", 100, 1.0, FLAG_AMBIGUOUS),
            entry("类别戊", "lei bie wu", 100, 1.0, FLAG_CATEGORY),
        ];
        let scored = score(
            vocab,
            &counts(&[("普通丁", 1), ("类别丙", 2), ("类别戊", 1)]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 1000,
                min_category_count: 2,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"基础甲"), "{texts:?}");
        assert!(texts.contains(&"基础乙"), "{texts:?}");
        assert!(texts.contains(&"类别丙"), "{texts:?}");
        assert!(!texts.contains(&"普通丁"), "{texts:?}");
        assert!(!texts.contains(&"类别戊"), "{texts:?}");
        assert_eq!(scored.stats.dropped_ambiguous, 1);
        assert_eq!(scored.stats.dropped_category, 1);
        // 豁免不是无声的：「类别丙」本该被 ambiguous 门槛删掉（计数 2 < 5），靠类别位豁免；
        // 「基础乙」本该被 min_category_count 删掉（计数 0 < 2），靠基础位豁免。
        assert_eq!(scored.stats.exempt_ambiguous, 1);
        assert_eq!(scored.stats.exempt_min_category, 1);
    }

    /// 基础层预留名额排在类别层前面：低频的基础层 3+ 字词必须活下来。
    #[test]
    fn basic_words_get_reserved_slots_before_category() {
        // 2 个 ≤2 字词 + 1 个低频基础词 + 1 个低频类别词 + 2 个高频普通词。
        // 上限 5：≤2 字 2 个 + 基础 1 个（预留）+ 类别 1 个（预留）+ 高频普通词 1 个。
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry("你好", "ni hao", 100, 1.0, 0),
            entry("基础词", "ji chu ci", 10, 1.0, FLAG_BASIC),
            entry("类别甲", "lei bie jia", 10, 1.0, FLAG_CATEGORY),
            entry("高频词", "gao pin ci", 100, 1.0, 0),
            entry("另一高", "ling yi gao", 100, 1.0, 0),
            entry("普通低", "pu tong di", 10, 1.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[("高频词", 200), ("另一高", 100)]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 5,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"基础词"), "{texts:?}");
        assert!(texts.contains(&"类别甲"), "{texts:?}");
        assert!(texts.contains(&"高频词"), "{texts:?}");
        assert!(!texts.contains(&"普通低"), "{texts:?}");
        assert_eq!(scored.entries.len(), 5);
        assert_eq!(scored.stats.reserved_basic, 1);
        assert_eq!(scored.stats.reserved_category, 1);
        assert_eq!(scored.stats.pruned_basic, 0);
        assert_eq!(scored.stats.pruned_category, 0);
        assert_eq!(scored.stats.pruned, 2);
    }

    /// 名额不够时按 基础 → 类别 → 其余 的顺序截断：基础层先占满，类别层整档让位。
    #[test]
    fn basic_reservation_is_served_before_category_and_overflow_is_counted() {
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry("基础甲", "ji chu jia", 30, 1.0, FLAG_BASIC),
            entry("基础乙", "ji chu yi", 20, 1.0, FLAG_BASIC),
            entry("类别甲", "lei bie jia", 999, 1.0, FLAG_CATEGORY),
            entry("类别乙", "lei bie yi", 998, 1.0, FLAG_CATEGORY),
            entry("普通词", "pu tong ci", 1000, 1.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 3,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        // 名额 3 - 1 个 ≤2 字词 = 2：全给基础层（c_eff 高的先占）。
        assert_eq!(texts, vec!["大", "基础甲", "基础乙"]);
        assert_eq!(scored.stats.reserved_basic, 2);
        assert_eq!(scored.stats.reserved_category, 0);
        assert_eq!(scored.stats.pruned_basic, 0);
        assert_eq!(scored.stats.pruned_category, 2);
        // pruned 是总数：类别层裁 2 + 其余档裁 1（「普通词」）。
        assert_eq!(scored.stats.pruned, 3);
    }

    /// 同时带基础位与类别位的词条由基础层先认领，只算一份预留名额。
    #[test]
    fn word_with_both_bits_is_counted_at_the_basic_tier() {
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry(
                "双层词",
                "shuang ceng ci",
                10,
                1.0,
                FLAG_BASIC | FLAG_CATEGORY,
            ),
        ];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 2,
                min_category_count: 0,
                logp_total: None,
            },
        );
        assert_eq!(scored.entries.len(), 2);
        assert_eq!(scored.stats.reserved_basic, 1);
        assert_eq!(scored.stats.reserved_category, 0);
    }

    /// κ=0、计数 0、先验 0 时 c_eff 恰好为 0：普通条目必须丢（logp 会是 -inf），但带层级位
    /// 的保留条目必须留下——它们的存活靠层级预留，不靠语料计数，否则三层嵌套在产物上断掉。
    #[test]
    fn zero_c_eff_reserved_entries_survive_but_plain_ones_do_not() {
        let vocab = vec![
            entry("好", "hao", 100, 1.0, 0),
            entry("基础怪", "ji chu guai", 5, 0.0, FLAG_BASIC),
            entry("类别怪", "lei bie guai", 5, 0.0, FLAG_CATEGORY),
            entry("普通怪", "pu tong guai", 5, 0.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[("好", 10)]),
            &ScoreParams {
                kappa: 0.0,
                ambiguous_min_count: 5,
                max_entries: 1000,
                min_category_count: 0,
                logp_total: None,
            },
        );
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"基础怪"), "{texts:?}");
        assert!(texts.contains(&"类别怪"), "{texts:?}");
        assert!(!texts.contains(&"普通怪"), "{texts:?}");
        assert_eq!(scored.stats.pruned, 1);
        assert_eq!(scored.stats.kept, 3);
        assert_eq!(scored.stats.reserved_basic, 1);
        assert_eq!(scored.stats.reserved_category, 1);
    }

    /// max_entries = 0 表示不设上限：一条都不裁。
    #[test]
    fn zero_max_entries_keeps_everything() {
        let vocab = vec![
            entry("大", "da", 100, 1.0, 0),
            entry("类别甲", "lei bie jia", 10, 1.0, FLAG_CATEGORY),
            entry("普通低", "pu tong di", 10, 1.0, 0),
        ];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 0,
                min_category_count: 0,
                logp_total: None,
            },
        );
        assert_eq!(scored.entries.len(), 3);
        assert_eq!(scored.stats.pruned, 0);
        assert_eq!(scored.stats.pruned_category, 0);
        assert_eq!(scored.stats.reserved_category, 1);
    }
}
