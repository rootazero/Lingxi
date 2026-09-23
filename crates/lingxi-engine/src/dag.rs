//! 从某个按键偏移出发枚举音节路径，也就是词图的格子。全拼靠 DAG 边表达切分歧义，
//! 双拼退化成一条链。计划 3 的整句转换从所有偏移调用它。
use lingxi_pinyin::{EdgeOptions, InputScheme, SyllableSpec};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpanPath {
    pub specs: Vec<SyllableSpec>,
    /// 每个音节结束后的按键偏移（含折进去的撇号）。
    pub bounds: Vec<usize>,
}

impl SpanPath {
    pub fn key_end(&self) -> usize {
        self.bounds.last().copied().unwrap_or(0)
    }
}

/// 从 `start` 出发、最多 `max_syllables` 个音节的所有路径，长音节优先，最多 `cap` 条。
pub fn paths_from(
    scheme: InputScheme,
    keys: &[u8],
    start: usize,
    max_syllables: usize,
    cap: usize,
) -> Vec<SpanPath> {
    let mut walker = Walker {
        scheme,
        keys,
        max_syllables,
        cap,
        specs: Vec::new(),
        bounds: Vec::new(),
        out: Vec::new(),
    };
    walker.walk(start, true);
    walker.out
}

struct Walker<'a> {
    scheme: InputScheme,
    keys: &'a [u8],
    max_syllables: usize,
    cap: usize,
    specs: Vec<SyllableSpec>,
    bounds: Vec<usize>,
    out: Vec<SpanPath>,
}

impl Walker<'_> {
    fn walk(&mut self, at: usize, record: bool) {
        if self.out.len() >= self.cap {
            return;
        }
        if record && !self.specs.is_empty() {
            self.out.push(SpanPath {
                specs: self.specs.clone(),
                bounds: self.bounds.clone(),
            });
        }
        if self.specs.len() >= self.max_syllables {
            return;
        }
        for edge in self.scheme.edges_at(self.keys, at, &EdgeOptions::PLAIN) {
            let next = at + usize::from(edge.len);
            if edge.spec.is_separator() {
                self.walk(next, false);
                continue;
            }
            self.specs.push(edge.spec);
            self.bounds.push(next);
            self.walk(next, true);
            self.specs.pop();
            self.bounds.pop();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::{prefix_range, syllable_id};

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    fn xiaohe() -> InputScheme {
        InputScheme::by_name("xiaohe").unwrap()
    }

    #[test]
    fn xiaohe_is_a_chain() {
        let paths = paths_from(xiaohe(), b"hcde", 0, 8, 64);
        assert_eq!(
            paths,
            vec![
                SpanPath {
                    specs: vec![exact("hao")],
                    bounds: vec![2]
                },
                SpanPath {
                    specs: vec![exact("hao"), exact("de")],
                    bounds: vec![2, 4]
                },
            ]
        );
        assert_eq!(paths[1].key_end(), 4);
    }

    #[test]
    fn quanpin_enumerates_ambiguous_splits() {
        let paths = paths_from(InputScheme::QuanPin, b"nihao", 0, 8, 64);
        assert_eq!(paths.len(), 11);
        assert_eq!(
            paths[0],
            SpanPath {
                specs: vec![exact("ni")],
                bounds: vec![2]
            }
        );
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), exact("hao")],
            bounds: vec![2, 5]
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![exact("ni"), range("h"), exact("ao")],
            bounds: vec![2, 3, 5]
        }));
        assert!(paths.contains(&SpanPath {
            specs: vec![range("n")],
            bounds: vec![1]
        }));
        assert!(paths.iter().all(|p| p.key_end() <= 5));
    }

    #[test]
    fn respects_cap_and_max_syllables() {
        assert_eq!(paths_from(InputScheme::QuanPin, b"hao", 0, 8, 2).len(), 2);
        let short = paths_from(InputScheme::QuanPin, b"aaaa", 0, 2, 64);
        assert!(!short.is_empty());
        assert!(short.iter().all(|p| p.specs.len() <= 2));
    }

    #[test]
    fn leading_separator_is_consumed_without_a_syllable() {
        let paths = paths_from(InputScheme::QuanPin, b"'a", 0, 8, 64);
        assert_eq!(paths.len(), 2);
        assert!(paths.iter().all(|p| p.key_end() == 2 && p.specs.len() == 1));
    }

    #[test]
    fn nothing_from_invalid_start() {
        assert!(paths_from(InputScheme::QuanPin, b"iu", 0, 8, 64).is_empty());
        assert!(paths_from(InputScheme::QuanPin, b"", 0, 8, 64).is_empty());
        assert!(paths_from(xiaohe(), b"iq", 0, 8, 64).is_empty());
    }
}
