//! 词图与束搜索（spec §7.2）。
//!
//! 节点是按键偏移 0..=n，节点 j 只由 `keys[..j]` 与首词上下文决定，所以追加键只算新节点、
//! 退格只弹末节点；上下文变化（部分上屏、`reset`）整体重放。每个节点有两束：可延伸路径
//! `paths` 与末尾半音节路径 `tail` 分开保留正常路径（每束 ≤ width）；纠错路径在整个节点
//! 共享独立额度，附在正常路径之后。`tail` 只在该节点是末节点时参与输出。
//! 占位弧只在「落在 j 的可延伸弧为空」时加，从 j-1 的 `paths` 出发；因此每个节点的 `paths`
//! 非空（归纳自虚根），路径总能走通。
pub mod arcs;
pub mod beam;
mod history;

use crate::config::EngineConfig;
use crate::constants::STATE_PATHS_PER_WORD;
use crate::scorer::{Context, Scorer};
use arcs::{Arc, arcs_into, placeholder};
use beam::{Node, PartialPath};

#[derive(Clone, Debug, PartialEq)]
pub struct Lattice {
    nodes: Vec<Node>,
    ctx: Context,
    corrected_prefixes: Vec<Vec<Arc>>,
}

/// 从终点回溯出的一条全覆盖路径，弧按从前到后排列。
#[derive(Clone, Debug, PartialEq)]
pub struct Trace<'a> {
    pub score: f32,
    #[cfg(feature = "join-competition")]
    pub(crate) protected: bool,
    pub correction: u8,
    /// 整条路径 `Exact` 边覆盖的键数（束内同分时的次序键）。
    pub exact_keys: u16,
    /// 整条路径上简拼音节边与末尾半音节边的计数：整句候选按「二者之和是否为 0」分层（spec §7.3 R1）。
    pub abbrev: u16,
    pub partial: u16,
    pub arcs: Vec<&'a Arc>,
}

impl Lattice {
    pub fn new(ctx: Context) -> Lattice {
        Lattice {
            nodes: vec![Node::root(ctx)],
            ctx,
            corrected_prefixes: vec![Vec::new()],
        }
    }

    pub(crate) fn corrected_prefixes(&self) -> impl Iterator<Item = &Arc> {
        self.corrected_prefixes.iter().flatten()
    }

    pub fn context(&self) -> Context {
        self.ctx
    }

    /// 已覆盖的键数（节点数 - 1）。
    pub fn key_count(&self) -> usize {
        self.nodes.len().saturating_sub(1)
    }

    pub fn rebuild(
        &mut self,
        scorer: &Scorer<'_>,
        config: &EngineConfig,
        keys: &[u8],
        ctx: Context,
    ) {
        *self = Lattice::new(ctx);
        for end in 1..=keys.len() {
            self.extend(scorer, config, &keys[..end]);
        }
    }

