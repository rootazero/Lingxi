//! 词图的弧：终点为某个按键偏移的 (起点, 词)。对每个起点用 `dag::paths_from` 在前缀
//! `keys[..end]` 上枚举音节路径，只留 `key_end == end` 的，每条路径（一个格子）查词取前 N。
//!
//! `tail`：末音节是「只在末尾合法」的半音节（全拼非声母的区间边、双拼单键边）。这类弧只能
//! 出现在当前末节点的输出里，不能被后续弧延伸——见 lattice/mod.rs 顶部说明。
use dict::WordId;
use pinyin::correction::CorrectionBudget;
use pinyin::quanpin::SEPARATOR_KEY;
use pinyin::{InputScheme, SyllableSpec, is_initial};

use crate::config::EngineConfig;
use crate::constants::CORRECTION_LOOKUPS;
use crate::dag::{SpanPath, SpellingStats, paths_for_lattice_endpoint};
use crate::lexicon::Lexicon;

#[derive(Clone, Debug, PartialEq)]
pub struct Arc {
    pub start: usize,
    pub end: usize,
    /// `None` 是占位弧（一个无法解释的按键）。
    pub word: Option<WordId>,
    /// 所在格子（音节路径）的拼写统计：拼写惩罚、取词数、束内平局与候选分层都读它。
    /// 占位弧全 0。
    pub spelling: SpellingStats,
    /// 末音节只在末尾合法：不可被后续弧延伸。
    pub tail: bool,
    /// 每个音节结束后的按键偏移（含折进去的撇号）；占位弧为 `[end]`。
    pub bounds: Vec<usize>,
    /// 词弧：base / 领域词的一元对数概率（只供展示，打分走 `Scorer`），用户词为 0；
    /// 占位弧存占位分。
    pub logp: f32,
}

impl Arc {
    pub fn is_placeholder(&self) -> bool {
        self.word.is_none()
    }
}

