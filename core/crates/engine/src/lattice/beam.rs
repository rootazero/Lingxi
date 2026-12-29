//! 一个节点上的束。可延伸路径 `paths` 与末尾半音节路径 `tail` 分开保留；每个状态先保留
//! 一个最佳代表，再按内部上限保留不同输出历史。正常路径每束最多 `width` 条；纠错路径在整个
//! 节点共享独立额度，排在正常路径之后，保持正常路径的回溯下标与筛选结果。
use dict::WordId;

use crate::constants::CORRECTION_BEAM_WIDTH;
use crate::lattice::arcs::Arc;
use crate::lattice::history::same_output;
use crate::lexicon::Lexicon;
use crate::scorer::{Context, Scorer};

#[cfg(feature = "join-competition")]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct JoinCompetition {
    /// Only present after a first-arc join actually raised this path's score.
    without_join: Option<f32>,
    /// Local to this node. Never inherited from the predecessor.
    protected: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct PartialPath {
    pub score: f32,
    #[cfg(feature = "join-competition")]
    join: JoinCompetition,
    /// Total edits across the complete predecessor chain.
    pub correction: u8,
    /// 路径上 `Exact` 边覆盖的键数（librime 的 quality_len），只在分数相等时参与排序。
    pub exact_keys: u16,
    /// 前驱 (节点, 该节点 `paths` 里的下标)；虚根为 `None`。
    pub back: Option<(usize, usize)>,
    /// 到达本节点走的弧；虚根为 `None`。
    pub arc: Option<Arc>,
    /// 下一条弧的前文：末词；占位弧不改前文。
    pub ctx: Context,
}

impl PartialPath {
    pub(super) fn extend(&self, index: usize, arc: &Arc, scorer: &Scorer<'_>) -> Option<Self> {
        let correction = self.correction.saturating_add(arc.spelling.correction);
        if correction > 1 {
            return None;
        }
        let transition = scorer.transition(self.ctx, arc);
        let score = self.score + transition;
        #[cfg(feature = "join-competition")]
        let without_join = if arc.start == 0 && self.ctx != Context::Start {
            let plain = scorer.transition_without_join(self.ctx, arc);
            (plain < score).then_some(plain)
        } else {
            self.join.without_join.map(|plain| plain + transition)
        };
        // A single arc can complete a committed word. Once extended it only explains a prefix.
        #[cfg(feature = "limit-prefix-join")]
        let score = if arc.start > 0 {
            without_join.unwrap_or(score)
        } else {
            score
        };
        Some(Self {
            correction,
            score,
            #[cfg(feature = "join-competition")]
            join: JoinCompetition {
                without_join,
                protected: false,
            },
            exact_keys: self
                .exact_keys
                .saturating_add(u16::from(arc.spelling.exact_keys)),
            back: Some((arc.start, index)),
            arc: Some(arc.clone()),
            ctx: arc.word.map_or(self.ctx, Context::Word),
        })
    }

    #[cfg(feature = "join-competition")]
    pub(super) fn protected(&self) -> bool {
        self.join.protected
    }

    #[cfg(feature = "join-competition")]
    fn competitor(paths: &[Self], key_count: usize) -> Option<usize> {
        if !paths.iter().any(|p| p.join.without_join.is_some()) {
            return None;
        }
        // Only exact edges count their keys. Placeholders contribute zero.
        paths
            .iter()
            .enumerate()
            .filter(|(_, p)| {
                p.correction == 0
                    && usize::from(p.exact_keys) == key_count
                    && p.arc.as_ref().is_some_and(|a| !a.tail && a.word.is_some())
            })
            .min_by(|(_, a), (_, b)| {
                b.join
                    .without_join
                    .unwrap_or(b.score)
                    .total_cmp(&a.join.without_join.unwrap_or(a.score))
                    .then_with(|| order(a, b))
            })
            .map(|(index, _)| index)
    }

