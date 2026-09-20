//! 词图的弧：终点为某个按键偏移的 (起点, 词)。对每个起点用 `dag::paths_from` 在前缀
//! `keys[..end]` 上枚举音节路径，只留 `key_end == end` 的，每条路径（一个格子）查词取前 N。
//!
//! `tail`：末音节是「只在末尾合法」的半音节（全拼非声母的区间边、双拼单键边）。这类弧只能
//! 出现在当前末节点的输出里，不能被后续弧延伸——见 lattice/mod.rs 顶部说明。
use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::quanpin::SEPARATOR_KEY;
use lingxi_pinyin::{INITIALS, InputScheme, SyllableSpec, is_initial, prefix_range};

use crate::config::EngineConfig;
use crate::dag::{SpanPath, paths_from};

#[derive(Clone, Debug, PartialEq)]
pub struct Arc {
    pub start: usize,
    pub end: usize,
    /// `None` 是占位弧（一个无法解释的按键）。
    pub word: Option<WordId>,
    /// 路径上全部音节精确（§7.3 的分层依据）。
    pub exact: bool,
    /// 末音节只在末尾合法：不可被后续弧延伸。
    pub tail: bool,
    /// 每个音节结束后的按键偏移（含折进去的撇号）；占位弧为 `[end]`。
    pub bounds: Vec<usize>,
    /// 一元对数概率；占位弧存占位分。
    pub logp: f32,
}

impl Arc {
    pub fn is_placeholder(&self) -> bool {
        self.word.is_none()
    }
}

/// 终点恰为 `end` 的全部真实弧。`keys` 必须正好是前缀 `keys[..end]`——节点只看前缀，这是
/// 增量正确性的前提；长度不符时按 `keys` 的实际长度算，不 panic。
pub fn arcs_into(dict: &Dictionary, config: &EngineConfig, keys: &[u8], end: usize) -> Vec<Arc> {
    let keys = keys.get(..end.min(keys.len())).unwrap_or(&[]);
    let end = keys.len();
    let mut arcs = Vec::new();
    for start in 0..end {
        // 撇号归前一个音节（quanpin.rs 把紧跟的撇号折进边长），所以不从撇号位置起弧；
        // 折了撇号的同一条弧会从更早的起点、以 end 为终点再出现一次。
        if keys.get(start) == Some(&SEPARATOR_KEY) {
            continue;
        }
        let paths = paths_from(
            config.scheme,
            keys,
            start,
            config.max_word_syllables,
            config.max_paths_per_start,
        );
        for path in paths.into_iter().filter(|p| p.key_end() == end) {
            let exact = path.specs.iter().all(SyllableSpec::is_exact);
            let tail = is_tail_half(config.scheme, keys, &path);
            let limit = if exact {
                config.span_candidates
            } else {
                config.abbrev_span_candidates
            };
            for (word, logp) in top_words(dict, &path.specs, limit) {
                arcs.push(Arc {
                    start,
                    end,
                    word: Some(word),
                    exact,
                    tail,
                    bounds: path.bounds.clone(),
                    logp,
                });
            }
        }
    }
    arcs
}

/// 从 `end - 1` 到 `end` 的占位弧。
pub fn placeholder(end: usize, score: f32) -> Arc {
    Arc {
        start: end.saturating_sub(1),
        end,
        word: None,
        exact: false,
        tail: false,
        bounds: vec![end],
        logp: score,
    }
}

/// 格子查词取前 `limit` 个：区间格子的结果跨多个键块，统一按 (logp 降序, id 升序) 选。
pub fn top_words(dict: &Dictionary, specs: &[SyllableSpec], limit: usize) -> Vec<(WordId, f32)> {
    let mut words: Vec<(WordId, f32)> = dict
        .lookup(specs)
        .into_iter()
        .filter_map(|id| dict.logp(id).map(|logp| (id, logp)))
        .collect();
    words.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    words.truncate(limit);
    words
}

/// 末音节是否「只在末尾合法」：区间音节里，全拼的声母简拼可以出现在任何位置（`is_initial`），
/// 其余区间边（如 `xia`、`ha`）只有在正好结束于 `keys.len()` 时才由 `edges_at` 产出；双拼的
/// 区间边只有末尾单键一种。
pub fn is_tail_half(scheme: InputScheme, keys: &[u8], path: &SpanPath) -> bool {
    let Some(last) = path.specs.last() else {
        return false;
    };
    if last.is_exact() {
        return false;
    }
    match scheme {
        InputScheme::ShuangPin(_) => true,
        InputScheme::QuanPin => {
            let n = path.bounds.len();
            if n < 2 {
                // 单音节路径的起点不在 `path` 里——它是调用者传给 `paths_from` 的
                // `start`，这里拿不到，也没法从 `keys` 切出对应文本；改用「区间是否
                // 恰好等于某个声母简拼的区间」判断：声母简拼在全拼里任何位置都合法，
                // 其余区间边只在末尾出现，两者的数值区间不会重合。
                return !is_initial_abbrev(*last);
            }
            let start = path.bounds[n - 2];
            let end = path.key_end();
            let text = keys
                .get(start..end)
                .and_then(|slice| std::str::from_utf8(slice).ok())
                .unwrap_or("")
                .trim_end_matches('\'');
            !is_initial(text)
        }
    }
}

