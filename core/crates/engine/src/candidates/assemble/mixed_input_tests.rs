use super::*;
use crate::base::Base;
use crate::candidates::sentence::{Bound, Part};
use crate::emoji::{EMOJI_RESOURCE_HEADER, EmojiIndex};
use crate::english::EnglishIndex;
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

fn english_rows(rows: &[(&str, &str)]) -> EnglishIndex {
    let mut resource = String::from(crate::english::ENGLISH_RESOURCE_HEADER);
    for (key, display) in rows {
        resource.push_str(&format!(
            "\n{key}\t{display}\t9000\tmeasured\ttest\tenglish"
        ));
    }
    EnglishIndex::from_bytes(resource.as_bytes()).unwrap()
}

fn emoji(rows: &[(&str, &str)]) -> EmojiIndex {
    let mut resource = String::from(EMOJI_RESOURCE_HEADER);
    for (word, value) in rows {
        resource.push_str(&format!("\n{word}\t{value}"));
    }
    EmojiIndex::parse(&resource).unwrap()
}

fn sentence(text: &str, parts: Vec<Part>, key_span: usize, all_exact: bool) -> Sentence {
    let word_count = parts.iter().filter(|p| matches!(p, Part::Word(_))).count();
    Sentence {
        correction: 0,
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
        literal_raw: false,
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
        correction: 0,
        word_id,
        key_span,
        syllables: 2,
        added_syllables: 0,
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

fn unified(
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    english: Option<&EnglishIndex>,
    raw_keys: &[u8],
    _visible_limit: usize,
) -> Vec<Candidate> {
    assemble_with_resources(
        sentences, ranked, lexicon, english, None, raw_keys, true, false,
    )
}

#[test]
fn full_exact_words_can_outrank_segmented_sentences() {
    for (keys, entries, segmented) in [
        (
            "shiyi",
            [("是以", "shi yi"), ("是", "shi"), ("一", "yi")],
            "是一",
        ),
        (
            "zuheci",
            [("组合词", "zu he ci"), ("组合", "zu he"), ("此", "ci")],
            "组合此",
        ),
    ] {
        let base = user_dictionary(&entries);
        let word = entries[0].0;
        let lexicon = Lexicon::new(&base, None);
        let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
        let mut segmented = sentence(
            segmented,
            vec![Part::Word(id(entries[1].0)), Part::Word(id(entries[2].0))],
            keys.len(),
            true,
        );
        segmented.score = -1.0;
        let mut word_entry = ranked(id(word), keys.len(), true, true);
        word_entry.score = -0.5;
        let out = assemble(&[segmented], &[word_entry], &lexicon);
        assert_eq!(texts(&out, &lexicon)[0], word, "{keys}");
        assert_eq!(out[0].text, TextRef::Static { word_id: id(word) });
        assert_eq!(out[0].kind, CandidateKind::Word);
        assert_eq!(out[1].kind, CandidateKind::Sentence);
    }
}

#[test]
fn weak_full_span_word_stays_below_exact_sentence() {
    let base = user_dictionary(&[("是以", "shi yi"), ("是", "shi"), ("一", "yi")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let exact = sentence(
        "是一",
        vec![Part::Word(id("是")), Part::Word(id("一"))],
        5,
        true,
    );
    let mut weak = ranked(id("是以"), 5, false, true);
    weak.score = 100.0;
    let out = unified(&[exact], &[weak], &lexicon, None, b"shiyi", 8);
    assert_eq!(texts(&out, &lexicon), ["是一", "是以"]);
}

#[test]
fn full_exact_multi_word_sentence_is_owned_and_globally_ordered() {
    let base = user_dictionary(&[("是", "shi"), ("一", "yi"), ("以", "yi")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let weak = sentence(
        "是一",
        vec![Part::Word(id("是")), Part::Word(id("一"))],
        5,
        true,
    );
    let mut strong = sentence(
        "是以",
        vec![Part::Word(id("是")), Part::Word(id("以"))],
        5,
        true,
    );
    strong.score = 10.0;
    let out = unified(&[weak, strong], &[], &lexicon, None, b"shiyi", 8);
    assert_eq!(texts(&out, &lexicon), ["是以", "是一"]);
    assert_eq!(out[0].kind, CandidateKind::Sentence);
    assert_eq!(out[0].text, TextRef::Owned("是以".into()));
}

#[test]
fn completion_remains_eligible_but_cannot_pass_complete_coverage() {
    let base = user_dictionary(&[("组合", "zu he"), ("组合词", "zu he ci"), ("组", "zu")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let mut completion = ranked(id("组合词"), 4, true, false);
    completion.score = 100.0;
    let out = unified(
        &[],
        &[
            completion.clone(),
            ranked(id("组"), 2, true, true),
            ranked(id("组合"), 4, true, true),
        ],
        &lexicon,
        None,
        b"zuhe",
        8,
    );
    assert_eq!(texts(&out, &lexicon), ["组合", "组合词", "组"]);
    assert_eq!(out[1].kind, CandidateKind::Completion);
    let incomplete = assemble(
        &[],
        &[ranked(id("组"), 2, true, true), completion],
        &lexicon,
    );
    assert_eq!(texts(&incomplete, &lexicon), ["组合词", "组"]);
}

#[test]
fn duplicate_sentence_and_word_keep_stronger_static_identity_after_sorting() {
    let base = user_dictionary(&[("是以", "shi yi"), ("是", "shi"), ("以", "yi")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let duplicate = sentence(
        "是以",
        vec![Part::Word(id("是")), Part::Word(id("以"))],
        5,
        true,
    );
    let out = unified(
        &[duplicate],
        &[ranked(id("是以"), 5, true, true)],
        &lexicon,
        None,
        b"shiyi",
        8,
    );
    assert_eq!(texts(&out, &lexicon), ["是以"]);
    assert_eq!(
        out[0].text,
        TextRef::Static {
            word_id: id("是以")
        }
    );
    assert_eq!(out[0].kind, CandidateKind::Word);
}

#[test]
fn evidence_limits_apply_after_sources_compete_and_preserve_exact_sentence_kind() {
    let base = user_dictionary(&[("是以", "shi yi"), ("是", "shi"), ("一", "yi")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let segmented = [sentence(
        "是一",
        vec![Part::Word(id("是")), Part::Word(id("一"))],
        5,
        true,
    )];
    let words = [ranked(id("是以"), 5, true, true)];
    for result in [
        assemble_evidence_with_resources("shiyi", &segmented, &words, &lexicon, 1),
        assemble_shuangpin_fallback_evidence_with_resources(
            "shiyi", &segmented, &words, &lexicon, 1,
        ),
    ] {
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].stable.text, "是以");
        assert_eq!(result[0].stable.word_id, Some(id("是以")));
    }
    let result = assemble_evidence_with_resources("shiyi", &segmented, &[], &lexicon, 1);
    assert!(result[0].coverage.full && result[0].coverage.exact_reading);
    assert!(
        result[0].coverage.complete && !result[0].coverage.partial && !result[0].coverage.prefix
    );
    assert_eq!(result[0].candidate.kind, CandidateKind::Sentence);
    assert_eq!(result[0].stable.word_id, None);
    assert!(assemble_evidence_with_resources("shiyi", &segmented, &words, &lexicon, 0).is_empty());
}

#[test]
fn domain_full_span_word_competes_by_score_not_source_tier() {
    let base = user_dictionary(&[("是", "shi"), ("一", "yi")]);
    let domain = user_dictionary(&[("是以", "shi yi")]);
    let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let word = crate::lexicon::domain_id(domain.entries().next().unwrap().id);
    let exact = sentence(
        "是一",
        vec![Part::Word(id("是")), Part::Word(id("一"))],
        5,
        true,
    );
    let mut weak = ranked(word, 5, true, true);
    weak.score = 100.0;
    let result = assemble_evidence_with_resources(
        "shiyi",
        std::slice::from_ref(&exact),
        std::slice::from_ref(&weak),
        &lexicon,
        2,
    );
    assert_eq!(result[0].stable.text, "是以");
    assert_eq!(result[1].stable.text, "是一");
    assert_eq!(result[0].source.tier, SourceTier::Domain);
    let index = english("shiyi", "ShiYi");
    let result = unified(&[exact], &[weak], &lexicon, Some(&index), b"shiyi", 8);
    assert_eq!(texts(&result, &lexicon), ["是以", "ShiYi", "是一"]);
}

#[test]
fn source_merge_keeps_distinct_ownership_for_global_deduplication() {
    let base = user_dictionary(&[("是以", "shi yi")]);
    let user = user_dictionary(&[("是以", "shi yi")]);
    let lexicon = Lexicon::new(&base, Some(&user));
    let primary = base.entries().next().unwrap().id;
    let learned = user_id(user.entries().next().unwrap().id);
    let merged = crate::candidates::prefix::merge(
        vec![
            ranked(learned, 5, true, true),
            ranked(primary, 5, true, true),
        ],
        &lexicon,
    );
    let result = assemble_evidence_with_resources("shiyi", &[], &merged, &lexicon, merged.len());
    assert_eq!(
        result.len(),
        2,
        "all owner facts survive until preference/score merge"
    );
    let final_entries = crate::candidates::evidence::sort_and_dedupe(result.clone());
    let reverse_entries =
        crate::candidates::evidence::sort_and_dedupe(result.into_iter().rev().collect());
    assert_eq!(
        final_entries, reverse_entries,
        "enumeration order cannot choose the owner"
    );
    assert_eq!(final_entries.len(), 1);
    assert_eq!(final_entries[0].stable.word_id, Some(primary));
    assert_eq!(final_entries[0].source.tier, SourceTier::Primary);
}

#[test]
fn full_assembly_keeps_only_strongest_coverage_of_repeated_static_char() {
    let base = user_dictionary(&[("是", "shi"), ("事", "shi")]);
    let lexicon = Lexicon::new(&base, None);
    let id = base.entries().next().unwrap().id;
    let mut weak = ranked(id, 1, false, true);
    weak.syllables = 1;
    weak.score = 120.0;
    let mut longer = weak.clone();
    longer.key_span = 2;
    longer.score = 1.0;
    let mut exact = weak.clone();
    exact.exact = true;
    exact.score = -100.0;
    for mut pool in [
        vec![weak.clone(), longer.clone()],
        vec![longer.clone(), exact.clone()],
    ] {
        let expected = pool[1].clone();
        for _ in 0..2 {
            let rows = assemble_with_resources_evidence(
                &[],
                &pool,
                &lexicon,
                None,
                None,
                b"shix",
                false,
                false,
                CandidatePolicy::Normal,
            );
            let winners: Vec<_> = rows
                .iter()
                .filter(|e| e.stable.word_id == Some(id))
                .collect();
            assert_eq!(winners.len(), 1);
            assert_eq!(winners[0].coverage.key_span as usize, expected.key_span);
            assert_eq!(winners[0].coverage.exact_reading, expected.exact);
            pool.reverse();
        }
    }
}

#[test]
fn partial_single_word_sentence_keeps_static_completion_identity() {
    let base = user_dictionary(&[("组合词", "zu he ci"), ("组合", "zu he")]);
    let lexicon = Lexicon::new(&base, None);
    let id = |text| base.entries().find(|entry| entry.text == text).unwrap().id;
    let mut partial = sentence("组合词", vec![Part::Word(id("组合词"))], 4, false);
    partial.partial = 1;
    let result = assemble_evidence_with_resources(
        "zuhe",
        &[partial],
        &[ranked(id("组合"), 4, true, true)],
        &lexicon,
        2,
    );
    assert_eq!(result[0].stable.text, "组合");
    assert_eq!(result[1].candidate.kind, CandidateKind::Completion);
    assert_eq!(result[1].stable.word_id, Some(id("组合词")));
    assert!(result[1].coverage.prefix);
    assert!(!result[1].coverage.complete);
}

#[test]
fn unified_assembly_orders_english_completions_and_chinese() {
    let base = Base::from_dictionary(user_dictionary(&[("啊", "a"), ("阿", "a")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let ids: Vec<_> = base.dict.entries().map(|entry| entry.id).collect();
    let ranked = [
        ranked(ids[0], 1, false, true),
        ranked(ids[1], 1, false, true),
    ];
    let out = assemble_with_resources(
        &[],
        &ranked,
        &lexicon,
        Some(&english_rows(&[
            ("applicant", "Applicant"),
            ("application", "Application"),
            ("applicative", "Applicative"),
            ("applicator", "Applicator"),
        ])),
        None,
        b"applic",
        true,
        true,
    );
    assert_eq!(
        texts(&out, &lexicon),
        ["Applicant", "Application", "Applicative", "啊", "阿"]
    );
    assert!(
        out.iter()
            .take(3)
            .all(|candidate| candidate.kind == CandidateKind::English)
    );
    assert!(out.iter().take(3).all(|candidate| candidate.key_span == 6));
}

#[test]
fn completed_full_span_abbreviation_does_not_outrank_english() {
    let base = Base::from_dictionary(user_dictionary(&[("这", "zhe"), ("啊", "a")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let zhe = base
        .dict
        .entries()
        .find(|entry| entry.text == "这")
        .unwrap()
        .id;
    let ah = base
        .dict
        .entries()
        .find(|entry| entry.text == "啊")
        .unwrap()
        .id;
    let out = assemble_with_resources(
        &[],
        &[ranked(zhe, 2, false, true), ranked(ah, 1, false, true)],
        &lexicon,
        Some(&english_rows(&[("zhang", "Zhang"), ("zho", "Zho")])),
        None,
        b"zh",
        true,
        false,
    );

    assert_eq!(texts(&out, &lexicon), ["Zhang", "Zho", "这", "啊"]);
}

#[test]
fn exact_english_suppresses_prefix_completions() {
    let base = Base::from_dictionary(user_dictionary(&[("哦", "o")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let oh = base
        .dict
        .entries()
        .find(|entry| entry.text == "哦")
        .unwrap()
        .id;
    let out = assemble_with_resources(
        &[],
        &[ranked(oh, 1, false, true)],
        &lexicon,
        Some(&english_rows(&[
            ("ok", "OK"),
            ("oka", "oka"),
            ("okd", "okd"),
        ])),
        None,
        b"ok",
        true,
        false,
    );

    assert_eq!(texts(&out, &lexicon), ["OK", "哦"]);
}
#[test]
fn exact_chinese_stays_before_english_completions() {
    let base = Base::from_dictionary(user_dictionary(&[("应用", "ying yong"), ("啊", "a")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let applied = base
        .dict
        .entries()
        .find(|entry| entry.text == "应用")
        .unwrap()
        .id;
    let ah = base
        .dict
        .entries()
        .find(|entry| entry.text == "啊")
        .unwrap()
        .id;
    let out = assemble_with_resources(
        &[],
        &[ranked(applied, 6, true, true), ranked(ah, 1, false, true)],
        &lexicon,
        Some(&english_rows(&[
            ("applic", "Applic"),
            ("application", "Application"),
        ])),
        None,
        b"applic",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["应用", "Applic", "啊"]);
}

#[test]
fn emoji_uses_first_full_span_source_and_third_slot() {
    let base = Base::from_dictionary(user_dictionary(&[("开心", "kai xin"), ("开新", "kai xin")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let mut ids = base.dict.entries().map(|entry| (entry.text, entry.id));
    let first = ids.find(|(text, _)| *text == "开心").unwrap().1;
    let second = ids.find(|(text, _)| *text == "开新").unwrap().1;
    let out = assemble_with_resources(
        &[],
        &[ranked(first, 6, true, true), ranked(second, 6, true, true)],
        &lexicon,
        None,
        Some(&emoji(&[("开心", "😊")])),
        b"kaixin",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["开心", "开新", "😊"]);
}

#[test]
fn emoji_does_not_search_later_l1_sources() {
    let base = Base::from_dictionary(user_dictionary(&[("开心", "kai xin"), ("开新", "kai xin")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let first = base
        .dict
        .entries()
        .find(|entry| entry.text == "开心")
        .unwrap()
        .id;
    let second = base
        .dict
        .entries()
        .find(|entry| entry.text == "开新")
        .unwrap()
        .id;
    let out = assemble_with_resources(
        &[],
        &[ranked(first, 6, true, true), ranked(second, 6, true, true)],
        &lexicon,
        None,
        Some(&emoji(&[("开新", "😊")])),
        b"kaixin",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["开心", "开新"]);
}

#[test]
fn emoji_preserves_mapping_for_a_complete_english_first_candidate() {
    let base = Base::from_dictionary(user_dictionary(&[("哦", "o")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let id = base.dict.entries().next().unwrap().id;
    let out = assemble_with_resources(
        &[],
        &[ranked(id, 1, false, true)],
        &lexicon,
        Some(&english_rows(&[("ok", "ok")])),
        Some(&emoji(&[("ok", "👌")])),
        b"ok",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["ok", "哦", "👌"]);
}

#[test]
fn emoji_short_list_has_no_padding() {
    let base = Base::from_dictionary(user_dictionary(&[("开心", "kai xin")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let id = base.dict.entries().next().unwrap().id;
    let out = assemble_with_resources(
        &[],
        &[ranked(id, 6, true, true)],
        &lexicon,
        None,
        Some(&emoji(&[("开心", "😊")])),
        b"kaixin",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["开心", "😊"]);
}

#[test]
fn emoji_is_one_fixed_slot_with_independent_toggles() {
    let base = Base::from_dictionary(user_dictionary(&[("哦", "o"), ("哈哈", "ha ha")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let oh = base
        .dict
        .entries()
        .find(|entry| entry.text == "哦")
        .unwrap()
        .id;
    let haha = base
        .dict
        .entries()
        .find(|entry| entry.text == "哈哈")
        .unwrap()
        .id;
    let english = english_rows(&[("haha", "haha")]);
    let emoji = emoji(&[("haha", "😄"), ("哈哈", "😄"), ("哦", "😮")]);
    let out = assemble_with_resources(
        &[],
        &[ranked(oh, 1, false, true), ranked(haha, 4, false, true)],
        &lexicon,
        Some(&english),
        Some(&emoji),
        b"haha",
        true,
        true,
    );
    assert_eq!(texts(&out, &lexicon), ["haha", "哈哈", "😄", "哦"]);
    assert_eq!(
        out.iter()
            .filter(|candidate| candidate.kind == CandidateKind::Emoji)
            .count(),
        1
    );

    let no_english = assemble_with_resources(
        &[],
        &[ranked(oh, 2, false, true)],
        &lexicon,
        Some(&english),
        Some(&emoji),
        b"haha",
        false,
        true,
    );
    assert!(
        no_english
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::English)
    );
    assert_eq!(texts(&no_english, &lexicon), ["haha", "哦"]);

    let no_emoji = assemble_with_resources(
        &[],
        &[ranked(oh, 2, false, true)],
        &lexicon,
        Some(&english),
        Some(&emoji),
        b"haha",
        true,
        false,
    );
    assert!(
        no_emoji
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::Emoji)
    );
}

#[test]
fn emoji_is_fixed_slot_and_skips_raw_candidates() {
    let base = Base::from_dictionary(user_dictionary(&[("哈哈", "ha ha")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let id = base.dict.entries().next().unwrap().id;
    let raw = sentence("raw", vec![Part::Raw("raw".into())], 3, false);
    let emoji = emoji(&[("raw", "❌"), ("哈哈", "😄")]);
    let out = assemble_with_resources(
        &[raw],
        &[ranked(id, 4, false, true)],
        &lexicon,
        None,
        Some(&emoji),
        b"haha",
        true,
        true,
    );
    assert!(
        out.iter()
            .any(|candidate| candidate.kind == CandidateKind::Emoji)
    );
    let mapped = out
        .iter()
        .position(|candidate| candidate.kind == CandidateKind::Word)
        .unwrap();
    assert_eq!(out[mapped + 1].kind, CandidateKind::Raw);
    assert_eq!(out[mapped + 2].kind, CandidateKind::Emoji);
    assert_eq!(texts(&out, &lexicon), ["哈哈", "raw", "😄"]);
}

#[test]
fn partial_l1_sources_cannot_supply_emoji() {
    let base = Base::from_dictionary(user_dictionary(&[("哈哈", "ha ha")]));
    let lexicon = Lexicon::new(&base.dict, None);
    let id = base.dict.entries().next().unwrap().id;
    let out = assemble_with_resources(
        &[],
        &[ranked(id, 2, false, true)],
        &lexicon,
        None,
        Some(&emoji(&[("哈哈", "😄")])),
        b"haha",
        true,
        true,
    );
    assert!(
        out.iter()
            .all(|candidate| candidate.kind != CandidateKind::Emoji)
    );
}

#[test]
fn prefix_completion_limits_and_input_rules_are_unified() {
    let base = sample_dictionary();
    let lexicon = Lexicon::new(&base, None);
    let english = english_rows(&[
        ("app", "App"),
        ("apple", "Apple"),
        ("application", "Application"),
        ("applicative", "Applicative"),
        ("applicator", "Applicator"),
    ]);
    let exact = unified(&[], &[], &lexicon, Some(&english), b"appl", 8);
    assert_eq!(
        texts(&exact, &lexicon),
        ["Apple", "Application", "Applicative"]
    );
    let apostrophe = unified(&[], &[], &lexicon, Some(&english), b"app'", 8);
    assert!(
        apostrophe
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::English)
    );
    let non_ascii = unified(&[], &[], &lexicon, Some(&english), b"ap\xff", 8);
    assert!(
        non_ascii
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::English)
    );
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
        for (exact, complete) in [(false, false), (true, false)] {
            let out = unified(
                &[],
                &[ranked(word, key.len(), exact, complete)],
                &lexicon,
                Some(&english(key, key)),
                key.as_bytes(),
                8,
            );
            let expected = if complete && !exact {
                ["我们", key]
            } else {
                [key, "我们"]
            };
            assert_eq!(texts(&out, &lexicon), expected);
        }
        let s = sentence(
            "我们",
            vec![Part::Word(wo), Part::Word(men)],
            key.len(),
            true,
        );
        let out = unified(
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
    let out = unified(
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
fn resources_are_placed_after_the_final_core_sort() {
    let base = user_dictionary(&[("甲", "a a"), ("乙", "a a")]);
    let core = |text: &str, kind: CandidateKind, tier: SourceTier, generation| {
        let word_id = base.entries().find(|entry| entry.text == text).unwrap().id;
        CandidateEvidence::new(
            Candidate {
                text: TextRef::Static { word_id },
                key_span: 3,
                kind,
            },
            CoverageEvidence::new(3, true, true, false, false, true),
            SourceEvidence::new(kind, tier, tier == SourceTier::User),
            ScoreEvidence::new(0.0, 0.0, 0.0, 0),
            StableEvidence::new(Some(word_id), text, generation),
        )
    };
    let entries = vec![
        core("甲", CandidateKind::Word, SourceTier::Domain, 0),
        english_evidence(Some(&english_rows(&[("aaa", "Aaa")])), b"aaa", true, true)
            .pop()
            .unwrap(),
        core("乙", CandidateKind::Word, SourceTier::Domain, 1),
        CandidateEvidence::new(
            Candidate {
                text: TextRef::Owned("个人".into()),
                key_span: 3,
                kind: CandidateKind::PersonalExpression { token_id: 1 },
            },
            CoverageEvidence::new(3, true, true, false, false, true),
            SourceEvidence::new(
                CandidateKind::PersonalExpression { token_id: 1 },
                SourceTier::Personal,
                true,
            ),
            ScoreEvidence::new(0.0, 0.0, 0.0, 1),
            StableEvidence::new(None, "个人", 1),
        ),
    ];

    let output = crate::candidates::evidence::sort_and_place_resources(
        entries,
        crate::candidates::evidence::ResourcePolicy::Normal,
    );
    let texts = output
        .iter()
        .map(|entry| entry.stable.text.as_str())
        .collect::<Vec<_>>();
    // A new personal entry follows the static leader. Both exact words precede English.
    assert_eq!(texts, ["乙", "个人", "甲", "Aaa"]);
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
        let out = unified(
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
        let out = unified(&s, &[], &lexicon, resource, b"app", 8);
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
    let out = unified(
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
    let no_english = unified(&s, &ranked, &lexicon, None, b"ap", 8);
    assert_eq!(no_english, plain);
    let with_english = unified(
        &s,
        &ranked,
        &lexicon,
        Some(&english("app", "app")),
        b"ap",
        8,
    );
    assert_eq!(with_english[0].text, TextRef::Static { word_id: 0 });
    assert_eq!(with_english[1].kind, CandidateKind::English);
    assert_eq!(with_english[2].text, TextRef::Owned("临时句".into()));
    assert_eq!(with_english[3].text, TextRef::Static { word_id: 1 });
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
    let out = unified(&s, &[], &lexicon, None, b"aw", 8);
    assert_eq!(texts(&out, &lexicon), ["aw"]);
    assert_eq!((out[0].kind, out[0].key_span), (CandidateKind::Raw, 2));
    assert!(unified(&[], &[], &lexicon, None, b"", 8).is_empty());
}
