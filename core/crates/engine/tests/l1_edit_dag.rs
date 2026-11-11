//! One-edit recall uses original key coordinates and preserves the normal DAG.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::dag::{SpanPath, paths_from, paths_from_with_budget};
use pinyin::correction::CorrectionBudget;
use pinyin::{EdgeOptions, InputScheme, SyllableSpec, syllable_id};

fn paths(keys: &[u8], correction: bool) -> Vec<SpanPath> {
    paths_from(
        InputScheme::QuanPin,
        &EdgeOptions {
            correction,
            ..EdgeOptions::PLAIN
        },
        keys,
        0,
        8,
        64,
    )
}

fn specs(reading: &[&str]) -> Vec<SyllableSpec> {
    reading
        .iter()
        .map(|text| SyllableSpec::exact(syllable_id(text).unwrap()))
        .collect()
}

#[test]
fn full_pinyin_one_edit_families() {
    for raw in [
        b"zhognguo".as_slice(),
        b"zhobgguo",
        b"zhongguoo",
        b"zhonguo",
    ] {
        let paths = paths(raw, true);
        let path = paths.iter().find(|path| {
            path.specs == specs(&["zhong", "guo"])
                && path.key_end() == raw.len()
                && path.spelling.correction == 1
        });
        let path = path.unwrap_or_else(|| panic!("missing zhong guo for {raw:?}"));
        assert_eq!(path.spelling.abbrev, 0);
        assert_eq!(path.spelling.partial, 0);
        assert_eq!(path.spelling.fuzzy, 0);
        assert_eq!(path.bounds.last(), Some(&raw.len()));
        assert!(path.bounds.windows(2).all(|pair| pair[0] < pair[1]));
    }
}

#[test]
fn cross_syllable_swap_is_atomic() {
    // Synthetic reading an + o: the n/o swap straddles the syllable boundary.
    let paths = paths(b"aon", true);
    assert!(paths.iter().any(|path| {
        path.specs == specs(&["an", "o"]) && path.bounds == [2, 3] && path.spelling.correction == 1
    }));
    assert!(!paths.iter().any(|path| {
        path.specs == specs(&["an"]) && path.bounds == [2] && path.spelling.correction == 1
    }));
}

#[test]
fn enabling_correction_keeps_normal_paths_and_bounds() {
    for raw in [b"zhongguo".as_slice(), b"xian", b"ni'hao", b"aon"] {
        let normal = paths(raw, false);
        let enabled = paths(raw, true);
        assert_eq!(
            normal,
            enabled
                .iter()
                .filter(|path| path.spelling.correction == 0)
                .cloned()
                .collect::<Vec<_>>()
        );
        assert!(enabled.len() <= 128);
    }
}

#[test]
fn endpoint_budget_survives_multiple_root_calls() {
    let mut budget = CorrectionBudget::default();
    let options = EdgeOptions {
        correction: true,
        ..EdgeOptions::PLAIN
    };
    for _ in 0..64 {
        paths_from_with_budget(
            InputScheme::QuanPin,
            &options,
            b"zhognguo",
            0,
            8,
            64,
            &mut budget,
        );
        if budget.is_exhausted() {
            break;
        }
    }
    assert!(budget.is_exhausted());
    assert_eq!(
        paths_from_with_budget(
            InputScheme::QuanPin,
            &options,
            b"nihaoma",
            0,
            8,
            64,
            &mut budget
        ),
        paths(b"nihaoma", false)
    );
}

#[test]
fn apostrophe_blocks_cross_boundary_edits() {
    let paths = paths(b"ao'n", true);
    assert!(!paths.iter().any(|path| {
        path.specs == specs(&["an", "o"]) && path.key_end() == 4 && path.spelling.correction == 1
    }));
}
