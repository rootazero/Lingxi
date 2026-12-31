//! 一次合成的纯数据：已上屏段与剩余键。不查词、不打分；引擎据此决定词图是追加还是重放。
use std::borrow::Cow;

use dict::WordId;
use pinyin::quanpin::SEPARATOR_KEY;

use crate::learner::{CommittedSegment, SegmentSource};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Segment {
    pub text: String,
    /// 段末词（供下一段的首词上下文）；`Raw` 上屏没有。
    pub last_word: Option<WordId>,
    /// 这一段消耗的键，退格恢复时放回剩余键。
    pub keys: Vec<u8>,
    /// 规范音节（`Lexicon::key_of`），供上屏记录（spec §7.4、§8.1）。
    pub syllables: Vec<u16>,
    pub source: SegmentSource,
    /// None when the original selection no longer belongs to a learnable field.
    pub intent: Option<crate::SelectionIntent>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Composition {
    pub segments: Vec<Segment>,
    /// 剩余（未上屏）键。
    pub keys: Vec<u8>,
    /// Literal positions in the full composition, including selected segments. Only
    /// the decoder sees a zero-byte boundary; raw keys and host text stay unchanged.
    pub(crate) literal_keys: Vec<usize>,
    /// Previous spellings for undoing the most recently pinned syllable.
    pub pinyin_pins: Vec<(usize, Vec<u8>, usize)>,
    /// 达到键数上限后有字符被丢弃。
    pub truncated: bool,
    /// Captured on the first accepted key; settings changes only affect a new composition.
    pub selection_threshold: Option<crate::SelectionThreshold>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Push {
    Pushed,
    Truncated,
    Ignored,
}

/// 组合层的键位字符类：小写字母与分隔符。`;` 不是组合层的键——它是否可用取决于输入方案，
/// 由 `Engine::can_accept_input_key` 判定后再经 [`Composition::push_validated_key`] 进入本层。
/// 本层刻意不做方案判断：同一组原始按键在不同方案下有不同的合法位置。
pub fn is_composition_key(key: u8) -> bool {
    key.is_ascii_lowercase() || key == SEPARATOR_KEY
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

    pub(crate) fn invalidate_segment_learning(&mut self) {
        for segment in &mut self.segments {
            segment.intent = None;
        }
    }

    pub(crate) fn can_learn_segments(&self) -> bool {
        self.segments.iter().all(|segment| segment.intent.is_some())
    }

    pub(crate) fn has_explicit_prefix(&self) -> bool {
        !self.keys.is_empty()
            && self
                .segments
                .iter()
                .any(|s| s.intent == Some(crate::SelectionIntent::Explicit))
    }

    pub(crate) fn full_keys(&self) -> Cow<'_, [u8]> {
        if self.segments.is_empty() {
            return Cow::Borrowed(&self.keys);
        }
        self.segments
            .iter()
            .flat_map(|s| s.keys.iter())
            .chain(&self.keys)
            .copied()
            .collect::<Vec<_>>()
            .into()
    }

    pub fn last_word(&self) -> Option<WordId> {
        self.segments.last().and_then(|s| s.last_word)
    }

    pub fn last_segment(&self) -> Option<&Segment> {
        self.segments.last()
    }

    /// 已上屏段按上屏记录的形状给出；部分上屏只来自显式点选（spec §8.1）。
    pub fn committed_segments(&self) -> Vec<CommittedSegment> {
        self.segments
            .iter()
            .map(|s| CommittedSegment {
                text: s.text.clone(),
                syllables: s.syllables.clone(),
                source: s.source,
                selected: true,
            })
            .collect()
    }

    /// 非法键忽略；键总数（含段内）达到上限时丢弃并标记。
    ///
    /// 只接受 [`is_composition_key`] 的字符类：`;` 在这里**总是** `Ignored`，即便输入方案用到它
    /// ——方案相关的合法性只有引擎能判（见 [`Composition::push_validated_key`]）。
    pub fn push_key(&mut self, key: u8, max_keys: usize) -> Push {
        if !is_composition_key(key) {
            return Push::Ignored;
        }
        self.push_validated_key(key, max_keys)
    }

    /// 已经由引擎（`Engine::can_accept_input_key`）按方案核对过的键：只做键数上限检查并追加，
    /// 不再重复字符类判断。调用方有责任先核对，否则会写进本层不认识的状态。
    pub(crate) fn push_validated_key(&mut self, key: u8, max_keys: usize) -> Push {
        if self.total_keys() >= max_keys {
            self.truncated = true;
            return Push::Truncated;
        }
        self.keys.push(key);
        Push::Pushed
    }

    pub(crate) fn push_literal_key(&mut self, key: u8, max_keys: usize) -> Push {
        let at = self.total_keys();
        let result = self.push_validated_key(key, max_keys);
        if result == Push::Pushed {
            self.literal_keys.push(at);
        }
        result
    }

    pub(crate) fn is_literal(&self, at: usize) -> bool {
        self.literal_keys
            .binary_search(&(self.total_keys() - self.keys.len() + at))
            .is_ok()
    }

    pub(crate) fn decoding_keys(&self) -> Cow<'_, [u8]> {
        if self.literal_keys.is_empty() {
            return Cow::Borrowed(&self.keys);
        }
        let offset = self.total_keys() - self.keys.len();
        let mut keys = self.keys.clone();
        for &at in &self.literal_keys {
            if let Some(key) = at.checked_sub(offset).and_then(|at| keys.get_mut(at)) {
                *key = 0;
            }
        }
        Cow::Owned(keys)
    }

    pub(crate) fn replace_keys(&mut self, start: usize, len: usize, keys: Vec<u8>) {
        let offset = self.total_keys() - self.keys.len();
        let end = offset + start + len;
        self.literal_keys
            .retain(|&at| at < offset + start || at >= end);
        for at in &mut self.literal_keys {
            if *at >= end {
                *at = *at - len + keys.len();
            }
        }
        self.keys.splice(start..start + len, keys);
    }

    /// 删一个剩余键；总是清掉 `truncated`。没有剩余键返回 false。
    pub fn pop_key(&mut self) -> bool {
        self.truncated = false;
        if self.keys.is_empty() {
            return false;
        }
        let at = self.total_keys() - 1;
        self.literal_keys.retain(|&position| position != at);
        self.keys.pop().is_some()
    }

    /// 把剩余键的前 `span` 个连同这一段存起来；`span` 超出剩余键数按全部算。
    pub fn commit_partial(
        &mut self,
        segment: CommittedSegment,
        last_word: Option<WordId>,
        span: usize,
        intent: Option<crate::SelectionIntent>,
    ) {
        let span = span.min(self.keys.len());
        let rest = self.keys.split_off(span);
        let keys = std::mem::replace(&mut self.keys, rest);
        self.segments.push(Segment {
            text: segment.text,
            last_word,
            keys,
            syllables: segment.syllables,
            source: segment.source,
            intent,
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
        self.literal_keys.clear();
        self.pinyin_pins.clear();
        self.segments.clear();
        self.keys.clear();
        self.truncated = false;
        self.selection_threshold = None;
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

    fn seg(text: &str, syllables: &[u16]) -> CommittedSegment {
        CommittedSegment {
            text: text.into(),
            syllables: syllables.to_vec(),
            source: SegmentSource::Static(3),
            selected: true,
        }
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
    fn semicolon_is_only_reachable_through_engine_validation() {
        // 本层不认 `;`：字符类里没有它，`push_key` 一律 `Ignored`，不看输入方案。
        let mut c = Composition::default();
        assert_eq!(c.push_key(b';', 48), Push::Ignored);
        assert!(c.keys.is_empty() && !c.truncated);
        // 引擎核对过位置与方案后用 `push_validated_key` 放行，本层照原样存原始键。
        assert_eq!(c.push_validated_key(b';', 48), Push::Pushed);
        assert_eq!(c.keys, b";");
        assert_eq!(c.push_key(b';', 48), Push::Ignored);
        assert_eq!(c.keys, b";");
    }

    #[test]
    fn partial_commit_moves_keys_into_a_segment() {
        let mut c = typed(b"nihao");
        c.commit_partial(
            seg("你", &[221]),
            Some(3),
            2,
            Some(crate::SelectionIntent::Explicit),
        );
        assert_eq!(c.keys, b"hao");
        assert_eq!(c.segments[0].keys, b"ni");
        assert_eq!(c.segments[0].syllables, [221]);
        assert_eq!(c.committed_text(), "你");
        assert_eq!(c.last_word(), Some(3));
        assert_eq!(c.total_keys(), 5);
        c.commit_partial(
            seg("好", &[119]),
            None,
            99,
            Some(crate::SelectionIntent::Explicit),
        );
        assert!(c.keys.is_empty() && c.segments.len() == 2 && c.last_word().is_none());
        assert_eq!(c.last_segment().map(|s| s.text.as_str()), Some("好"));
    }

    #[test]
    fn committed_segments_are_all_explicit_selections() {
        let mut c = typed(b"nihao");
        c.commit_partial(
            seg("你", &[221]),
            Some(3),
            2,
            Some(crate::SelectionIntent::Explicit),
        );
        c.commit_partial(
            seg("好", &[119]),
            Some(4),
            3,
            Some(crate::SelectionIntent::Explicit),
        );
        let segments = c.committed_segments();
        assert_eq!(segments, [seg("你", &[221]), seg("好", &[119])]);
        assert!(segments.iter().all(|s| s.selected));
    }

    #[test]
    fn restore_only_when_no_keys_remain() {
        let mut c = typed(b"nihao");
        c.commit_partial(
            seg("你", &[221]),
            Some(3),
            2,
            Some(crate::SelectionIntent::Explicit),
        );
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
        c.commit_partial(
            seg("x", &[]),
            None,
            2,
            Some(crate::SelectionIntent::Explicit),
        );
        assert_eq!(c.push_key(b'c', 2), Push::Truncated);
        c.clear();
        assert!(c.is_empty() && !c.truncated);
    }
}
