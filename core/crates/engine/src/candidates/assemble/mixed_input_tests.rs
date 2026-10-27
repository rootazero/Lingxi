use super::*;
use crate::base::Base;
use crate::candidates::sentence::Bound;
use crate::lexicon::user_id;
use crate::testkit::{sample_dictionary, user_dictionary};

fn english(key: &str, display: &str) -> EnglishIndex {
    EnglishIndex::from_bytes(
        format!(
            "{}\n{key}\t{display}\t9000\tmeasured\ttest\tenglish",
            crate::english::ENGLISH_RESOURCE_HEADER
        )
        .as_bytes(),
    )
    .unwrap()
}

fn sentence(text: &str, parts: Vec<Part>, key_span: usize, all_exact: bool) -> Sentence {
    let word_count = parts.iter().filter(|p| matches!(p, Part::Word(_))).count();
    Sentence {
        text: text.into(),
        score: 0.0,
        abbrev: 0,
        partial: 0,
        all_exact,
        key_span,
        single_word: match parts.as_slice() {
            [Part::Word(id)] => Some(*id),
            _ => None,
        },
        all_raw: word_count == 0,
        last_word: None,
        word_count,
        bounds: vec![Bound {
            end: key_span,
            raw: word_count == 0,
        }],
        parts,
    }
}

fn ranked(word_id: u32, key_span: usize, exact: bool, complete: bool) -> Ranked {
    Ranked {
        word_id,
        key_span,
        syllables: 2,
        exact,
        complete,
        score: 0.0,
    }
}

fn texts<'a>(out: &'a [Candidate], lexicon: &Lexicon<'a>) -> Vec<&'a str> {
    out.iter()
        .map(|c| match &c.text {
            TextRef::Owned(s) => s.as_str(),
            TextRef::Static { word_id } => lexicon.text(*word_id).unwrap(),
        })
        .collect()
}

#[test]
fn exact_english_precedes_weak_chinese() {
    let base = Base::from_dictionary(user_dictionary(&[
        ("我", "wo"),
        ("们", "men"),
        ("我们", "wo men"),
    ]));
    let lexicon = Lexicon::new(&base.dict, None);
    let word = base.dict.entries().find(|e| e.text == "我们").unwrap().id;
    let wo = base.dict.entries().find(|e| e.text == "我").unwrap().id;
    let men = base.dict.entries().find(|e| e.text == "们").unwrap().id;
    for key in ["app", "net", "application", "wall"] {
        for (exact, complete) in [(false, true), (false, false), (true, false)] {
            let out = assemble_with_english(
                &[],
                &[ranked(word, key.len(), exact, complete)],
                &lexicon,
                Some(&english(key, key)),
                key.as_bytes(),
                8,
            );
            assert_eq!(texts(&out, &lexicon), [key, "我们"]);
        }
        let s = sentence(
            "我们",
            vec![Part::Word(wo), Part::Word(men)],
            key.len(),
            true,
        );
        let out = assemble_with_english(
            &[s],
            &[],
            &lexicon,
            Some(&english(key, key)),
            key.as_bytes(),
            8,
        );
        assert_eq!(texts(&out, &lexicon), [key, "我们"]);
    }
}

#[test]
fn exact_identity_survives_earlier_weak_path() {
    let base = sample_dictionary();
    let user = user_dictionary(&[("豪的", "hao de")]);
    let lexicon = Lexicon::new(&base, Some(&user));
    let id = user_id(0);
    let hao = base.entries().find(|e| e.text == "豪").unwrap().id;
    let de = base.entries().find(|e| e.text == "的").unwrap().id;
    let weak = sentence("豪的", vec![Part::Word(hao), Part::Word(de)], 5, false);
    let out = assemble_with_english(
        &[weak],
        &[ranked(id, 5, true, true)],
        &lexicon,
        Some(&english("haode", "haode")),
        b"haode",
        8,
    );
    assert_eq!(texts(&out, &lexicon), ["豪的", "haode"]);
    assert_eq!(out[0].text, TextRef::Static { word_id: id });
}

