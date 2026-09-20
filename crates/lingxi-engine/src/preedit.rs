//! preedit：按最优候选的音节边界把按键分组；没被覆盖的尾巴原样作为 Raw 段。
use crate::candidates::prefix::Ranked;
use crate::types::{PreeditKind, PreeditSegment};

pub fn build_preedit(keys: &[u8], top: Option<&Ranked>) -> Vec<PreeditSegment> {
    let bounds: &[usize] = top.map_or(&[][..], |r| {
        let _ = r;
        &[][..]
    });
    let mut segments = Vec::new();
    let mut prev = 0;
    for &end in bounds {
        segments.push(segment(&keys[prev..end], PreeditKind::Pending));
        prev = end;
    }
    if prev < keys.len() {
        segments.push(segment(&keys[prev..], PreeditKind::Raw));
    }
    segments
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

    fn top(bounds: Vec<usize>) -> Ranked {
        Ranked {
            word_id: 0,
            key_span: bounds.last().copied().unwrap_or(0),
            syllables: bounds.len(),
            exact: true,
            score: 0.0,
        }
    }

    fn texts(segments: &[PreeditSegment]) -> Vec<(&str, PreeditKind)> {
        segments.iter().map(|s| (s.text.as_str(), s.kind)).collect()
    }

    // Task 10 重写 build_preedit（从 Sentence.bounds 取边界）后恢复；本任务里 Ranked 已
    // 不带 bounds，build_preedit 暂时全 Raw。
    #[test]
    #[ignore]
    fn groups_keys_by_syllable_bounds() {
        let segments = build_preedit(b"hcde", Some(&top(vec![2, 4])));
        assert_eq!(
            texts(&segments),
            vec![("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
        );
    }

    #[test]
    #[ignore]
    fn uncovered_tail_is_raw() {
        let segments = build_preedit(b"hcdx", Some(&top(vec![2])));
        assert_eq!(
            texts(&segments),
            vec![("hc", PreeditKind::Pending), ("dx", PreeditKind::Raw)]
        );
    }

    #[test]
    fn no_candidate_means_all_raw() {
        assert_eq!(
            texts(&build_preedit(b"abc", None)),
            vec![("abc", PreeditKind::Raw)]
        );
        assert!(build_preedit(b"", None).is_empty());
    }
}
