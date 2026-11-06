use super::*;
use engine::Entry;
use engine::testkit::sample_dictionary;

#[test]
fn ambiguous_and_unmatched_fallback_are_deterministic() {
    for reversed in [false, true] {
        let mut entries = vec![
            Entry::new("行", "xian", 10).unwrap(),
            Entry::new("行", "xi an", 2).unwrap(),
        ];
        if reversed {
            entries.reverse();
        }
        let dict = Dictionary::from_entries(entries).unwrap();
        let teacher = Teacher::new(&dict, None);
        let ambiguous = teacher.resolve("行", "xian", None, InputScheme::QuanPin);
        assert_eq!(ambiguous.category, TeachingCategory::Ambiguous);
        assert_eq!(ambiguous.details[0].syllables, ["xian"]);
        let unmatched = teacher.resolve("行", "zz", None, InputScheme::QuanPin);
        assert_eq!(unmatched.category, TeachingCategory::Unmatched);
        assert_eq!(unmatched.details[0].syllables, ["xian"]);
        let raw = teacher.resolve("行x", "xianx", None, InputScheme::QuanPin);
        assert_eq!(raw.category, TeachingCategory::Raw);
        assert!(matches!(raw.segments[1].source, SegmentSource::Raw));
    }
}

#[test]
fn duplicate_slots_for_the_same_reading_count_as_one_path() {
    let dict = Dictionary::from_entries(vec![
        Entry::new("行", "hang", 10).unwrap(),
        Entry::new("行", "hang", 10).unwrap(),
    ])
    .unwrap();
    let result = Teacher::new(&dict, None).resolve("行", "hang", None, InputScheme::QuanPin);
    assert_eq!(result.category, TeachingCategory::Aligned);
}

#[test]
fn annotation_with_non_unit_character_alignment_falls_back() {
    let dict = Dictionary::from_entries(vec![Entry::new("行", "xi an", 10).unwrap()]).unwrap();
    let ids = vec![
        pinyin::syllable_id("xi").unwrap(),
        pinyin::syllable_id("an").unwrap(),
    ];
    let (q, x) = encode(&ids).unwrap();
    let canonical = CanonicalReading {
        syllables: ids,
        quanpin: q,
        xiaohe: x,
    };
    let result =
        Teacher::new(&dict, None).resolve("行", "xian", Some(&canonical), InputScheme::QuanPin);
    assert_eq!(result.category, TeachingCategory::Unmatched);
    assert_eq!(result.details[0].source, "unigram-fallback");
}

#[test]
fn longest_match_prefers_long_words_and_marks_unknown_chars_raw() {
    let dict = sample_dictionary();
    let result = Teacher::new(&dict, None).resolve(
        "中华人民共和国你好x",
        "ignored",
        None,
        InputScheme::QuanPin,
    );
    assert_eq!(
        result
            .segments
            .iter()
            .map(|s| s.text.as_str())
            .collect::<Vec<_>>(),
        ["中华人民共和国", "你好", "x"]
    );
    assert!(result.segments.iter().all(|s| s.selected));
    assert!(matches!(
        result.segments[1].source,
        SegmentSource::Static(_)
    ));
    assert!(matches!(result.segments[2].source, SegmentSource::Raw));
    assert!(result.segments[2].syllables.is_empty());
}

#[test]
fn longest_match_never_looks_past_max_syllables_chars() {
    let dict = Dictionary::from_entries(vec![
        Entry::new("甲乙丙丁戊己庚辛壬", "jia", 9).unwrap(),
        Entry::new("甲", "jia", 1).unwrap(),
        Entry::new("乙丙丁戊己庚辛壬", "yi", 1).unwrap(),
    ])
    .unwrap();
    let result = Teacher::new(&dict, None).resolve(
        "甲乙丙丁戊己庚辛壬",
        "ignored",
        None,
        InputScheme::QuanPin,
    );
    assert_eq!(
        result
            .segments
            .iter()
            .map(|s| s.text.as_str())
            .collect::<Vec<_>>(),
        ["甲", "乙丙丁戊己庚辛壬"]
    );
}

#[test]
fn unmatched_polyphone_takes_likeliest_slot() {
    let dict = sample_dictionary();
    let result = Teacher::new(&dict, None).resolve("行", "ignored", None, InputScheme::QuanPin);
    assert_eq!(result.details[0].syllables, ["xing"]);
}
