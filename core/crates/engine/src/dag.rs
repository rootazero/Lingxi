//! 从某个按键偏移出发枚举音节路径，也就是词图的格子。全拼靠 DAG 边表达切分歧义，
//! 双拼退化成一条链。计划 3 的整句转换从所有偏移调用它。
use pinyin::correction::{
    CorrectionBudget, CorrectionPass, correction_spans, single_syllable_spans,
};
use pinyin::{Edge, EdgeOptions, InputScheme, SpellingKind, SyllableSpec};

/// 一条音节路径的拼写统计（spec §7.1）：各类非精确边的条数与 `Exact` 边消耗的键数。
/// 拼写惩罚（`Scorer::spelling_penalty`）、取词数（`arcs::span_limit`）、束内平局与候选分层都读它。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct SpellingStats {
    pub abbrev: u8,
    pub partial: u8,
    pub fuzzy: u8,
    pub correction: u8,
    /// `Exact` 边消耗的键数（含折进去的撇号）。
    pub exact_keys: u8,
}

impl SpellingStats {
    /// 路径上全是 `Exact` 边。占位弧的统计全 0，也算「是」——调用方要另判占位弧。
    pub fn is_exact(&self) -> bool {
        self.abbrev == 0 && self.partial == 0 && self.fuzzy == 0 && self.correction == 0
    }

    /// 加上一条 `kind` 类、消耗 `len` 键的边后的统计（饱和累加）。
    pub fn with_edge(self, kind: SpellingKind, len: u8) -> SpellingStats {
        let mut next = self;
        match kind {
            SpellingKind::Exact => next.exact_keys = next.exact_keys.saturating_add(len),
            SpellingKind::Abbrev => next.abbrev = next.abbrev.saturating_add(1),
            SpellingKind::Partial => next.partial = next.partial.saturating_add(1),
            SpellingKind::Fuzzy => next.fuzzy = next.fuzzy.saturating_add(1),
            SpellingKind::Correction => next.correction = next.correction.saturating_add(1),
        }
        next
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpanPath {
    pub specs: Vec<SyllableSpec>,
    /// 每个音节结束后的按键偏移（含折进去的撇号）。
    pub bounds: Vec<usize>,
    pub spelling: SpellingStats,
}

impl SpanPath {
    pub fn key_end(&self) -> usize {
        self.bounds.last().copied().unwrap_or(0)
    }
}

/// 从 `start` 出发、最多 `max_syllables` 个音节的所有路径：无纠错路径在前（长音节优先），
/// 开纠错时有独立上限的纠错路径排在其后。
///
/// 两遍枚举（spec §7.1「每条路径最多 1 条 Correction 边」）：第一遍不取纠错边（模糊音边照取），
/// 最多 `cap` 条，结果与关纠错时逐条相同；开纠错时第二遍以「空路径 + 第一遍每条路径」为前缀
/// （root），在前缀末尾插入恰好一条纠错边、再按第一遍的规则延伸。纠错路径因此永远挤不掉无纠错
/// 路径，每条路径也至多含 1 条纠错边。
///
/// 全拼第二遍先处理完整前缀和单音节证明，再处理跨音节证明；相同原始跨度的证明复用，
/// 所有 root 共享探测和有效证明预算，输出仍不超过 `cap`。跨音节证明一次接入全部音节，
/// 不发布只使用半个编辑证明的路径。双拼继续按 root 原顺序分配 `max(1, cap / roots.len())`。
pub fn paths_from(
    scheme: InputScheme,
    options: &EdgeOptions,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
) -> Vec<SpanPath> {
    let mut budget = CorrectionBudget::default();
    paths_from_with_budget(
        scheme,
        options,
        keys,
        start,
        max_syllables,
        cap,
        &mut budget,
    )
}

/// Share correction work across the roots examined for one endpoint.
pub fn paths_from_with_budget(
    scheme: InputScheme,
    options: &EdgeOptions,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
    budget: &mut CorrectionBudget,
) -> Vec<SpanPath> {
    Walker::new(scheme, *options, keys, max_syllables, cap, EdgeMode::Normal)
        .paths(start, options, budget, false)
}

/// L1 lattice endpoint: skip materializing off-end double-pinyin corrections.
pub(crate) fn paths_for_lattice_endpoint(
    scheme: InputScheme,
    options: &EdgeOptions,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
    budget: &mut CorrectionBudget,
) -> Vec<SpanPath> {
    let endpoint_only = matches!(scheme, InputScheme::DoublePinyin(_));
    Walker::new(scheme, *options, keys, max_syllables, cap, EdgeMode::Normal).paths(
        start,
        options,
        budget,
        endpoint_only,
    )
}
/// 双拼零中文候选时，每个键都按单键简拼枚举；不生成模糊音或纠错边。
pub fn shuangpin_fallback_paths_from(
    scheme: InputScheme,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
) -> Vec<SpanPath> {
    let mut walker = Walker::new(
        scheme,
        EdgeOptions::PLAIN,
        keys,
        max_syllables,
        cap,
        EdgeMode::ShuangpinFallback,
    );
    walker.walk(start, true);
    walker.out
}

#[derive(Clone, Copy)]
enum EdgeMode {
    Normal,
    ShuangpinFallback,
}

struct Walker<'a> {
    scheme: InputScheme,
    mode: EdgeMode,
    /// 延伸用的取边开关：构造时强制关纠错，纠错边只经 `correct` 接入。
    options: EdgeOptions,
    keys: &'a [u8],
    max_syllables: usize,
    /// `out` 的长度上限；第二遍按 root 逐个调高。
    cap: usize,
    specs: Vec<SyllableSpec>,
    bounds: Vec<usize>,
    spelling: SpellingStats,
    exact_continuation: bool,
    out: Vec<SpanPath>,
    correction_endpoint: Option<usize>,
    skipped_paths: usize,
}

impl<'a> Walker<'a> {
    fn new(
        scheme: InputScheme,
        options: EdgeOptions,
        keys: &'a [u8],
        max_syllables: usize,
        cap: usize,
        mode: EdgeMode,
    ) -> Walker<'a> {
        Walker {
            scheme,
            mode,
            options: EdgeOptions {
                correction: false,
                ..options
            },
            keys,
            max_syllables,
            cap,
            specs: Vec::new(),
            bounds: Vec::new(),
            spelling: SpellingStats::default(),
            exact_continuation: false,
            out: Vec::new(),
            correction_endpoint: None,
            skipped_paths: 0,
        }
    }

