//! 一个节点上的束。可延伸路径 `paths` 与末尾半音节路径 `tail` 分开保留，各自按末词合并
//! （Viterbi merge：bigram 下未来只看末词）后取前 `width`；输出时两束合并。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::lattice::arcs::Arc;
use crate::scorer::Context;

#[derive(Clone, Debug, PartialEq)]
pub struct PartialPath {
    pub score: f32,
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
    fn last_word(&self) -> Option<WordId> {
        self.arc.as_ref().and_then(|a| a.word)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Node {
    /// 可延伸路径，≤ width，按分数降序。
    pub paths: Vec<PartialPath>,
    /// 末弧是 tail 的路径，≤ width；只在本节点是末节点时参与输出。
    pub tail: Vec<PartialPath>,
}

impl Node {
    pub fn root(ctx: Context) -> Node {
        Node {
            paths: vec![PartialPath {
                score: 0.0,
                exact_keys: 0,
                back: None,
                arc: None,
                ctx,
            }],
            tail: Vec::new(),
        }
    }

    pub fn from_candidates(candidates: Vec<PartialPath>, width: usize) -> Node {
        let (tail, paths): (Vec<PartialPath>, Vec<PartialPath>) = candidates
            .into_iter()
            .partition(|p| p.arc.as_ref().is_some_and(|a| a.tail));
        Node {
            paths: prune(paths, width),
            tail: prune(tail, width),
        }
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
    b.score
        .total_cmp(&a.score)
        .then(b.exact_keys.cmp(&a.exact_keys))
        .then(a.last_word().cmp(&b.last_word()))
        .then(a.back.cmp(&b.back))
}

/// 按 `order` 排好，同末词只留第一条，截到 `width`。
fn prune(mut paths: Vec<PartialPath>, width: usize) -> Vec<PartialPath> {
    paths.sort_by(order);
    let mut seen: HashSet<Option<WordId>> = HashSet::new();
    paths.retain(|p| seen.insert(p.last_word()));
    paths.truncate(width);
    paths
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dag::SpellingStats;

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
            score,
            exact_keys: 0,
            back: Some(back),
            arc: Some(a),
            ctx: Context::Start,
        }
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
        let node = Node::from_candidates(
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
    fn tail_paths_are_kept_apart_and_merged_for_output() {
        let node = Node::from_candidates(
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
        let node = Node::from_candidates(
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
        let node = Node::from_candidates(vec![fewer, more, better], 8);
        let words: Vec<Option<WordId>> = node
            .paths
            .iter()
            .map(|p| p.arc.as_ref().unwrap().word)
            .collect();
        // 分数优先；同分 -1.0 时精确键多的（9）先于词 id 小的（1）
        assert_eq!(words, vec![Some(5), Some(9), Some(1)]);
    }
}
