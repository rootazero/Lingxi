//! 词补全（spec §7.3，2026-09-23 修订（分期 3.5））：只在输入末尾算，只作候选，不进整句与词图。
//!
//! 触发：末节点的束中存在一条不含占位弧、每条弧都全 `Exact`、音节总数 ≥
//! `completion_min_syllables` 的全覆盖路径（全覆盖路径都从剩余键起点 0 出发）。只取其中分数最高
//! 的一条，以它的音节序列（各弧词的规范键依次拼接）调 `Lexicon::lookup_prefix`（只查 base），取
//! `completion_candidates` 条。多路径补全等 `SpanCache`（分期 5）。
use lingxi_dict::WordId;
use lingxi_pinyin::SyllableSpec;

use crate::config::EngineConfig;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;

pub fn completions(lattice: &Lattice, lexicon: &Lexicon<'_>, config: &EngineConfig) -> Vec<WordId> {
    let best = lattice
        .best_traces(usize::MAX)
        .iter()
        .filter_map(|trace| exact_syllables(trace, lexicon))
        .find(|syllables| syllables.len() >= config.completion_min_syllables);
    let Some(syllables) = best else {
        return Vec::new();
    };
    let specs: Vec<SyllableSpec> = syllables.into_iter().map(SyllableSpec::exact).collect();
    lexicon.lookup_prefix(&specs, config.completion_candidates)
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
    use lingxi_pinyin::InputScheme;

    fn completed(base: &Base, config: &EngineConfig, keys: &[u8]) -> Vec<String> {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(base, config),
            config,
            keys,
            Context::Start,
        );
        completions(&lattice, &Lexicon::new(&base.dict, None), config)
            .into_iter()
            .map(|id| base.dict.text(id).unwrap().to_string())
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
        let mut one = config;
        one.completion_min_syllables = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的", "好好", "好得"]);
        one.completion_candidates = 1;
        assert_eq!(completed(&base, &one, b"hao"), ["好的"]);
        assert!(completed(&base, &config, b"").is_empty());
    }
}