    fn paths(
        mut self,
        start: usize,
        options: &EdgeOptions,
        budget: &mut CorrectionBudget,
        endpoint_only: bool,
    ) -> Vec<SpanPath> {
        self.walk(start, true);
        let mut out = std::mem::take(&mut self.out);
        if options.correction {
            // The complete normal output is still needed as the root snapshot.
            self.correction_endpoint = endpoint_only.then_some(self.keys.len());
            let mut corrected = self.corrections(start, &out, options, self.cap, budget);
            out.append(&mut corrected);
        }
        out
    }

    fn recorded_paths(&self) -> usize {
        self.out.len() + self.skipped_paths
    }

    /// 第二遍：以空路径（起于 `start`）与 `clean` 的每条路径为 root，按 `paths_from` 文档的
    /// 规则分配 `total` 条额度，返回全部纠错路径。
    fn corrections(
        &mut self,
        start: usize,
        clean: &[SpanPath],
        options: &EdgeOptions,
        total: usize,
        budget: &mut CorrectionBudget,
    ) -> Vec<SpanPath> {
        let empty = SpanPath {
            specs: Vec::new(),
            bounds: Vec::new(),
            spelling: SpellingStats::default(),
        };
        let quota = (total / (clean.len() + 1)).max(1);
        let full_pinyin = matches!(self.scheme, InputScheme::QuanPin);
        let mut roots = std::iter::once(&empty).chain(clean).collect::<Vec<_>>();
        if full_pinyin {
            roots
                .sort_by_key(|root| (!root.spelling.is_exact(), std::cmp::Reverse(root.key_end())));
        }
        let passes: &[bool] = if full_pinyin { &[true, false] } else { &[true] };
        let edits: &[CorrectionPass] = if full_pinyin {
            &[CorrectionPass::PreserveLength, CorrectionPass::ChangeLength]
        } else {
            &[CorrectionPass::All]
        };
        let previous = budget.set_pass(CorrectionPass::All);
        // A large insertion alphabet at one root must not starve cheaper edits
        // at another root. Both passes charge the same endpoint counters.
        let continuations: &[bool] = if full_pinyin {
            &[true, false]
        } else {
            &[false]
        };
        for &exact in continuations {
            self.exact_continuation = exact;
            for &single in passes {
                for &edit in edits {
                    budget.set_pass(edit);
                    for root in &roots {
                        let used = self.recorded_paths();
                        if used >= total {
                            break;
                        }
                        if root.specs.len() >= self.max_syllables
                            || (exact && !root.spelling.is_exact())
                        {
                            continue;
                        }
                        self.cap = if full_pinyin {
                            total
                        } else {
                            used + quota.min(total - used)
                        };
                        let at = if root.specs.is_empty() {
                            start
                        } else {
                            root.key_end()
                        };
                        self.specs.clone_from(&root.specs);
                        self.bounds.clone_from(&root.bounds);
                        self.spelling = root.spelling;
                        self.correct(at, options, budget, single);
                    }
                }
            }
        }
        self.exact_continuation = false;
        budget.set_pass(previous);
        std::mem::take(&mut self.out)
    }