#[test]
fn all_exact_words_precede_english_across_page_sizes() {
    let base = user_dictionary(&[
        ("好", "hao"),
        ("号", "hao"),
        ("豪", "hao"),
        ("浩", "hao"),
        ("耗", "hao"),
        ("郝", "hao"),
        ("昊", "hao"),
        ("皓", "hao"),
        ("毫", "hao"),
        ("壕", "hao"),
    ]);
    let lexicon = Lexicon::new(&base, None);
    let ranked: Vec<_> = (0..10).map(|id| ranked(id, 4, true, true)).collect();
    for size in [1, 5, 8, 16] {
        let out = assemble_with_english(
            &[],
            &ranked,
            &lexicon,
            Some(&english("hove", "Hove")),
            b"hove",
            size,
        );
        assert_eq!(
            out.iter().position(|c| c.kind == CandidateKind::English),
            Some(10)
        );
    }
}

#[test]
fn mixed_fallback_filter_is_independent_of_english() {
    let base = user_dictionary(&[("T恤", "ti xu"), ("我", "wo"), ("们", "men")]);
    let lexicon = Lexicon::new(&base, None);
    let id = base.entries().find(|e| e.text == "T恤").unwrap().id;
    let s = [
        sentence(
            "appT恤",
            vec![Part::Raw("app".into()), Part::Word(id)],
            3,
            false,
        ),
        sentence("T恤", vec![Part::Word(id)], 3, true),
        sentence("我们", vec![Part::Word(id), Part::Word(id)], 3, true),
        sentence("app", vec![Part::Raw("app".into())], 3, false),
    ];
    let empty =
        EnglishIndex::from_bytes(crate::english::ENGLISH_RESOURCE_HEADER.as_bytes()).unwrap();
    let miss = english("net", "net");
    let hit = english("app", "app");
    for resource in [None, Some(&empty), Some(&miss), Some(&hit)] {
        let out = assemble_with_english(&s, &[], &lexicon, resource, b"app", 8);
        assert!(!texts(&out, &lexicon).contains(&"appT恤"));
        assert!(texts(&out, &lexicon).contains(&"T恤"));
        assert!(texts(&out, &lexicon).contains(&"我们"));
        assert_eq!(
            texts(&out, &lexicon)
                .iter()
                .filter(|&&t| t == "app")
                .count(),
            1
        );
    }
}

#[test]
fn english_replaces_identical_raw_identity() {
    let base = sample_dictionary();
    let lexicon = Lexicon::new(&base, None);
    let raw = sentence("app", vec![Part::Raw("app".into())], 3, false);
    let out = assemble_with_english(
        &[raw],
        &[],
        &lexicon,
        Some(&english("app", "app")),
        b"app",
        8,
    );
    assert_eq!(out.len(), 1);
    assert_eq!(out[0].kind, CandidateKind::English);
    assert_eq!(out[0].key_span, 3);
}

#[test]
fn no_english_keeps_valid_chinese_order() {
    let base = sample_dictionary();
    let lexicon = Lexicon::new(&base, None);
    let s = [sentence(
        "临时句",
        vec![Part::Word(0), Part::Word(1)],
        2,
        true,
    )];
    let ranked = [ranked(0, 2, true, true), ranked(1, 1, false, true)];
    let plain = assemble(&s, &ranked, &lexicon);
    for resource in [None, Some(&english("app", "app"))] {
        let out = assemble_with_english(&s, &ranked, &lexicon, resource, b"ap", 8);
        assert_eq!(out, plain);
    }
}

#[test]
fn filtered_empty_list_retains_selectable_raw() {
    let base = sample_dictionary();
    let lexicon = Lexicon::new(&base, None);
    let s = [sentence(
        "a我",
        vec![Part::Raw("a".into()), Part::Word(0)],
        2,
        false,
    )];
    let out = assemble_with_english(&s, &[], &lexicon, None, b"aw", 8);
    assert_eq!(texts(&out, &lexicon), ["aw"]);
    assert_eq!((out[0].kind, out[0].key_span), (CandidateKind::Raw, 2));
    assert!(assemble_with_english(&[], &[], &lexicon, None, b"", 8).is_empty());
}
