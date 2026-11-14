//! Nine-key spelling edges. Dictionary lookup and ranking remain in the engine.
use crate::{Edge, EdgeOptions, SYLLABLES, SpellingKind, SyllableSpec};

pub fn digit_of(letter: u8) -> Option<u8> {
    Some(match letter {
        b'a'..=b'c' => b'2',
        b'd'..=b'f' => b'3',
        b'g'..=b'i' => b'4',
        b'j'..=b'l' => b'5',
        b'm'..=b'o' => b'6',
        b'p'..=b's' => b'7',
        b't'..=b'v' => b'8',
        b'w'..=b'z' => b'9',
        _ => return None,
    })
}
pub fn is_key(byte: u8) -> bool {
    (b'2'..=b'9').contains(&byte)
}

/// Alternatives for the first unresolved position, longest spellings first.
pub fn choices(keys: &[u8]) -> Vec<(String, usize)> {
    let mut result = Vec::new();
    for text in SYLLABLES {
        for len in (1..=text.len().min(keys.len())).rev() {
            if text.as_bytes()[..len]
                .iter()
                .copied()
                .map(digit_of)
                .eq(keys[..len].iter().copied().map(Some))
            {
                let prefix = &text[..len];
                if (len == text.len() || len == keys.len() || crate::is_initial(prefix))
                    && !result.iter().any(|(s, n)| s == prefix && *n == len)
                {
                    result.push((prefix.to_owned(), len));
                }
            }
        }
    }
    result.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    result
}

/// A spelling position consumes raw key bytes, independently of dictionary lookup.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Position {
    pub start: usize,
    pub len: usize,
    pub alternatives: Vec<String>,
    pub complete: bool,
    pub prefix: bool,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Shape {
    pub positions: Vec<Position>,
}

/// Bounded dynamic programming retains competing syllable boundaries. Separators
/// consume a byte without becoming a syllable. Letters represent pinned spelling.
pub fn segment(input: &[u8]) -> Vec<Shape> {
    const BEAM: usize = 32;
    let mut paths = vec![Vec::<Shape>::new(); input.len() + 1];
    paths[0].push(Shape::default());
    for at in 0..input.len() {
        if paths[at].is_empty() {
            continue;
        }
        let current = paths[at].clone();
        if matches!(input[at], b'1' | b'\'') {
            paths[at + 1].extend(current);
            paths[at + 1].truncate(BEAM);
            continue;
        }
        let mut positions = Vec::<Position>::new();
        if is_key(input[at]) {
            for (text, len) in choices(&input[at..]) {
                let complete = crate::syllable_id(&text).is_some();
                if let Some(position) = positions
                    .iter_mut()
                    .find(|p| p.len == len && p.complete == complete)
                {
                    position.alternatives.push(text);
                } else {
                    positions.push(Position {
                        start: at,
                        len,
                        alternatives: vec![text],
                        complete,
                        prefix: !complete,
                    });
                }
            }
        } else if input[at].is_ascii_lowercase() {
            let len = input[at..]
                .iter()
                .take_while(|k| k.is_ascii_lowercase())
                .count();
            if let Ok(text) = std::str::from_utf8(&input[at..at + len])
                && crate::syllable_id(text).is_some()
            {
                positions.push(Position {
                    start: at,
                    len,
                    alternatives: vec![text.into()],
                    complete: true,
                    prefix: false,
                });
            }
        }
        for position in positions {
            let end = at + position.len;
            for shape in &current {
                let mut next = shape.clone();
                next.positions.push(position.clone());
                paths[end].push(next);
            }
            paths[end].sort_by_key(|shape| {
                (
                    shape.positions.iter().filter(|p| !p.complete).count(),
                    shape.positions.len(),
                )
            });
            paths[end].truncate(BEAM);
        }
    }
    paths.pop().unwrap_or_default()
}

pub fn edges_at(keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
    let Some(&key) = keys.get(at) else {
        return Vec::new();
    };
    if key == b'1' {
        return vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }];
    }
    if !is_key(key) {
        return crate::quanpin::edges_at(keys, at, options);
    }
    let mut edges = Vec::new();
    for (text, len) in choices(&keys[at..]) {
        let kind = if crate::syllable_id(&text).is_some() {
            SpellingKind::Exact
        } else if crate::is_initial(&text) && options.abbrev {
            SpellingKind::Abbrev
        } else if at + len == keys.len() {
            SpellingKind::Partial
        } else {
            continue;
        };
        let spec = if let Some(id) = crate::syllable_id(&text) {
            SyllableSpec::exact(id)
        } else if let Some((lo, hi)) = crate::prefix_range(&text) {
            SyllableSpec::range(lo, hi)
        } else {
            continue;
        };
        edges.push(Edge {
            len: len as u8,
            spec,
            kind,
        });
    }
    edges
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn segmentation_keeps_alternative_boundaries_and_pinned_letters() {
        let shapes = segment(b"52432");
        assert!(shapes.iter().any(|s| s.positions.len() == 2
            && s.positions[0].alternatives.contains(&"kai".to_owned())
            && s.positions[1].alternatives.contains(&"fa".to_owned())));
        assert!(
            shapes
                .iter()
                .any(|s| s.positions.first().is_some_and(|p| p.len == 2))
        );
        let pinned = segment(b"ni'426");
        assert!(
            pinned
                .iter()
                .any(|s| s.positions[0].alternatives == ["ni"] && s.positions[1].start == 3)
        );
        assert!(!segment(b"94").is_empty());
        assert!(segment(b"0").is_empty());
    }
    #[test]
    fn every_registered_syllable_has_an_exact_numeric_edge() {
        for (id, syllable) in SYLLABLES.iter().enumerate() {
            let keys: Vec<_> = syllable.bytes().filter_map(digit_of).collect();
            assert!(
                edges_at(&keys, 0, &EdgeOptions::PLAIN)
                    .iter()
                    .any(|edge| edge.len as usize == keys.len()
                        && edge.spec == SyllableSpec::exact(id as u16)),
                "{syllable}"
            );
        }
        assert_eq!(
            crate::InputScheme::by_name("ninekey"),
            Some(crate::InputScheme::NineKey)
        );
        assert_eq!(crate::InputScheme::NineKey.protocol_key(), "ninekey");
        assert_eq!(
            crate::InputScheme::NineKey.canonical_name(),
            Some("ninekey")
        );
    }
    #[test]
    fn mapping_and_choices_preserve_digits() {
        assert_eq!(digit_of(b'a'), Some(b'2'));
        assert_eq!(digit_of(b'z'), Some(b'9'));
        assert_eq!(digit_of(b'0'), None);
        assert!(!is_key(b'0'));
        for (text, len) in choices(b"643226") {
            assert_eq!(
                text.bytes().filter_map(digit_of).collect::<Vec<_>>(),
                b"643226"[..len]
            );
        }
        assert!(choices(b"643226").contains(&("ni".into(), 2)));
        assert!(choices(b"643226").contains(&("n".into(), 1)));
        assert!(choices(b"0").is_empty());
    }
}
