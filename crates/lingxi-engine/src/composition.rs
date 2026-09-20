//! 一次合成的纯数据：已上屏段与剩余键。不查词、不打分；引擎据此决定词图是追加还是重放。
use lingxi_dict::WordId;
use lingxi_pinyin::quanpin::SEPARATOR_KEY;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Segment {
    pub text: String,
    /// 段末词（供下一段的首词上下文）；`Raw` 上屏没有。
    pub last_word: Option<WordId>,
    /// 这一段消耗的键，退格恢复时放回剩余键。
    pub keys: Vec<u8>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Composition {
    pub segments: Vec<Segment>,
    /// 剩余（未上屏）键。
    pub keys: Vec<u8>,
    /// 达到键数上限后有字符被丢弃。
    pub truncated: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Push {
    Pushed,
    Truncated,
    Ignored,
}

impl Composition {
    pub fn total_keys(&self) -> usize {
        self.segments.iter().map(|s| s.keys.len()).sum::<usize>() + self.keys.len()
    }

    pub fn is_empty(&self) -> bool {
        self.segments.is_empty() && self.keys.is_empty()
    }

    pub fn committed_text(&self) -> String {
        self.segments.iter().map(|s| s.text.as_str()).collect()
    }

    pub fn last_word(&self) -> Option<WordId> {
        self.segments.last().and_then(|s| s.last_word)
    }

    /// 非法键忽略；键总数（含段内）达到上限时丢弃并标记。
    pub fn push_key(&mut self, key: u8, max_keys: usize) -> Push {
        if !(key.is_ascii_lowercase() || key == SEPARATOR_KEY) {
            return Push::Ignored;
        }
        if self.total_keys() >= max_keys {
            self.truncated = true;
            return Push::Truncated;
        }
        self.keys.push(key);
        Push::Pushed
    }

    /// 删一个剩余键；总是清掉 `truncated`。没有剩余键返回 false。
    pub fn pop_key(&mut self) -> bool {
        self.truncated = false;
        self.keys.pop().is_some()
    }

    /// 把剩余键的前 `span` 个连同文本存成一段；`span` 超出剩余键数按全部算。
    pub fn commit_partial(&mut self, text: String, last_word: Option<WordId>, span: usize) {
        let span = span.min(self.keys.len());
        let rest = self.keys.split_off(span);
        let keys = std::mem::replace(&mut self.keys, rest);
        self.segments.push(Segment {
            text,
            last_word,
            keys,
        });
    }

    /// 剩余键为空时弹出末段、其键回到剩余键；否则不动返回 false。
    pub fn restore_segment(&mut self) -> bool {
        if !self.keys.is_empty() {
            return false;
        }
        match self.segments.pop() {
            Some(segment) => {
                self.keys = segment.keys;
                true
            }
            None => false,
        }
    }

    pub fn clear(&mut self) {
        self.segments.clear();
        self.keys.clear();
        self.truncated = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(keys: &[u8]) -> Composition {
        let mut c = Composition::default();
        for &k in keys {
            assert_eq!(c.push_key(k, 48), Push::Pushed);
        }
        c
    }

    #[test]
    fn push_ignores_invalid_and_truncates_at_limit() {
        let mut c = Composition::default();
        assert_eq!(c.push_key(b'1', 48), Push::Ignored);
        assert_eq!(c.push_key(b'H', 48), Push::Ignored);
        assert_eq!(c.push_key(b'\'', 48), Push::Pushed);
        let mut c = typed(b"ab");
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        assert!(c.truncated && c.keys == b"ab");
        assert!(c.pop_key() && !c.truncated);
    }

    #[test]
    fn partial_commit_moves_keys_into_a_segment() {
        let mut c = typed(b"nihao");
        c.commit_partial("你".into(), Some(3), 2);
        assert_eq!(c.keys, b"hao");
        assert_eq!(c.segments[0].keys, b"ni");
        assert_eq!(c.committed_text(), "你");
        assert_eq!(c.last_word(), Some(3));
        assert_eq!(c.total_keys(), 5);
        c.commit_partial("好".into(), None, 99);
        assert!(c.keys.is_empty() && c.segments.len() == 2 && c.last_word().is_none());
    }

    #[test]
    fn restore_only_when_no_keys_remain() {
        let mut c = typed(b"nihao");
        c.commit_partial("你".into(), Some(3), 2);
        assert!(!c.restore_segment());
        while c.pop_key() {}
        assert!(c.restore_segment());
        assert_eq!(c.keys, b"ni");
        assert!(c.segments.is_empty());
        assert!(!c.restore_segment());
    }

    #[test]
    fn limit_counts_segment_keys_too() {
        let mut c = typed(b"ab");
        c.commit_partial("x".into(), None, 2);
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        c.clear();
        assert!(c.is_empty() && !c.truncated);
    }
}
