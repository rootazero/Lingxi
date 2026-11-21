//! preedit：已上屏段各成一个 `Committed`；剩余键按候选首位整句（空格上屏的那条）的音节边界
//! 分 `Pending`，占位弧 `Raw`。整句路径必然全覆盖；没有整句（剩余键为空）时只有已上屏段。
use crate::candidates::sentence::Bound;
use crate::composition::Composition;
use crate::types::{PreeditKind, PreeditSegment};

pub(crate) fn build_preedit(composition: &Composition, bounds: &[Bound]) -> Vec<PreeditSegment> {
    let mut out: Vec<PreeditSegment> = composition
        .segments
        .iter()
        .map(|s| PreeditSegment {
            text: s.text.clone(),
            kind: PreeditKind::Committed,
        })
        .collect();
    let keys = composition.keys.as_slice();
    let mut prev = 0;
    for bound in bounds {
        let end = bound.end.min(keys.len());
        if end <= prev {
            continue;
        }
        let kind = if bound.raw {
            PreeditKind::Raw
        } else {
            PreeditKind::Pending
        };
        out.push(segment(&keys[prev..end], kind));
        prev = end;
    }
    if prev < keys.len() {
        out.push(segment(&keys[prev..], PreeditKind::Raw));
    }
    out
}

fn segment(keys: &[u8], kind: PreeditKind) -> PreeditSegment {
    PreeditSegment {
        text: String::from_utf8_lossy(keys).into_owned(),
        kind,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::candidates::sentence::Sentence;
    use crate::composition::Segment;
    use crate::learner::SegmentSource;

    fn sentence(bounds: Vec<Bound>) -> Sentence {
        Sentence {
            correction: 0,
            text: String::new(),
            score: 0.0,
            abbrev: 0,
            partial: 0,
            all_exact: false,
            key_span: bounds.last().map_or(0, |b| b.end),
            single_word: None,
            all_raw: false,
            literal_raw: false,
            last_word: None,
            word_count: 0,
            bounds,
            parts: Vec::new(),
        }
    }

    fn bound(end: usize, raw: bool) -> Bound {
        Bound { end, raw }
    }

    fn typed(keys: &[u8]) -> Composition {
        Composition {
            segments: Vec::new(),
            keys: keys.to_vec(),
            literal_keys: Vec::new(),
            pinyin_pins: Vec::new(),
            truncated: false,
            selection_threshold: None,
        }
    }

    fn texts(segments: &[PreeditSegment]) -> Vec<(&str, PreeditKind)> {
        segments.iter().map(|s| (s.text.as_str(), s.kind)).collect()
    }

    #[test]
    fn groups_keys_by_syllable_bounds() {
        let s = sentence(vec![bound(2, false), bound(4, false)]);
        assert_eq!(
            texts(&build_preedit(&typed(b"hcde"), &s.bounds)),
            vec![("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
        );
    }

    #[test]
    fn placeholder_bounds_are_raw_and_committed_segments_lead() {
        let mut c = typed(b"iai");
        c.segments.push(Segment {
            text: "我".into(),
            last_word: Some(1),
            keys: b"wo".to_vec(),
            syllables: Vec::new(),
            source: SegmentSource::Static(1),
            active_selection: None,
        });
        let s = sentence(vec![bound(1, true), bound(3, false)]);
        assert_eq!(
            texts(&build_preedit(&c, &s.bounds)),
            vec![
                ("我", PreeditKind::Committed),
                ("i", PreeditKind::Raw),
                ("ai", PreeditKind::Pending)
            ]
        );
    }

    #[test]
    fn missing_sentence_shows_keys_raw_and_empty_is_empty() {
        assert_eq!(
            texts(&build_preedit(&typed(b"abc"), &[])),
            vec![("abc", PreeditKind::Raw)]
        );
        assert!(build_preedit(&Composition::default(), &[]).is_empty());
    }

    #[test]
    fn out_of_range_bounds_are_clamped_not_panicking() {
        let s = sentence(vec![bound(9, false)]);
        assert_eq!(
            texts(&build_preedit(&typed(b"ab"), &s.bounds)),
            vec![("ab", PreeditKind::Pending)]
        );
    }
}