    #[cfg(feature = "join-competition")]
    fn reserve_competitor(
        paths: &mut [Self],
        key_count: usize,
        width: usize,
        per_state: usize,
    ) -> bool {
        // A sole slot belongs to the normal winner, including a legitimate short join.
        if width <= 1 {
            return false;
        }
        let Some(index) = Self::competitor(paths, key_count) else {
            return false;
        };
        paths[index].join.protected = true;
        if index < width.min(per_state) {
            return false;
        }
        // Admit through the existing deduplication, width and state limits. Restore score order afterwards.
        paths[..=index].rotate_right(1);
        true
    }

    fn last_word(&self) -> Option<WordId> {
        self.arc.as_ref().and_then(|a| a.word)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Node {
    /// 可延伸路径：正常部分 ≤ width，后接共享纠错额度内的路径。
    pub paths: Vec<PartialPath>,
    /// 末弧是 tail 的路径：正常部分 ≤ width，后接纠错部分；只在末节点参与输出。
    pub tail: Vec<PartialPath>,
}

impl Node {
    pub fn root(ctx: Context) -> Node {
        Node {
            paths: vec![PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 0.0,
                exact_keys: 0,
                back: None,
                arc: None,
                ctx,
            }],
            tail: Vec::new(),
        }
    }

    pub(super) fn from_candidates(
        candidates: Vec<PartialPath>,
        width: usize,
        per_state_limit: usize,
        nodes: &[Node],
        lexicon: &Lexicon<'_>,
        keys: &[u8],
    ) -> Node {
        let (corrected, normal): (Vec<PartialPath>, Vec<PartialPath>) = candidates
            .into_iter()
            .partition(|path| path.correction != 0);
        let (normal_tail, normal_paths): (Vec<PartialPath>, Vec<PartialPath>) = normal
            .into_iter()
            .partition(|path| path.arc.as_ref().is_some_and(|arc| arc.tail));
        let mut paths = prune(normal_paths, width, per_state_limit, nodes, lexicon, keys);
        let mut tail = prune(normal_tail, width, per_state_limit, nodes, lexicon, keys);
        let (corrected_tail, corrected_paths): (Vec<PartialPath>, Vec<PartialPath>) = prune(
            corrected,
            CORRECTION_BEAM_WIDTH,
            per_state_limit,
            nodes,
            lexicon,
            keys,
        )
        .into_iter()
        .partition(|path| path.arc.as_ref().is_some_and(|arc| arc.tail));
        paths.extend(corrected_paths);
        tail.extend(corrected_tail);
        Node { paths, tail }
    }

    /// 输出用：两束合并后按分数降序取前 `limit`（不再按末词合并——两束里同词的路径覆盖不同）。
    pub fn best(&self, limit: usize) -> Vec<&PartialPath> {
        let mut all: Vec<&PartialPath> = self.paths.iter().chain(self.tail.iter()).collect();
        all.sort_by(|a, b| order(a, b));
        all.truncate(limit);
        all
    }
}

/// (分数降序, 精确键数降序, 末词 id 升序, 前驱升序)：全确定，`exact_keys` 只在同分时起作用。
fn order(a: &PartialPath, b: &PartialPath) -> std::cmp::Ordering {
    a.correction
        .cmp(&b.correction)
        .then_with(|| b.score.total_cmp(&a.score))
        .then(b.exact_keys.cmp(&a.exact_keys))
        .then(a.last_word().cmp(&b.last_word()))
        .then(a.back.cmp(&b.back))
}

/// 按 `order` 排好，按状态保留有界的不同输出历史，截到 `width`。
fn prune(
    mut paths: Vec<PartialPath>,
    width: usize,
    per_state_limit: usize,
    nodes: &[Node],
    lexicon: &Lexicon<'_>,
    keys: &[u8],
) -> Vec<PartialPath> {
    paths.sort_by(order);
    #[cfg(feature = "join-competition")]
    let reordered = PartialPath::reserve_competitor(&mut paths, keys.len(), width, per_state_limit);
    let mut kept = Vec::with_capacity(width);

    // Bounded n-best competes in the shared score order: a second history of one
    // state may outscore the representative of another state. Reserving a seat per
    // distinct state first would silently switch that off whenever the states fill
    // the beam, so the score order decides admission.
    for path in paths {
        if kept.len() >= width {
            break;
        }
        let same_state = |other: &PartialPath| {
            other.last_word() == path.last_word()
                && other.ctx == path.ctx
                && other.arc.as_ref().is_some_and(|arc| arc.tail)
                    == path.arc.as_ref().is_some_and(|arc| arc.tail)
        };
        let state_count = kept.iter().filter(|other| same_state(other)).count();
        if state_count >= per_state_limit {
            continue;
        }
        // Placeholder paths are the raw fallback for an unreadable prefix. Keep their
        // existing single representative so bounded n-best does not turn a partial
        // preedit into a different raw segmentation.
        if path.last_word().is_none() && state_count > 0 {
            continue;
        }
        if kept
            .iter()
            .any(|other| same_state(other) && same_output(&path, other, nodes, lexicon, keys))
        {
            continue;
        }
        kept.push(path);
    }
    #[cfg(feature = "join-competition")]
    if reordered {
        kept.sort_by(order);
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dag::SpellingStats;
    use crate::lexicon::Lexicon;
    use crate::testkit::sample_dictionary;

    fn node(candidates: Vec<PartialPath>, width: usize) -> Node {
        let dict = sample_dictionary();
        let lexicon = Lexicon::new(&dict, None);
        let nodes = vec![Node::root(Context::Start)];
        Node::from_candidates(candidates, width, 2, &nodes, &lexicon, b"")
    }

    fn arc(start: usize, word: Option<WordId>, tail: bool) -> Arc {
        Arc {
            start,
            end: start + 1,
            word,
            spelling: SpellingStats::default(),
            tail,
            bounds: vec![start + 1],
            logp: 0.0,
        }
    }

    fn path(score: f32, back: (usize, usize), a: Arc) -> PartialPath {
        PartialPath {
            #[cfg(feature = "join-competition")]
            join: JoinCompetition::default(),
            correction: 0,
            score,
            exact_keys: 0,
            back: Some(back),
            arc: Some(a),
            ctx: Context::Start,
        }
    }

    #[cfg(feature = "join-competition")]
    #[test]
    fn joined_competitor_rejects_corrected_placeholder_and_tail_paths() {
        let mut joined = path(10.0, (0, 0), arc(0, Some(1), false));
        joined.exact_keys = 1;
        joined.join.without_join = Some(0.0);
        let mut corrected = path(8.0, (0, 0), arc(0, Some(2), false));
        corrected.exact_keys = 1;
        corrected.correction = 1;
        let mut placeholder = path(7.0, (0, 0), arc(0, None, false));
        placeholder.exact_keys = 1;
        let mut tail = path(6.0, (0, 0), arc(0, Some(3), true));
        tail.exact_keys = 1;
        let mut exact = path(5.0, (0, 0), arc(0, Some(4), false));
        exact.exact_keys = 1;
        let candidates = [joined, corrected, placeholder, tail, exact];
        assert_eq!(PartialPath::competitor(&candidates, 1), Some(4));
    }

    #[test]
    fn root_has_one_extendable_path() {
        let node = Node::root(Context::Word(7));
        assert_eq!(node.paths.len(), 1);
        assert!(node.tail.is_empty());
        assert_eq!(node.paths[0].ctx, Context::Word(7));
        assert!(node.paths[0].arc.is_none() && node.paths[0].back.is_none());
    }

    #[test]
    fn merges_same_last_word_keeps_best_and_truncates() {
        let node = node(
            vec![
                path(-3.0, (0, 0), arc(0, Some(1), false)),
                path(-1.0, (0, 1), arc(0, Some(1), false)),
                path(-2.0, (0, 0), arc(0, Some(2), false)),
                path(-0.5, (0, 0), arc(0, Some(3), false)),
            ],
            2,
        );
        let words: Vec<Option<WordId>> = node
            .paths
            .iter()
            .map(|p| p.arc.as_ref().unwrap().word)
            .collect();
        assert_eq!(words, vec![Some(3), Some(1)]);
        assert_eq!(node.paths[1].score, -1.0);
    }

    #[test]
    fn keeps_distinct_histories_with_same_state() {
        let prefixes = vec![
            PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 0.0,
                exact_keys: 0,
                back: None,
                arc: Some(arc(0, Some(1), false)),
                ctx: Context::Word(1),
            },
            PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 0.0,
                exact_keys: 0,
                back: None,
                arc: Some(arc(0, Some(2), false)),
                ctx: Context::Word(2),
            },
        ];
        let nodes = vec![Node {
            paths: prefixes,
            tail: Vec::new(),
        }];
        let dict = sample_dictionary();
        let lexicon = Lexicon::new(&dict, None);
        let current = |score: f32, index: usize| PartialPath {
            #[cfg(feature = "join-competition")]
            join: JoinCompetition::default(),
            correction: 0,
            score,
            exact_keys: 0,
            back: Some((0, index)),
            arc: Some(arc(1, Some(3), false)),
            ctx: Context::Word(3),
        };
        let node = Node::from_candidates(
            vec![current(10.0, 0), current(9.0, 1)],
            8,
            2,
            &nodes,
            &lexicon,
            b"ab",
        );
        assert_eq!(node.paths.len(), 2);
        assert_eq!(node.paths[0].score, 10.0);
        assert_eq!(node.paths[1].score, 9.0);
    }