/// `spec` 的区间是否恰好是某个声母简拼（`INITIALS`）的区间——不依赖按键位置，只看数值。
fn is_initial_abbrev(spec: SyllableSpec) -> bool {
    INITIALS
        .iter()
        .any(|prefix| prefix_range(prefix) == Some((spec.lo, spec.hi)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;

    fn config(scheme: &str) -> EngineConfig {
        EngineConfig::new(InputScheme::by_name(scheme).unwrap())
    }

    fn texts<'a>(dict: &'a Dictionary, arcs: impl Iterator<Item = &'a Arc>) -> Vec<&'a str> {
        arcs.map(|a| dict.text(a.word.unwrap()).unwrap()).collect()
    }

    #[test]
    fn xiaohe_hcde_has_word_and_char_arcs_into_four() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("xiaohe"), b"hcde", 4);
        assert_eq!(
            texts(&dict, arcs.iter().filter(|a| a.start == 0)),
            vec!["好的", "好得"]
        );
        assert_eq!(
            texts(&dict, arcs.iter().filter(|a| a.start == 2)),
            vec!["的", "得", "地"]
        );
        assert!(arcs.iter().all(|a| a.end == 4));
        assert!(
            arcs.iter()
                .filter(|a| a.start != 3)
                .all(|a| a.exact && !a.tail)
        );
        // 从 3 出发的末尾单键 e 是半音节：tail
        assert!(
            arcs.iter()
                .filter(|a| a.start == 3)
                .all(|a| a.tail && !a.exact)
        );
        let first = arcs.iter().find(|a| a.start == 0).unwrap();
        assert_eq!(first.bounds, vec![2, 4]);
    }

    #[test]
    fn quanpin_xian_marks_tail_half_and_exact_split() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("quanpin"), b"xian", 4);
        let tails: Vec<&str> = texts(&dict, arcs.iter().filter(|a| a.tail));
        assert!(tails.contains(&"想") && tails.contains(&"先"), "{tails:?}");
        let xian = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("西安"))
            .unwrap();
        assert!(xian.exact && !xian.tail && xian.start == 0);
        assert_eq!(xian.bounds, vec![2, 4]);
        let exact_first = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("先") && !a.tail)
            .unwrap();
        assert!(exact_first.exact);
        // 从 3 出发的声母简拼 `n` 可延伸，不是 tail
        assert!(arcs.iter().any(|a| a.start == 3 && !a.exact && !a.tail));
    }

    #[test]
    fn shuangpin_single_trailing_key_is_tail() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("xiaohe"), b"hcd", 3);
        let from2: Vec<&Arc> = arcs.iter().filter(|a| a.start == 2).collect();
        assert!(!from2.is_empty() && from2.iter().all(|a| a.tail && !a.exact));
    }

    #[test]
    fn nothing_into_unreadable_key_and_placeholder_shape() {
        let dict = sample_dictionary();
        assert!(arcs_into(&dict, &config("quanpin"), b"i", 1).is_empty());
        let arc = placeholder(1, -30.0);
        assert!(arc.is_placeholder() && arc.start == 0 && arc.end == 1);
        assert_eq!(arc.bounds, vec![1]);
        assert_eq!(arc.logp, -30.0);
        assert!(!arc.tail && !arc.exact);
    }

    #[test]
    fn top_words_truncates_by_logp_then_id() {
        let dict = sample_dictionary();
        let (lo, hi) = lingxi_pinyin::prefix_range("x").unwrap();
        let top = top_words(&dict, &[SyllableSpec::range(lo, hi)], 3);
        assert_eq!(top.len(), 3);
        let names: Vec<&str> = top.iter().map(|(id, _)| dict.text(*id).unwrap()).collect();
        // 先 4000 与 行(xing) 4000 并列最高，按 id 升序；第三是 想 3500
        assert!(
            names[..2].contains(&"先") && names[..2].contains(&"行"),
            "{names:?}"
        );
        assert_eq!(names[2], "想");
        assert!(top[0].1 >= top[1].1 && top[1].1 >= top[2].1);
    }

    #[test]
    fn abbrev_cells_get_the_larger_limit() {
        let dict = sample_dictionary();
        let mut config = config("quanpin");
        config.span_candidates = 1;
        config.abbrev_span_candidates = 2;
        let arcs = arcs_into(&dict, &config, b"x", 1);
        assert_eq!(arcs.len(), 2);
        let arcs = arcs_into(&dict, &config, b"hao", 3);
        assert_eq!(arcs.iter().filter(|a| a.start == 0).count(), 1);
    }

    #[test]
    fn arcs_never_start_on_a_separator() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&dict, &config("quanpin"), b"wo'ai", 5);
        assert!(arcs.iter().all(|a| a.start != 2), "{arcs:?}");
        let ai = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("爱"))
            .unwrap();
        assert_eq!((ai.start, ai.bounds.clone()), (3, vec![5]));
    }
}