    fn walk(&mut self, at: usize, record: bool) {
        if self.recorded_paths() >= self.cap {
            return;
        }
        if record && !self.specs.is_empty() {
            // Charge the same path slots, even when no owned path is needed.
            if self
                .correction_endpoint
                .is_some_and(|end| self.bounds.last().copied().unwrap_or(0) != end)
            {
                self.skipped_paths += 1;
            } else {
                self.out.push(SpanPath {
                    specs: self.specs.clone(),
                    bounds: self.bounds.clone(),
                    spelling: self.spelling,
                });
            }
        }
        if self.specs.len() >= self.max_syllables {
            return;
        }
        // Crossing a standalone exact separator neither records a path nor adds a syllable.
        let at = self.skip_separators(at);
        for edge in self.edges_at(at, &self.options) {
            if self.exact_continuation
                && self.spelling.correction > 0
                && edge.kind != SpellingKind::Exact
            {
                continue;
            }
            self.follow(at, edge);
        }
    }

    /// 第二遍：在 `at` 处只取纠错边（撇号照常跳过），接上后按第一遍的规则延伸。
    fn correct(
        &mut self,
        at: usize,
        options: &EdgeOptions,
        budget: &mut CorrectionBudget,
        single: bool,
    ) {
        let at = self.skip_separators(at);
        if matches!(self.scheme, InputScheme::QuanPin) {
            self.correct_full_pinyin(at, budget, single);
            return;
        }
        for edge in self.edges_at(at, options) {
            if self.recorded_paths() >= self.cap {
                return;
            }
            if edge.kind == SpellingKind::Correction {
                self.follow(at, edge);
            }
        }
    }

    fn skip_separators(&self, mut at: usize) -> usize {
        // NineKey emits a standalone edge for raw 1 and delegates apostrophes
        // to QuanPin. Its shuangpin fallback emits no edges.
        if matches!(self.scheme, InputScheme::NineKey) && matches!(self.mode, EdgeMode::Normal) {
            while matches!(self.keys.get(at), Some(b'1' | b'\'')) {
                at += 1;
            }
            return at;
        }
        while self.keys.get(at) == Some(&b'\'') {
            at += 1;
        }
        at
    }

    fn correct_full_pinyin(&mut self, at: usize, budget: &mut CorrectionBudget, single: bool) {
        let Some(raw) = self.keys.get(at..) else {
            return;
        };
        if raw.strip_suffix(b"'").unwrap_or(raw).len() < 2 {
            return;
        }
        let max_len = pinyin::quanpin::MAX_SYLLABLE_LEN * if single { 1 } else { 2 } + 2;
        let max_end = self.keys.len().min(at + max_len);
        let mut ends = (at + 2..=max_end).rev().collect::<Vec<_>>();
        let is_syllable = |end| {
            std::str::from_utf8(&self.keys[at..end])
                .ok()
                .and_then(pinyin::syllable_id)
                .is_some()
        };
        if single && is_syllable(self.keys.len()) {
            // Shorter corrections of an already complete tail were considered by
            // earlier incremental nodes; keep this root's single-syllable evidence.
            ends = vec![self.keys.len()];
        } else if single {
            ends.sort_by_key(|&end| !is_syllable(end));
        }
        for end in ends {
            let spans = if single {
                single_syllable_spans(self.keys, at, end, budget)
            } else {
                correction_spans(self.keys, at, end, budget)
            };
            for span in spans {
                if !single && span.syllables().len() != 2 {
                    continue;
                }
                if self.recorded_paths() >= self.cap {
                    return;
                }
                if self.specs.len() + span.syllables().len() > self.max_syllables {
                    continue;
                }
                let len = self.specs.len();
                let spelling = self.spelling;
                self.specs
                    .extend(span.syllables().iter().copied().map(SyllableSpec::exact));
                self.bounds.extend_from_slice(span.bounds());
                self.spelling = spelling.with_edge(SpellingKind::Correction, (end - at) as u8);
                // Record only after the whole proof; a cross-boundary edit has no half-path.
                self.walk(end, true);
                self.specs.truncate(len);
                self.bounds.truncate(len);
                self.spelling = spelling;
            }
            // Exhaustion blocks new probes in the generator, but later spans
            // may already have cached proofs from another normal prefix.
        }
    }

