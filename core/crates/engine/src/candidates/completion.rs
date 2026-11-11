//! 词补全（spec §7.3，2026-09-23 修订（分期 3.5）；2026-09-24 修订（分期 4）R2）：只在输入末尾算，
//! 只作候选，不进整句与词图；以「完整匹配 = 否」并入前缀候选的统一归并。
//!
//! 触发：末节点的束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥
//! `completion_min_syllables` 的全覆盖路径（全覆盖路径都从剩余键起点 0 出发）。只取其中分数最高
//! 的一条，以它的音节序列（各弧词的规范键依次拼接）调 `Lexicon::lookup_prefix`（只查 base），取
//! `completion_candidates` 条；分数用 `Scorer::prefix_score`（前词 = 词图上下文，拼写惩罚为 0）。
//! 多路径补全等 `SpanCache`（分期 5）。
use pinyin::SyllableSpec;

use crate::candidates::prefix::Ranked;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;
use crate::scorer::Scorer;

pub fn completions(lattice: &Lattice, scorer: &Scorer<'_>, config: &EngineConfig) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let best = lattice
        .best_traces(usize::MAX)
        .iter()
        .filter_map(|trace| exact_syllables(trace, &lexicon))
        .find(|syllables| syllables.len() >= config.completion_min_syllables);
    let Some(syllables) = best else {
        return Vec::new();
    };
    let key_span = lattice.key_count();
    // 触发补全的路径全 Exact：拼写惩罚为 0
    let spelling = SpellingStats {
        exact_keys: u8::try_from(key_span).unwrap_or(u8::MAX),
        ..SpellingStats::default()
    };
    let typed_syllables = syllables.len();
    let specs: Vec<SyllableSpec> = syllables.into_iter().map(SyllableSpec::exact).collect();
    let mut ranked: Vec<_> = lexicon
        .lookup_prefix(&specs, config.completion_candidates)
        .into_iter()
        .map(|word_id| {
            let syllables = lexicon.key_of(word_id).map_or(0, |key| key.len());
            Ranked {
                correction: 0,
                word_id,
                key_span,
                syllables,
                added_syllables: syllables.saturating_sub(typed_syllables),
                exact: true,
                complete: false,
                score: scorer.prefix_score(lattice.context(), word_id, &spelling),
            }
        })
        .collect();
    ranked.sort_by(|a, b| {
        a.added_syllables
            .cmp(&b.added_syllables)
            .then(b.score.total_cmp(&a.score))
            .then_with(|| lexicon.key_of(a.word_id).cmp(&lexicon.key_of(b.word_id)))
            .then_with(|| lexicon.text(a.word_id).cmp(&lexicon.text(b.word_id)))
            .then(a.word_id.cmp(&b.word_id))
    });
    ranked.truncate(config.completion_candidates);
    ranked
}

/// 路径全由全 `Exact` 的词弧组成时，返回它的音节序列；含占位弧或非精确弧返回 None。
fn exact_syllables(trace: &Trace<'_>, lexicon: &Lexicon<'_>) -> Option<Vec<u16>> {
    let mut syllables = Vec::new();
    for arc in &trace.arcs {
        let word = arc.word.filter(|_| arc.spelling.is_exact())?;
        syllables.extend(lexicon.key_of(word)?);
    }
    Some(syllables)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::sample_base_with_lm;
    use pinyin::InputScheme;

    fn completed(base: &Base, config: &EngineConfig, keys: &[u8]) -> Vec<String> {
        let scorer = Scorer::for_base(base, config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, config, keys, Context::Start);
        completions(&lattice, &scorer, config)
            .into_iter()
            .map(|r| base.dict.text(r.word_id).unwrap().to_string())
            .collect()
    }

    #[test]
    fn exact_path_of_two_or_more_syllables_triggers() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        assert_eq!(
            completed(&base, &config, b"zhonghuarenmin"),
            ["中华人民共和国"]
        );
        assert_eq!(completed(&base, &config, b"zhonghua"), ["中华人民共和国"]);
    }

    #[test]
    fn short_partial_or_placeholder_paths_do_not_trigger() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        // 单音节不够 2 个
        assert!(completed(&base, &config, b"zhong").is_empty());
        // 末尾简拼：zhonghuar 的末弧含 Abbrev，没有全精确的全覆盖路径
        assert!(completed(&base, &config, b"zhonghuar").is_empty());
        // 下限调到 1：hao 以 hao 开头的更长键 好的 / 好好 / 好得
        let mut one = config.clone();
        one.completion_min_syllables = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的", "好好", "好得"]);
        one.completion_candidates = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的"]);
        assert!(completed(&base, &config, b"").is_empty());
    }

    #[test]
    fn completions_carry_the_full_span_and_the_prefix_score() {
        let base = sample_base_with_lm();
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_base(&base, &config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, b"zhonghua", Context::Start);
        let c = completions(&lattice, &scorer, &config);
        assert_eq!(c.len(), 1);
        assert_eq!((c[0].key_span, c[0].complete, c[0].exact), (8, false, true));
        let zero = SpellingStats {
            exact_keys: 8,
            ..SpellingStats::default()
        };
        assert_eq!(
            c[0].score,
            scorer.prefix_score(Context::Start, c[0].word_id, &zero)
        );
    }
}