    #[test]
    fn configured_state_limit_keeps_a_third_distinct_history() {
        let dict = sample_dictionary();
        let ids: Vec<WordId> = dict.entries().take(4).map(|entry| entry.id).collect();
        let nodes = vec![Node {
            paths: ids[..3]
                .iter()
                .map(|&word| PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(arc(0, Some(word), false)),
                    ctx: Context::Word(word),
                })
                .collect(),
            tail: Vec::new(),
        }];
        let lexicon = Lexicon::new(&dict, None);
        let current = |score: f32, index: usize| PartialPath {
            #[cfg(feature = "join-competition")]
            join: JoinCompetition::default(),
            correction: 0,
            score,
            exact_keys: 0,
            back: Some((0, index)),
            arc: Some(arc(1, Some(ids[3]), false)),
            ctx: Context::Word(ids[3]),
        };
        let node = Node::from_candidates(
            vec![current(10.0, 0), current(9.0, 1), current(8.0, 2)],
            8,
            crate::constants::STATE_PATHS_PER_WORD,
            &nodes,
            &lexicon,
            b"ab",
        );
        assert_eq!(node.paths.len(), 3);
    }

    #[test]
    fn higher_scoring_second_history_precedes_a_lower_scoring_state() {
        let prefixes = [1, 2]
            .into_iter()
            .map(|word| PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 0.0,
                exact_keys: 0,
                back: None,
                arc: Some(arc(0, Some(word), false)),
                ctx: Context::Word(word),
            })
            .collect();
        let nodes = vec![Node {
            paths: prefixes,
            tail: Vec::new(),
        }];
        let dict = sample_dictionary();
        let lexicon = Lexicon::new(&dict, None);
        let candidate = |score, index, word| PartialPath {
            #[cfg(feature = "join-competition")]
            join: JoinCompetition::default(),
            correction: 0,
            score,
            exact_keys: 0,
            back: Some((0, index)),
            arc: Some(arc(1, Some(word), false)),
            ctx: Context::Word(word),
        };
        let node = Node::from_candidates(
            vec![
                candidate(10.0, 0, 3),
                candidate(9.0, 1, 3),
                candidate(1.0, 0, 4),
            ],
            2,
            2,
            &nodes,
            &lexicon,
            b"ab",
        );
        assert_eq!(
            node.paths.iter().map(|path| path.score).collect::<Vec<_>>(),
            vec![10.0, 9.0]
        );
    }

    #[test]
    fn equivalent_output_uses_one_quota() {
        let mut first = path(10.0, (0, 0), arc(0, Some(3), false));
        let mut duplicate = first.clone();
        duplicate.score = 9.0;
        first.ctx = Context::Word(3);
        duplicate.ctx = Context::Word(3);
        let node = node(vec![first, duplicate], 8);
        assert_eq!(node.paths.len(), 1);
        assert_eq!(node.paths[0].score, 10.0);
    }

    #[test]
    fn different_context_placeholder_paths_are_not_merged() {
        let mut start = path(10.0, (0, 0), arc(0, None, false));
        let mut word = path(9.0, (0, 0), arc(0, None, false));
        start.ctx = Context::Start;
        word.ctx = Context::Word(7);
        let node = node(vec![start, word], 8);
        assert_eq!(node.paths.len(), 2);
    }

    #[test]
    fn same_text_with_different_readings_keeps_both_histories() {
        use dict::{Dictionary, Entry};

        let dict = Dictionary::from_entries(vec![
            Entry::new("重", "zhong", 10).unwrap(),
            Entry::new("重", "chong", 9).unwrap(),
            Entry::new("词", "ci", 8).unwrap(),
        ])
        .unwrap();
        let duplicate_ids: Vec<WordId> = dict
            .entries()
            .filter(|entry| entry.text == "重")
            .map(|entry| entry.id)
            .collect();
        assert_eq!(duplicate_ids.len(), 2);
        let final_id = dict.entries().find(|entry| entry.text == "词").unwrap().id;
        let nodes = vec![Node {
            paths: duplicate_ids
                .iter()
                .map(|&word| PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(arc(0, Some(word), false)),
                    ctx: Context::Word(word),
                })
                .collect(),
            tail: Vec::new(),
        }];
        let lexicon = Lexicon::new(&dict, None);
        let candidates = duplicate_ids
            .iter()
            .enumerate()
            .map(|(index, _)| PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 10.0 - index as f32,
                exact_keys: 0,
                back: Some((0, index)),
                arc: Some(arc(1, Some(final_id), false)),
                ctx: Context::Word(final_id),
            })
            .collect();
        let node = Node::from_candidates(candidates, 8, 2, &nodes, &lexicon, b"ab");
        assert_eq!(node.paths.len(), 2);
    }

    #[test]
    fn equivalent_text_and_reading_merge_across_word_segmentation() {
        use dict::{Dictionary, Entry};

        let dict = Dictionary::from_entries(vec![
            Entry::new("他", "ta", 10).unwrap(),
            Entry::new("们", "men", 10).unwrap(),
            Entry::new("他们", "ta men", 10).unwrap(),
            Entry::new("好", "hao", 10).unwrap(),
        ])
        .unwrap();
        let id = |text: &str| dict.entries().find(|entry| entry.text == text).unwrap().id;
        let arc = |start: usize, end: usize, word: WordId| Arc {
            start,
            end,
            word: Some(word),
            spelling: SpellingStats::default(),
            tail: false,
            bounds: vec![end],
            logp: 0.0,
        };
        let ta = id("他");
        let men = id("们");
        let tamen = id("他们");
        let hao = id("好");
        let nodes = vec![
            Node {
                paths: vec![PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(arc(0, 1, ta)),
                    ctx: Context::Word(ta),
                }],
                tail: Vec::new(),
            },
            Node {
                paths: vec![path(0.0, (0, 0), arc(1, 2, men))],
                tail: Vec::new(),
            },
            Node {
                paths: vec![PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(arc(0, 2, tamen)),
                    ctx: Context::Word(tamen),
                }],
                tail: Vec::new(),
            },
        ];
        let first = path(10.0, (1, 0), arc(2, 3, hao));
        let second = path(9.0, (2, 0), arc(2, 3, hao));
        let lexicon = Lexicon::new(&dict, None);

        assert!(super::same_output(
            &first, &second, &nodes, &lexicon, b"abc"
        ));
    }

    #[test]
    fn raw_placeholder_position_is_part_of_output_identity() {
        use dict::{Dictionary, Entry};

        let dict = Dictionary::from_entries(vec![Entry::new("a", "a", 10).unwrap()]).unwrap();
        let word = dict.entries().next().unwrap().id;
        let word_arc = |start: usize, end: usize| Arc {
            start,
            end,
            word: Some(word),
            spelling: SpellingStats::default(),
            tail: false,
            bounds: vec![end],
            logp: 0.0,
        };
        let raw_arc = |start: usize, end: usize| Arc {
            start,
            end,
            word: None,
            spelling: SpellingStats::default(),
            tail: false,
            bounds: vec![end],
            logp: 0.0,
        };
        let nodes = vec![
            Node {
                paths: vec![PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(word_arc(0, 1)),
                    ctx: Context::Word(word),
                }],
                tail: Vec::new(),
            },
            Node {
                paths: vec![PartialPath {
                    #[cfg(feature = "join-competition")]
                    join: JoinCompetition::default(),
                    correction: 0,
                    score: 0.0,
                    exact_keys: 0,
                    back: None,
                    arc: Some(raw_arc(0, 1)),
                    ctx: Context::Start,
                }],
                tail: Vec::new(),
            },
            Node {
                paths: vec![
                    PartialPath {
                        #[cfg(feature = "join-competition")]
                        join: JoinCompetition::default(),
                        correction: 0,
                        score: 0.0,
                        exact_keys: 0,
                        back: Some((0, 0)),
                        arc: Some(raw_arc(1, 2)),
                        ctx: Context::Word(word),
                    },
                    PartialPath {
                        #[cfg(feature = "join-competition")]
                        join: JoinCompetition::default(),
                        correction: 0,
                        score: 0.0,
                        exact_keys: 0,
                        back: Some((1, 0)),
                        arc: Some(word_arc(1, 2)),
                        ctx: Context::Word(word),
                    },
                ],
                tail: Vec::new(),
            },
        ];
        let candidates = vec![
            PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 10.0,
                exact_keys: 0,
                back: Some((2, 0)),
                arc: Some(word_arc(2, 3)),
                ctx: Context::Word(word),
            },
            PartialPath {
                #[cfg(feature = "join-competition")]
                join: JoinCompetition::default(),
                correction: 0,
                score: 9.0,
                exact_keys: 0,
                back: Some((2, 1)),
                arc: Some(word_arc(2, 3)),
                ctx: Context::Word(word),
            },
        ];
        let lexicon = Lexicon::new(&dict, None);
        let node = Node::from_candidates(candidates, 8, 2, &nodes, &lexicon, b"aab");

        assert_eq!(node.paths.len(), 2);
    }

    #[test]
    fn tail_paths_are_kept_apart_and_merged_for_output() {
        let node = node(
            vec![
                path(-1.0, (0, 0), arc(0, Some(1), false)),
                path(-0.2, (0, 0), arc(0, Some(2), true)),
            ],
            8,
        );
        assert_eq!(node.paths.len(), 1);
        assert_eq!(node.tail.len(), 1);
        let best: Vec<f32> = node.best(5).iter().map(|p| p.score).collect();
        assert_eq!(best, vec![-0.2, -1.0]);
        assert_eq!(node.best(1).len(), 1);
    }

    #[test]
    #[allow(clippy::type_complexity)]
    fn ordering_is_deterministic_on_ties() {
        let node = node(
            vec![
                path(-1.0, (0, 1), arc(0, Some(5), false)),
                path(-1.0, (0, 0), arc(0, Some(5), false)),
                path(-1.0, (0, 0), arc(0, Some(4), false)),
            ],
            8,
        );
        let keys: Vec<(Option<WordId>, Option<(usize, usize)>)> = node
            .paths
            .iter()
            .map(|p| (p.arc.as_ref().unwrap().word, p.back))
            .collect();
        assert_eq!(keys, vec![(Some(4), Some((0, 0))), (Some(5), Some((0, 0)))]);
    }

    #[test]
    fn exact_keys_break_score_ties_before_word_id() {
        let mut fewer = path(-1.0, (0, 0), arc(0, Some(1), false));
        fewer.exact_keys = 1;
        let mut more = path(-1.0, (0, 1), arc(0, Some(9), false));
        more.exact_keys = 3;
        let better = path(-0.5, (0, 2), arc(0, Some(5), false));
        let node = node(vec![fewer, more, better], 8);
        let words: Vec<Option<WordId>> = node
            .paths
            .iter()
            .map(|p| p.arc.as_ref().unwrap().word)
            .collect();
        // 分数优先；同分 -1.0 时精确键多的（9）先于词 id 小的（1）
        assert_eq!(words, vec![Some(5), Some(9), Some(1)]);
    }
}