/// 终点恰为 `end` 的全部真实弧。`keys` 必须正好是前缀 `keys[..end]`——节点只看前缀，这是
/// 增量正确性的前提；长度不符时按 `keys` 的实际长度算，不 panic。每格 base 取前
/// `span_limit` 个、领域词补剩余槽位、用户词全部追加（spec §7.2）。
pub fn arcs_into(
    lexicon: &Lexicon<'_>,
    config: &EngineConfig,
    keys: &[u8],
    end: usize,
) -> Vec<Arc> {
    let keys = keys.get(..end.min(keys.len())).unwrap_or(&[]);
    let end = keys.len();
    let mut arcs = Vec::new();
    let mut budget = CorrectionBudget::default();
    let mut correction_rows: Vec<(Vec<SyllableSpec>, usize, Vec<WordId>)> = Vec::new();
    let paths = (0..end)
        .filter(|&start| keys.get(start) != Some(&SEPARATOR_KEY))
        .flat_map(|start| {
            paths_for_lattice_endpoint(
                config.scheme.clone(),
                &config.edge_options(),
                keys,
                start,
                config.max_word_syllables,
                config.max_paths_per_start,
                &mut budget,
            )
            .into_iter()
            .filter(move |path| path.key_end() == end)
            .map(move |path| (start, path))
        });
    let (mut corrected, normal): (Vec<_>, Vec<_>) =
        paths.partition(|(_, path)| path.spelling.correction != 0);
    // Keep normal order intact. Reserve short-word lookup opportunities for
    // correction readings anchored by unchanged syllables, before standalone
    // guesses or long sentence-prefix misses spend the shared cap.
    corrected.sort_by_key(|(start, path)| {
        (
            path.spelling.abbrev + path.spelling.partial + path.spelling.fuzzy,
            path.specs.len().max(2),
            std::cmp::Reverse(path.spelling.exact_keys),
            std::cmp::Reverse(*start),
        )
    });
    for (start, path) in normal.into_iter().chain(corrected) {
        let tail = is_tail_half(&config.scheme, keys, &path, start);
        let limit = span_limit(&path.spelling, config);
        let words = match path.spelling.correction {
            0 => lexicon.lookup(&path.specs, limit),
            _ => match correction_rows
                .iter()
                .find(|(specs, cap, _)| specs == &path.specs && *cap == limit)
            {
                Some((_, _, words)) => words.clone(),
                None if correction_rows.len() < CORRECTION_LOOKUPS => {
                    let words = lexicon.lookup(&path.specs, limit);
                    correction_rows.push((path.specs.clone(), limit, words.clone()));
                    words
                }
                None => continue,
            },
        };
        for word in words {
            // Derived aliases are recalled against the input separately. Even an initial
            // full match becomes a prefix arc as soon as another key is appended.
            if lexicon.is_personal_expression(word) {
                continue;
            }
            arcs.push(Arc {
                start,
                end,
                word: Some(word),
                spelling: path.spelling,
                tail,
                bounds: path.bounds.clone(),
                logp: lexicon.logp(word).unwrap_or(0.0),
            });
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
        spelling: SpellingStats::default(),
        tail: false,
        bounds: vec![end],
        logp: score,
    }
}

/// 每格取词数按拼写类型（spec §7.2）：含 `Abbrev` 或 `Partial`（区间音节，一格对应多个键块）取
/// `abbrev_span_candidates`，不论是否同时含 `Fuzzy` / `Correction`；其余（全是完整音节）取
/// `span_candidates`。
pub fn span_limit(spelling: &SpellingStats, config: &EngineConfig) -> usize {
    if spelling.abbrev > 0 || spelling.partial > 0 {
        config.abbrev_span_candidates
    } else {
        config.span_candidates
    }
}

/// 末音节是否「只在末尾合法」：区间音节里，全拼的声母简拼可以出现在任何位置（`is_initial`），
/// 其余区间边（如 `xia`、`ha`）只有在正好结束于 `keys.len()` 时才由 `edges_at` 产出；双拼的
/// 区间边只有末尾单键一种。`SpanPath` 不记录自己的起点，所以调用者（`arcs_into`）把它算过的
/// `start` 传进来：`n >= 2` 时末音节起点是 `path.bounds[n - 2]`，`n == 1` 时就是 `start` 本身。
pub fn is_tail_half(scheme: &InputScheme, keys: &[u8], path: &SpanPath, start: usize) -> bool {
    let Some(last) = path.specs.last() else {
        return false;
    };
    if last.is_exact() {
        return false;
    }
    match scheme {
        InputScheme::DoublePinyin(_) => true,
        InputScheme::NineKey => !pinyin::INITIALS.iter().any(|initial| {
            pinyin::prefix_range(initial).is_some_and(|(lo, hi)| lo == last.lo && hi == last.hi)
        }),
        InputScheme::QuanPin => {
            let n = path.bounds.len();
            let start = if n >= 2 { path.bounds[n - 2] } else { start };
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lexicon::{Lexicon, is_user};
    use crate::testkit::sample_dictionary;
    use dict::{Dictionary, Entry};

    fn lex(dict: &Dictionary) -> Lexicon<'_> {
        Lexicon::new(dict, None)
    }

    fn config(scheme: &str) -> EngineConfig {
        let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        config.correction_enabled = false;
        config
    }

    fn texts<'a>(dict: &'a Dictionary, arcs: impl Iterator<Item = &'a Arc>) -> Vec<&'a str> {
        arcs.map(|a| dict.text(a.word.unwrap()).unwrap()).collect()
    }

    #[test]
    fn xiaohe_hcde_has_word_and_char_arcs_into_four() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&lex(&dict), &config("xiaohe"), b"hcde", 4);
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
                .all(|a| a.spelling.is_exact() && !a.tail)
        );
        // 从 3 出发的末尾单键 e 是半音节：tail
        assert!(
            arcs.iter()
                .filter(|a| a.start == 3)
                .all(|a| a.tail && a.spelling.abbrev == 1)
        );
        let first = arcs.iter().find(|a| a.start == 0).unwrap();
        assert_eq!(first.bounds, vec![2, 4]);
    }

    #[test]
    fn quanpin_xian_marks_tail_half_and_exact_split() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&lex(&dict), &config("quanpin"), b"xian", 4);
        let tails: Vec<&str> = texts(&dict, arcs.iter().filter(|a| a.tail));
        assert!(tails.contains(&"想") && tails.contains(&"先"), "{tails:?}");
        let xian = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("西安"))
            .unwrap();
        assert!(xian.spelling.is_exact() && !xian.tail && xian.start == 0);
        assert_eq!(xian.spelling.exact_keys, 4);
        assert_eq!(xian.bounds, vec![2, 4]);
        let exact_first = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("先") && !a.tail)
            .unwrap();
        assert!(exact_first.spelling.is_exact());
        // 从 3 出发的声母简拼 `n` 可延伸，不是 tail
        assert!(
            arcs.iter()
                .any(|a| a.start == 3 && a.spelling.abbrev == 1 && !a.tail)
        );
        // 末尾半音节 xian（区间）是 Partial
        assert!(arcs.iter().any(|a| a.tail && a.spelling.partial == 1));
    }

    #[test]
    fn shuangpin_single_trailing_key_is_tail() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&lex(&dict), &config("xiaohe"), b"hcd", 3);
        let from2: Vec<&Arc> = arcs.iter().filter(|a| a.start == 2).collect();
        assert!(
            !from2.is_empty()
                && from2
                    .iter()
                    .all(|a| a.tail && a.spelling.abbrev == 1 && !a.spelling.is_exact())
        );
    }

    #[test]
    fn nothing_into_unreadable_key_and_placeholder_shape() {
        let dict = sample_dictionary();
        assert!(arcs_into(&lex(&dict), &config("quanpin"), b"i", 1).is_empty());
        let arc = placeholder(1, -30.0);
        assert!(arc.is_placeholder() && arc.start == 0 && arc.end == 1);
        assert_eq!(arc.bounds, vec![1]);
        assert_eq!(arc.logp, -30.0);
        assert!(!arc.tail);
        assert_eq!(arc.spelling, SpellingStats::default());
    }

    #[test]
    fn abbrev_cells_get_the_larger_limit() {
        let dict = sample_dictionary();
        let mut config = config("quanpin");
        config.span_candidates = 1;
        config.abbrev_span_candidates = 2;
        let arcs = arcs_into(&lex(&dict), &config, b"x", 1);
        assert_eq!(arcs.len(), 2);
        let arcs = arcs_into(&lex(&dict), &config, b"hao", 3);
        assert_eq!(arcs.iter().filter(|a| a.start == 0).count(), 1);
    }

    #[test]
    fn arcs_never_start_on_a_separator() {
        let dict = sample_dictionary();
        let arcs = arcs_into(&lex(&dict), &config("quanpin"), b"wo'ai", 5);
        assert!(arcs.iter().all(|a| a.start != 2), "{arcs:?}");
        let ai = arcs
            .iter()
            .find(|a| dict.text(a.word.unwrap()) == Some("爱"))
            .unwrap();
        assert_eq!((ai.start, ai.bounds.clone()), (3, vec![5]));
    }

    #[test]
    fn span_limit_is_driven_by_spelling_kinds() {
        let config = config("quanpin");
        let stats = |abbrev, partial, fuzzy, correction| SpellingStats {
            abbrev,
            partial,
            fuzzy,
            correction,
            exact_keys: 0,
        };
        assert_eq!(span_limit(&stats(0, 0, 0, 0), &config), 6);
        assert_eq!(span_limit(&stats(1, 0, 0, 0), &config), 20);
        assert_eq!(span_limit(&stats(0, 1, 0, 0), &config), 20);
        assert_eq!(span_limit(&stats(0, 0, 1, 0), &config), 6);
        assert_eq!(span_limit(&stats(0, 0, 0, 1), &config), 6);
        assert_eq!(span_limit(&stats(1, 0, 0, 1), &config), 20);
    }

    #[test]
    fn correction_arcs_carry_their_count() {
        let dict = sample_dictionary();
        // nigao：gao 邻键纠错成 hao（g→h），「你好」来自含 1 条纠错边的格子
        let mut corrected = config("quanpin");
        corrected.correction_enabled = true;
        let arcs = arcs_into(&lex(&dict), &corrected, b"nigao", 5);
        let nihao = arcs
            .iter()
            .find(|a| a.start == 0 && dict.text(a.word.unwrap()) == Some("你好"))
            .unwrap();
        assert_eq!(nihao.spelling.correction, 1);
        assert_eq!(nihao.spelling.exact_keys, 2);
        // 默认关纠错
        assert!(
            arcs_into(&lex(&dict), &config("quanpin"), b"nigao", 5)
                .iter()
                .all(|a| a.spelling.correction == 0)
        );
    }

    #[test]
    fn user_words_join_every_cell_beyond_the_base_limit() {
        let dict = sample_dictionary();
        let user = Dictionary::from_entries(vec![
            Entry::new("昊", "hao", 1).unwrap(),
            Entry::new("蒿", "hao", 1).unwrap(),
        ])
        .unwrap();
        let mut config = config("quanpin");
        config.span_candidates = 1;
        let arcs = arcs_into(&Lexicon::new(&dict, Some(&user)), &config, b"hao", 3);
        let exact: Vec<&Arc> = arcs
            .iter()
            .filter(|a| a.start == 0 && a.spelling.is_exact())
            .collect();
        // base 截到 1 个（好），两个用户词不参与截断
        assert_eq!(exact.len(), 3);
        assert_eq!(exact.iter().filter(|a| is_user(a.word.unwrap())).count(), 2);
        assert!(
            exact
                .iter()
                .filter(|a| is_user(a.word.unwrap()))
                .all(|a| a.logp == 0.0)
        );
    }
}