    /// `keys` 是加上新键后的全部剩余键。长度与节点数不符（调用方失配）时整体重放，不 panic。
    pub fn push_key(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8]) {
        if keys.len() != self.nodes.len() {
            let ctx = self.ctx;
            return self.rebuild(scorer, config, keys, ctx);
        }
        self.extend(scorer, config, keys);
    }

    /// 前提：`keys.len() == self.nodes.len()`。取词经 `scorer` 的 `Lexicon`（base 与用户两本）。
    fn extend(&mut self, scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8]) {
        let end = keys.len();
        let mut arcs = arcs_into(&scorer.lexicon(), config, keys, end);
        if !arcs
            .iter()
            .any(|arc| !arc.tail && arc.spelling.correction == 0)
        {
            arcs.push(placeholder(end, config.placeholder_score));
        }
        self.corrected_prefixes.push(
            arcs.iter()
                .filter(|arc| arc.start == 0 && arc.spelling.correction != 0)
                .cloned()
                .collect(),
        );
        let mut candidates = Vec::new();
        for arc in arcs {
            let Some(from) = self.nodes.get(arc.start) else {
                continue;
            };
            for (index, prev) in from.paths.iter().enumerate() {
                if let Some(path) = prev.extend(index, &arc, scorer) {
                    candidates.push(path);
                }
            }
        }
        let lexicon = scorer.lexicon();
        let node = Node::from_candidates(
            candidates,
            config.beam_width,
            STATE_PATHS_PER_WORD,
            &self.nodes,
            &lexicon,
            keys,
        );
        self.nodes.push(node);
    }

    pub fn pop_key(&mut self) {
        if self.nodes.len() > 1 {
            self.nodes.pop();
            self.corrected_prefixes.pop();
        }
    }

    /// 终点前 `limit` 条路径（两束合并、分数降序）回溯成弧序列；没有键时为空。
    pub fn best_traces(&self, limit: usize) -> Vec<Trace<'_>> {
        let Some(last) = self.nodes.last().filter(|_| self.nodes.len() > 1) else {
            return Vec::new();
        };
        last.best(limit)
            .into_iter()
            .map(|path| self.trace(path))
            .collect()
    }

    fn trace<'a>(&'a self, path: &'a PartialPath) -> Trace<'a> {
        let mut arcs = Vec::new();
        let mut current = Some(path);
        while let Some(p) = current {
            if let Some(arc) = &p.arc {
                arcs.push(arc);
            }
            current = p
                .back
                .and_then(|(node, index)| self.nodes.get(node)?.paths.get(index));
        }
        arcs.reverse();
        let (abbrev, partial) = arcs.iter().fold((0u16, 0u16), |(a, p), arc| {
            (
                a.saturating_add(u16::from(arc.spelling.abbrev)),
                p.saturating_add(u16::from(arc.spelling.partial)),
            )
        });
        Trace {
            #[cfg(feature = "join-competition")]
            protected: path.protected(),
            correction: path.correction,
            score: path.score,
            exact_keys: path.exact_keys,
            abbrev,
            partial,
            arcs,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use pinyin::InputScheme;

    fn config(scheme: &str) -> EngineConfig {
        EngineConfig::new(InputScheme::by_name(scheme).unwrap())
    }

    fn built(base: &Base, config: &EngineConfig, keys: &[u8]) -> Lattice {
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(base, config),
            config,
            keys,
            Context::Start,
        );
        lattice
    }

    fn texts(base: &Base, trace: &Trace<'_>, keys: &[u8]) -> Vec<String> {
        trace
            .arcs
            .iter()
            .map(|a| match a.word {
                Some(w) => base.dict.text(w).unwrap().to_string(),
                None => String::from_utf8_lossy(&keys[a.start..a.end]).into_owned(),
            })
            .collect()
    }

    #[test]
    fn single_word_wins_hcde() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, &config("xiaohe"), b"hcde");
        let traces = lattice.best_traces(3);
        assert_eq!(texts(&base, &traces[0], b"hcde"), vec!["好的"]);
        assert_eq!(lattice.key_count(), 4);
        assert!(traces[0].score > traces[1].score);
    }

    #[test]
    fn language_model_flips_woxian() {
        let with_lm = sample_base_with_lm();
        let lattice = built(&with_lm, &config("quanpin"), b"woxian");
        assert_eq!(
            texts(&with_lm, &lattice.best_traces(1)[0], b"woxian"),
            vec!["我", "线"]
        );
        let without = Base::from_dictionary(sample_dictionary());
        let lattice = built(&without, &config("quanpin"), b"woxian");
        assert_eq!(
            texts(&without, &lattice.best_traces(1)[0], b"woxian"),
            vec!["我", "先"]
        );
    }

    #[test]
    fn placeholders_keep_paths_connected() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, &config("quanpin"), b"iu");
        let traces = lattice.best_traces(1);
        assert_eq!(texts(&base, &traces[0], b"iu"), vec!["i", "u"]);
        assert!((traces[0].score + 60.0).abs() < 1e-3);
        assert!(traces[0].arcs.iter().all(|a| a.is_placeholder()));
    }

    #[test]
    fn placeholder_in_the_middle_keeps_context() {
        let base = sample_base_with_lm();
        let lattice = built(&base, &config("quanpin"), b"woiai");
        let trace = &lattice.best_traces(1)[0];
        assert_eq!(texts(&base, trace, b"woiai"), vec!["我", "i", "爱"]);
        // 占位弧不改前文：爱 仍以 我 为前词命中 bigram（-0.5），总分 = -1.0 - 30 - 0.5
        assert!((trace.score + 31.5).abs() < 0.01);
    }

    #[test]
    fn pop_key_restores_previous_state() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let mut lattice = built(&base, &cfg, b"woai");
        lattice.push_key(&Scorer::for_base(&base, &cfg), &cfg, b"woaib");
        lattice.pop_key();
        assert_eq!(lattice, built(&base, &cfg, b"woai"));
        let mut empty = Lattice::new(Context::Start);
        empty.pop_key();
        assert_eq!(empty.key_count(), 0);
        assert!(empty.best_traces(3).is_empty());
    }

    #[test]
    fn mismatched_push_falls_back_to_rebuild() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let mut lattice = Lattice::new(Context::Start);
        lattice.push_key(&Scorer::for_base(&base, &cfg), &cfg, b"woai");
        assert_eq!(lattice, built(&base, &cfg, b"woai"));
    }

    #[test]
    fn tail_paths_only_feed_output() {
        let base = Base::from_dictionary(sample_dictionary());
        let cfg = config("quanpin");
        // xia 的末节点：想/先/线 只能来自 tail 束
        let lattice = built(&base, &cfg, b"xia");
        let words = texts(&base, &lattice.best_traces(1)[0], b"xia");
        assert_eq!(words.len(), 1);
        assert!(["想", "先", "线"].contains(&words[0].as_str()), "{words:?}");
        // 再加 n：节点 3 的 tail 路径不能延伸，xian 由 [xian]/[xi an] 从头解释
        let lattice = built(&base, &cfg, b"xian");
        let words = texts(&base, &lattice.best_traces(1)[0], b"xian");
        assert_eq!(words, vec!["先"]);
    }

    #[test]
    fn exact_keys_accumulate_along_the_path() {
        let base = sample_base_with_lm();
        let lattice = built(&base, &config("quanpin"), b"woaibeijing");
        let best = &lattice.best_traces(1)[0];
        assert_eq!(best.exact_keys, 11);
        // 末尾半音节 / 简拼不计精确键
        let lattice = built(&base, &config("quanpin"), b"woaib");
        let best = &lattice.best_traces(1)[0];
        assert_eq!(best.exact_keys, 4);
    }

    #[test]
    fn abbreviation_now_costs_its_penalty() {
        let base = sample_base_with_lm();
        let cfg = config("quanpin");
        let exact = built(&base, &cfg, b"nihao").best_traces(1)[0].score;
        let abbrev = built(&base, &cfg, b"nih").best_traces(1)[0].score;
        // 你好：句首 bigram -1.2；nih 走 h 简拼，多一份简拼惩罚
        assert!((exact + 1.2).abs() < 0.01, "{exact}");
        assert!(
            (abbrev - (exact + cfg.abbrev_penalty)).abs() < 0.01,
            "{abbrev}"
        );
    }

    #[test]
    fn abbrev_and_partial_counts_accumulate_along_the_path() {
        let cfg = config("quanpin");
        let with_lm = sample_base_with_lm();
        // nih：你好 走 [ni, h]，h 是声母简拼
        let lattice = built(&with_lm, &cfg, b"nih");
        let best = &lattice.best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (1, 0));
        // xia（无语言模型）：末尾半音节 xia → 先
        let plain = Base::from_dictionary(sample_dictionary());
        let lattice = built(&plain, &cfg, b"xia");
        let best = &lattice.best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (0, 1));
        let lattice = built(&with_lm, &cfg, b"woaibeijing");
        let best = &lattice.best_traces(1)[0];
        assert_eq!((best.abbrev, best.partial), (0, 0));
    }

    #[cfg(feature = "join-competition")]
    fn joined_base() -> (Base, dict::WordId) {
        let dict = dict::Dictionary::parse_tsv(
            "小\txiao\t100\n鹿\tlu\t20\n路\tlu\t30\n露\tlu\t40\n陆\tlu\t500\n地\tdi\t100\n\
             小鹿\txiao lu\t3000\n小路\txiao lu\t2000\n小露\txiao lu\t1000\n",
        )
        .unwrap();
        let left = dict.entries().find(|word| word.text == "小").unwrap().id;
        let rows = vec![Vec::new(); dict.len()];
        let lm = lm::LanguageModel::from_tables(lm::LmTables::from_rows(rows, Vec::new()).unwrap());
        (
            Base {
                lm: Some(lm),
                ..Base::from_dictionary(dict)
            },
            left,
        )
    }

    #[cfg(feature = "join-competition")]
    #[test]
    fn joined_competitor_survives_width_and_same_last_word_limits() {
        let (base, left) = joined_base();
        let ctx = Context::Word(left);
        let keys = b"ludi";
        for width in [STATE_PATHS_PER_WORD, crate::constants::BEAM_WIDTH] {
            let mut cfg = config("quanpin");
            cfg.beam_width = width;
            let memo = crate::scorer::JoinedWords::default();
            let scorer = Scorer::for_base(&base, &cfg).with_joined_words(Some(left), &memo);
            let mut lattice = Lattice::new(ctx);
            for end in 1..=keys.len() {
                let mut rebuilt = Lattice::new(ctx);
                rebuilt.rebuild(&scorer, &cfg, &keys[..end], ctx);
                lattice.push_key(&scorer, &cfg, &keys[..end]);
                assert_eq!(lattice, rebuilt);
                lattice.pop_key();
                lattice.push_key(&scorer, &cfg, &keys[..end]);
                assert_eq!(lattice, rebuilt);
                if end == 2 {
                    assert_eq!(texts(&base, &lattice.best_traces(1)[0], b"lu"), ["鹿"]);
                }
            }
            let traces = lattice.best_traces(usize::MAX);
            let exact = traces
                .iter()
                .filter(|trace| {
                    trace
                        .arcs
                        .iter()
                        .all(|arc| arc.word.is_some() && arc.spelling.is_exact())
                })
                .count();
            assert_eq!(exact, STATE_PATHS_PER_WORD);
            assert!(traces.iter().any(|trace| trace.partial > 0));
            assert_eq!(traces.iter().filter(|trace| trace.protected).count(), 1);
            let protected = traces.iter().find(|trace| trace.protected).unwrap();
            assert_eq!(texts(&base, protected, keys), ["陆", "地"]);
            let plain = Scorer::for_base(&base, &cfg);
            let mut without_join = Lattice::new(ctx);
            without_join.rebuild(&plain, &cfg, keys, ctx);
            let ordinary = &without_join.best_traces(1)[0];
            assert_eq!(protected.score, ordinary.score);
            assert_eq!(protected.arcs, ordinary.arcs);
            let expected = if cfg!(feature = "limit-prefix-join") {
                "陆"
            } else {
                "鹿"
            };
            assert_eq!(texts(&base, &traces[0], keys), [expected, "地"]);
            let sentences =
                crate::candidates::sentence::sentences(&lattice, &scorer.lexicon(), keys, 2);
            assert_eq!(sentences.iter().filter(|s| s.correction == 0).count(), 2);
            assert!(sentences.iter().any(|s| s.text == "陆地" && s.all_exact));
        }
    }

    #[cfg(feature = "join-competition")]
    #[test]
    fn joined_competitor_requires_a_gain_and_a_fully_exact_path() {
        let (base, left) = joined_base();
        let ctx = Context::Word(left);
        let mut cfg = config("quanpin");
        for (keys, enabled) in [(b"lud".as_slice(), true), (b"luz", true), (b"ludi", false)] {
            cfg.joined_word_context = enabled;
            let memo = crate::scorer::JoinedWords::default();
            let scorer = Scorer::for_base(&base, &cfg).with_joined_words(Some(left), &memo);
            let mut lattice = Lattice::new(ctx);
            lattice.rebuild(&scorer, &cfg, keys, ctx);
            let traces = lattice.best_traces(usize::MAX);
            assert!(!traces.is_empty());
            assert!(traces.iter().all(|trace| !trace.protected));
        }
    }

    #[cfg(feature = "join-competition")]
    #[test]
    fn joined_short_word_keeps_the_only_available_slot() {
        let (base, left) = joined_base();
        for width in [1, STATE_PATHS_PER_WORD] {
            let mut cfg = config("quanpin");
            cfg.beam_width = width;
            let memo = crate::scorer::JoinedWords::default();
            let scorer = Scorer::for_base(&base, &cfg).with_joined_words(Some(left), &memo);
            let mut lattice = Lattice::new(Context::Word(left));
            lattice.rebuild(&scorer, &cfg, b"lu", Context::Word(left));
            let sentences =
                crate::candidates::sentence::sentences(&lattice, &scorer.lexicon(), b"lu", 1);
            assert_eq!(sentences[0].text, "鹿", "width={width}");
        }
    }
}