    fn edges_at(&self, at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self.mode {
            EdgeMode::Normal => self.scheme.edges_at(self.keys, at, options),
            EdgeMode::ShuangpinFallback => self.scheme.shuangpin_fallback_edges_at(self.keys, at),
        }
    }

    fn follow(&mut self, at: usize, edge: Edge) {
        let next = at + usize::from(edge.len);
        let before = self.spelling;
        self.spelling = before.with_edge(edge.kind, edge.len);
        self.specs.push(edge.spec);
        self.bounds.push(next);
        self.walk(next, true);
        self.specs.pop();
        self.bounds.pop();
        self.spelling = before;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pinyin::{prefix_range, syllable_id};

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    const PLAIN: EdgeOptions = EdgeOptions::PLAIN;

    fn exact_keys(n: u8) -> SpellingStats {
        SpellingStats {
            exact_keys: n,
            ..SpellingStats::default()
        }
    }

    fn xiaohe() -> InputScheme {
        InputScheme::by_name("xiaohe").unwrap()
    }

    #[test]
    fn lattice_endpoint_matches_filtering_full_double_pinyin_walk() {
        let scheme = InputScheme::by_name("microsoft").unwrap();
        let options = EdgeOptions {
            correction: true,
            ..PLAIN
        };
        let repeated = b"mamamamamamamamamama''''''''mamamamamamamamamama";
        let mut saw_skippable_correction = false;
        let mut saw_endpoint_correction = false;
        for keys in [repeated.as_slice(), b"ma'''ma''", b"''''", b"", b"ababab"] {
            for cap in [0, 1, 3, 64, 256] {
                let mut expected_budget = CorrectionBudget::default();
                let unused_budget = format!("{expected_budget:?}");
                // Double-pinyin itself doesn't debit this proof budget. Seed a
                // used budget (including its cache) before sharing it across starts.
                let _ = correction_spans(b"nigao", 2, 5, &mut expected_budget);
                assert_ne!(format!("{expected_budget:?}"), unused_budget);
                let mut actual_budget = expected_budget.clone();
                for start in 0..=keys.len() {
                    let full = paths_from_with_budget(
                        scheme.clone(),
                        &options,
                        keys,
                        start,
                        8,
                        cap,
                        &mut expected_budget,
                    );
                    if keys == repeated && cap == 256 {
                        saw_skippable_correction |= full
                            .iter()
                            .any(|p| p.spelling.correction != 0 && p.key_end() != keys.len());
                        saw_endpoint_correction |= full
                            .iter()
                            .any(|p| p.spelling.correction != 0 && p.key_end() == keys.len());
                    }
                    let expected: Vec<_> = full
                        .into_iter()
                        .filter(|p| p.spelling.correction == 0 || p.key_end() == keys.len())
                        .collect();
                    let actual = paths_for_lattice_endpoint(
                        scheme.clone(),
                        &options,
                        keys,
                        start,
                        8,
                        cap,
                        &mut actual_budget,
                    );
                    // This also checks that the unfiltered normal output is untouched.
                    assert_eq!(actual, expected, "{keys:?}, {start}, {cap}");
                    assert_eq!(format!("{actual_budget:?}"), format!("{expected_budget:?}"));
                }
            }
        }
        assert!(saw_skippable_correction && saw_endpoint_correction);
    }

    #[test]
    fn xiaohe_is_a_chain() {
        let paths = paths_from(xiaohe(), &PLAIN, b"hcde", 0, 8, 64);
        assert_eq!(
            paths,
            vec![
                SpanPath {
                    specs: vec![exact("hao")],
                    bounds: vec![2],
                    spelling: exact_keys(2),
                },
                SpanPath {
                    specs: vec![exact("hao"), exact("de")],
                    bounds: vec![2, 4],
                    spelling: exact_keys(4),
                },
            ]
        );
        assert_eq!(paths[1].key_end(), 4);
    }

    #[test]
    fn quanpin_enumerates_ambiguous_splits() {
        let paths = paths_from(InputScheme::QuanPin, &PLAIN, b"nihao", 0, 8, 64);
        assert_eq!(paths.len(), 11);
        assert_eq!(
            paths[0],
            SpanPath {
                specs: vec![exact("ni")],
                bounds: vec![2],
                spelling: exact_keys(2),
            }
        );
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), exact("hao")],
            bounds: vec![2, 5],
            spelling: exact_keys(5),
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), range("h"), exact("ao")],
            bounds: vec![2, 3, 5],
            spelling: SpellingStats {
                abbrev: 1,
                exact_keys: 4,
                ..SpellingStats::default()
            },
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![range("n")],
            bounds: vec![1],
            spelling: SpellingStats {
                abbrev: 1,
                ..SpellingStats::default()
            },
        }));
        assert!(paths.iter().all(|p| p.key_end() <= 5));
    }

    #[test]
    fn respects_cap_and_max_syllables() {
        assert_eq!(
            paths_from(InputScheme::QuanPin, &PLAIN, b"hao", 0, 8, 2).len(),
            2
        );
        let short = paths_from(InputScheme::QuanPin, &PLAIN, b"aaaa", 0, 2, 64);
        assert!(!short.is_empty());
        assert!(short.iter().all(|p| p.specs.len() <= 2));
    }

    #[test]
    fn leading_separator_is_consumed_without_a_syllable() {
        let paths = paths_from(InputScheme::QuanPin, &PLAIN, b"'a", 0, 8, 64);
        assert_eq!(paths.len(), 2);
        assert!(paths.iter().all(|p| p.key_end() == 2 && p.specs.len() == 1));
    }

    #[test]
    fn nine_key_raw_separator_preserves_paths() {
        assert!(paths_from(InputScheme::NineKey, &PLAIN, b"1", 0, 8, 64).is_empty());
        for (raw, apostrophe) in [
            (b"162".as_slice(), b"'62".as_slice()),
            (b"62162", b"62'62"),
            (b"621", b"62'"),
        ] {
            let expected = paths_from(InputScheme::NineKey, &PLAIN, apostrophe, 0, 8, 64);
            assert!(!expected.is_empty());
            assert_eq!(
                paths_from(InputScheme::NineKey, &PLAIN, raw, 0, 8, 64),
                expected
            );
        }
    }
    #[test]
    fn nine_key_raw_separator_allows_pinned_letter_correction() {
        let expected = paths_from(InputScheme::NineKey, &CORRECTION, b"62'mim", 0, 8, 64);
        assert!(expected.iter().any(|path| {
            path.specs == [exact("ma"), exact("min")]
                && path.bounds == [2, 6]
                && path.spelling
                    == SpellingStats {
                        correction: 1,
                        ..exact_keys(2)
                    }
        }));
        assert_eq!(
            paths_from(InputScheme::NineKey, &CORRECTION, b"621mim", 0, 8, 64),
            expected
        );
    }
    #[test]
    fn shuangpin_separator_run_only_shifts_following_bounds() {
        let expected = paths_from(xiaohe(), &PLAIN, b"ma'ma", 0, 8, 64);
        assert_eq!(expected.len(), 2);
        assert_eq!(expected[1].bounds, vec![3, 5]);
        assert_eq!(expected[1].spelling, exact_keys(5));
        let mut shifted = expected;
        shifted[1].bounds[1] += 7;
        assert_eq!(
            paths_from(xiaohe(), &PLAIN, b"ma''''''''ma", 0, 8, 64),
            shifted
        );
    }

    #[test]
    fn nothing_from_invalid_start() {
        assert!(paths_from(InputScheme::QuanPin, &PLAIN, b"iu", 0, 8, 64).is_empty());
        assert!(paths_from(InputScheme::QuanPin, &PLAIN, b"", 0, 8, 64).is_empty());
        assert!(paths_from(xiaohe(), &PLAIN, b"iq", 0, 8, 64).is_empty());
    }

    const CORRECTION: EdgeOptions = EdgeOptions {
        fuzzy: pinyin::FuzzyMask::NONE,
        correction: true,
        abbrev: true,
    };

    #[test]
    fn shuangpin_fallback_paths_respect_limits_and_quanpin_is_empty() {
        let paths = shuangpin_fallback_paths_from(xiaohe(), b"ap", 0, 2, 64);
        assert_eq!(
            paths,
            vec![
                SpanPath {
                    specs: vec![range("a")],
                    bounds: vec![1],
                    spelling: SpellingStats {
                        abbrev: 1,
                        ..SpellingStats::default()
                    },
                },
                SpanPath {
                    specs: vec![range("a"), range("p")],
                    bounds: vec![1, 2],
                    spelling: SpellingStats {
                        abbrev: 2,
                        ..SpellingStats::default()
                    },
                },
            ]
        );
        assert_eq!(
            shuangpin_fallback_paths_from(xiaohe(), b"ap", 0, 2, 1).len(),
            1
        );
        assert!(
            shuangpin_fallback_paths_from(xiaohe(), b"ap", 0, 1, 64)
                .iter()
                .all(|path| path.specs.len() == 1)
        );
        assert!(shuangpin_fallback_paths_from(xiaohe(), b"'''", 0, 2, 64).is_empty());
        let terminal = shuangpin_fallback_paths_from(xiaohe(), b"ap'", 0, 2, 64);
        assert_eq!(
            shuangpin_fallback_paths_from(xiaohe(), b"ap'''", 0, 2, 64),
            terminal
        );
        assert_eq!(terminal.last().unwrap().bounds, [1, 3]);
        let separated = shuangpin_fallback_paths_from(xiaohe(), b"a'p", 0, 2, 64);
        assert!(separated.iter().all(|path| path.key_end() >= 2));
        assert!(shuangpin_fallback_paths_from(InputScheme::QuanPin, b"ap", 0, 2, 64).is_empty());
    }

    #[test]
    fn stats_count_kinds_and_exact_keys() {
        let s = SpellingStats::default()
            .with_edge(SpellingKind::Exact, 3)
            .with_edge(SpellingKind::Abbrev, 1)
            .with_edge(SpellingKind::Partial, 2)
            .with_edge(SpellingKind::Fuzzy, 2)
            .with_edge(SpellingKind::Correction, 3);
        assert_eq!(
            s,
            SpellingStats {
                abbrev: 1,
                partial: 1,
                fuzzy: 1,
                correction: 1,
                exact_keys: 3
            }
        );
        assert!(!s.is_exact());
        assert!(exact_keys(5).is_exact() && SpellingStats::default().is_exact());
        let full = SpellingStats {
            exact_keys: u8::MAX,
            ..SpellingStats::default()
        };
        assert_eq!(full.with_edge(SpellingKind::Exact, 9).exact_keys, u8::MAX);
    }

    #[test]
    fn at_most_one_correction_per_path() {
        // gao → hao 是一次纠错（g→h）；[hao hao] 要两次纠错，不允许
        let paths = paths_from(InputScheme::QuanPin, &CORRECTION, b"gaogao", 0, 8, 256);
        assert!(paths.iter().all(|p| p.spelling.correction <= 1));
        let hao = syllable_id("hao").unwrap();
        assert!(
            paths
                .iter()
                .any(|p| p.specs == vec![SyllableSpec::exact(hao)]
                    && p.spelling.correction == 1
                    && p.spelling.exact_keys == 0)
        );
        assert!(
            !paths
                .iter()
                .any(|p| p.specs == vec![SyllableSpec::exact(hao), SyllableSpec::exact(hao)])
        );
    }

    #[test]
    fn correction_does_not_evict_clean_paths_under_the_cap() {
        let keys = b"zhonghuarenmin";
        let clean = paths_from(InputScheme::QuanPin, &PLAIN, keys, 0, 8, 64);
        let with = paths_from(InputScheme::QuanPin, &CORRECTION, keys, 0, 8, 64);
        // 第一遍与关纠错逐条相同，纠错路径全部排在其后、另占额度
        assert_eq!(with[..clean.len()], clean[..]);
        assert!(
            with[clean.len()..]
                .iter()
                .all(|p| p.spelling.correction == 1)
        );
        assert!(with.len() > clean.len());
        assert!(with.len() <= 128);
    }

    #[test]
    fn correction_budget_is_shared_across_roots() {
        // mim 的末键 m→n 纠成 min：纠错边起于偏移 11，前缀 [zhong guo ren] 是第一遍的一条路径。
        // 若第二遍额度被偏移 0 的纠错吃光，这条路径就不会出现。
        let paths = paths_from(
            InputScheme::QuanPin,
            &CORRECTION,
            b"zhongguorenmim",
            0,
            8,
            64,
        );
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("zhong"), exact("guo"), exact("ren"), exact("min")],
            bounds: vec![5, 8, 11, 14],
            spelling: SpellingStats {
                correction: 1,
                exact_keys: 11,
                ..SpellingStats::default()
            },
        }));
        let corrected = paths.iter().filter(|p| p.spelling.correction == 1).count();
        assert!(corrected <= 64);
    }
}
