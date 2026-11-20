#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::lexicon::{Lexicon, is_domain};
use engine::{
    Base, CandidateKind, Dictionary, Engine, EngineConfig, InputScheme, KeyEvent, SyllableSpec,
};

fn base(domain: bool) -> Base {
    let base = Base::from_dictionary(Dictionary::parse_tsv(
        "豪\thao\t100\n豪豪\thao hao\t100\n豪豪啊啊\thao hao a a\t10000\n豪豪啊啊啊\thao hao a a a\t9000\n").unwrap());
    if domain {
        base.with_domain(
            Dictionary::parse_tsv("豪豪啊\thao hao a\t1\n别的\tbie de\t10000\n").unwrap(),
        )
    } else {
        base
    }
}
fn typed(base: Base, scheme: &str, keys: &str, limit: usize) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    config.completion_candidates = limit;
    let mut engine = Engine::new(base, config);
    for b in keys.bytes() {
        engine.handle(KeyEvent::Char(b));
    }
    engine
}
fn completions(e: &Engine) -> Vec<engine::Candidate> {
    e.candidates(0, 100)
        .into_iter()
        .filter(|c| c.kind == CandidateKind::Completion)
        .collect()
}

#[test]
fn domain_prefix_is_recalled_with_a_bounded_budget() {
    for (scheme, keys) in [("quanpin", "haohao"), ("xiaohe", "hchc")] {
        for limit in [1, 4] {
            let e = typed(base(true), scheme, keys, limit);
            let c = completions(&e);
            assert!(c.len() <= limit);
            assert_eq!(e.resolve(&c[0].text), "豪豪啊", "{scheme}, limit={limit}");
            assert!(matches!(c[0].text, engine::TextRef::Static { word_id } if is_domain(word_id)));
        }
    }
}

#[test]
fn complete_word_beats_long_completion() {
    let e = typed(base(true), "quanpin", "haohao", 4);
    assert_eq!(e.resolve(&e.frame().candidates[0].text), "豪豪");
    assert_ne!(e.frame().candidates[0].kind, CandidateKind::Completion);
    let c = completions(&e);
    assert_eq!(
        c.iter().map(|c| e.resolve(&c.text)).collect::<Vec<_>>(),
        ["豪豪啊", "豪豪啊啊", "豪豪啊啊啊"]
    );
}

#[test]
fn partial_input_never_claims_complete_reading() {
    for (scheme, keys) in [("quanpin", "haohao"), ("xiaohe", "hchc")] {
        let mut e = typed(base(true), scheme, keys, 4);
        let index = e
            .candidates(0, 100)
            .iter()
            .position(|c| e.resolve(&c.text) == "豪豪啊")
            .unwrap();
        let candidate = e.candidates(0, 100)[index].clone();
        assert_eq!(candidate.kind, CandidateKind::Completion);
        assert_eq!(usize::from(candidate.key_span), keys.len());
        assert_eq!(e.current_selection_preference(), None);
        let frame = e.handle(KeyEvent::Select(index as u32));
        assert_eq!(frame.commit.as_deref(), Some("豪豪啊"));
        assert!(e.keys().is_empty());
        assert_eq!(frame.confirmed_expression.unwrap().syllables.len(), 3);
    }
}

#[test]
fn disabling_domain_keeps_base_completions() {
    let e = typed(base(false), "quanpin", "haohao", 4);
    let c = completions(&e);
    assert_eq!(
        c.iter().map(|c| e.resolve(&c.text)).collect::<Vec<_>>(),
        ["豪豪啊啊", "豪豪啊啊啊"]
    );
    assert!(
        c.iter()
            .all(|c| matches!(c.text, engine::TextRef::Static { word_id } if !is_domain(word_id)))
    );
}

#[test]
fn prefix_pool_dedupes_canonical_identity_not_just_text() {
    let base = engine::testkit::user_dictionary(&[("行行啊", "hang hang a")]);
    let domain =
        engine::testkit::user_dictionary(&[("行行啊", "hang hang a"), ("行行啊", "xing xing a")]);
    let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
    let hang = engine::syllable_id("hang").unwrap();
    let xing = engine::syllable_id("xing").unwrap();
    let specs = [SyllableSpec::range(hang.min(xing), hang.max(xing) + 1); 2];
    let c = lexicon.lookup_prefix(&specs, 4);
    assert_eq!(c.len(), 2);
    assert_ne!(lexicon.key_of(c[0]), lexicon.key_of(c[1]));
    assert!(c.iter().all(|id| lexicon.text(*id) == Some("行行啊")));
    for specs in [
        Vec::new(),
        vec![SyllableSpec::SEPARATOR],
        vec![SyllableSpec::exact(engine::syllable_id("ni").unwrap())],
    ] {
        assert!(lexicon.lookup_prefix(&specs, 4).is_empty());
    }
    assert!(lexicon.lookup_prefix(&specs, 0).is_empty());
}

// --- Span-budget evidence (Task 3) ---------------------------------------------------------
//
// A complete one-syllable span spends `span_candidates` slots on the base homophones before the
// domain-only record is appended and the whole result is truncated again to the same budget. The
// record still exists in the domain dictionary (`find` proves exact membership), it just cannot be
// seen in the final pool. Raising only that budget is enough to surface it.

const SATURATED_HOMOPHONES: &str =
    "星\txing\t900\n行\txing\t800\n型\txing\t700\n醒\txing\t600\n幸\txing\t500\n杏\txing\t400\n";
const SATURATED_DOMAIN: &str = "猩\txing\t1\n";

fn typed_span(base: Base, scheme: &str, keys: &str, span_candidates: usize) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    config
        .set("span_candidates", &span_candidates.to_string())
        .unwrap();
    let mut engine = Engine::new(base, config);
    for b in keys.bytes() {
        engine.handle(KeyEvent::Char(b));
    }
    engine
}

/// Lexicon-backed one-syllable entries only: sentence assembly can repeat the same text next to
/// the word entry, which is not what the span budget decides.
fn all_texts(engine: &Engine) -> Vec<String> {
    engine
        .candidates(0, 100)
        .iter()
        .filter(|candidate| matches!(candidate.kind, CandidateKind::Char | CandidateKind::Word))
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .collect()
}

fn chosen_text(engine: &Engine) -> String {
    engine
        .explain()
        .chosen
        .iter()
        .map(|arc| arc.text.as_str())
        .collect()
}

#[test]
fn saturated_span_has_existing_domain_target_but_not_in_the_budget_limited_lookup() {
    let base_dict = Dictionary::parse_tsv(SATURATED_HOMOPHONES).unwrap();
    let domain_dict = Dictionary::parse_tsv(SATURATED_DOMAIN).unwrap();
    let lexicon = Lexicon::with_domain(&base_dict, Some(&domain_dict), None);
    let xing = [engine::syllable_id("xing").unwrap()];
    let specs = [SyllableSpec::exact(xing[0])];

    // `find` proves the exact reading + text membership the budget-limited lookup loses.
    let target = lexicon
        .find(&xing, "\u{7329}")
        .expect("domain-only target is an exact member");
    assert!(is_domain(target));
    assert_eq!(lexicon.text(target), Some("\u{7329}"));

    // Base-only context has no target at all: the miss is not a ranking preference.
    let base_only = Lexicon::new(&base_dict, None);
    assert_eq!(base_only.find(&xing, "\u{7329}"), None);
    assert!(
        !base_only
            .lookup(&specs, 8)
            .iter()
            .any(|&id| base_only.text(id) == Some("\u{7329}"))
    );

    // Six base homophones fill the per-span budget; the domain hit is truncated straight back out.
    let budget = lexicon.lookup(&specs, 6);
    assert_eq!(budget.len(), 6);
    assert!(budget.iter().all(|&id| !is_domain(id)));
    assert!(
        budget
            .iter()
            .all(|&id| lexicon.text(id) != Some("\u{7329}"))
    );

    // One extra slot surfaces the same record without re-ranking anything.
    let expanded = lexicon.lookup(&specs, 7);
    assert_eq!(expanded.len(), 7);
    assert_eq!(&expanded[..6], &budget[..]);
    assert_eq!(expanded.last(), Some(&target));
}

/// The plan expected the span budget to decide whether the target is in the *final* pool.
/// Measured behaviour differs and is pinned here: `Lexicon::lookup` honours the budget, but the
/// prefix path (`candidates::prefix::rank_paths`) looks up exact paths with `usize::MAX`, so the
/// same record is merged into the visible candidates at every budget. What the budget does change is
/// whether the record reaches the *lattice* (`explain`): at 6 it is not even a loser and `\u{661f}` stays
/// chosen; at 7 it enters the lattice, becomes the chosen path through the domain source tier, and
/// pushes `\u{661f}` into the losers. This is evidence for the parent, not a production change.
#[test]
fn span_budget_changes_the_chosen_path_not_the_visible_pool() {
    let saturated = || {
        Base::from_dictionary(Dictionary::parse_tsv(SATURATED_HOMOPHONES).unwrap())
            .with_domain(Dictionary::parse_tsv(SATURATED_DOMAIN).unwrap())
    };

    let baseline = typed_span(saturated(), "quanpin", "xing", 6);
    let baseline_texts = all_texts(&baseline);
    // The domain source tier places the record first even though lookup(exact, 6) dropped it...
    assert_eq!(baseline_texts[0], "\u{7329}");
    // ...so it *is* in the final pool: the plan's "not in final pool" is not the mechanism.
    assert!(baseline_texts.contains(&"\u{7329}".to_owned()));
    assert_eq!(baseline_texts.len(), 7);
    assert_eq!(chosen_text(&baseline), "\u{661f}");
    // Span-pruned records never reach the loser list, so the prune happens before sentence ranking.
    assert!(
        baseline
            .explain()
            .losers
            .iter()
            .all(|(text, _)| text != "\u{7329}")
    );

    for span in [1usize, 6, 7, 8] {
        let engine = typed_span(saturated(), "quanpin", "xing", span);
        assert_eq!(
            all_texts(&engine),
            baseline_texts,
            "span_candidates={span} does not change the visible pool"
        );
    }

    let expanded = typed_span(saturated(), "quanpin", "xing", 7);
    // One slot more puts the same record into the lattice, where the domain tier wins the sentence.
    assert_eq!(chosen_text(&expanded), "\u{7329}");
    assert!(
        expanded
            .explain()
            .losers
            .iter()
            .any(|(text, _)| text == "\u{661f}")
    );

    let visible = expanded
        .candidates(0, 100)
        .into_iter()
        .find(|candidate| {
            expanded.resolve(&candidate.text) == "\u{7329}"
                && matches!(candidate.kind, CandidateKind::Char | CandidateKind::Word)
        })
        .expect("the domain record is a real full-span candidate");
    assert_eq!(usize::from(visible.key_span), "xing".len());
    assert_ne!(visible.kind, CandidateKind::Completion);
}

#[test]
fn exact_membership_is_per_reading_and_same_reading_duplicates_keep_the_base_record() {
    let base = Dictionary::parse_tsv("行\thang\t900\n").unwrap();
    let domain = Dictionary::parse_tsv("行\txing\t10\n行\thang\t5\n").unwrap();
    let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
    let hang = [engine::syllable_id("hang").unwrap()];
    let xing = [engine::syllable_id("xing").unwrap()];

    let hang_id = lexicon.find(&hang, "行").expect("base reading member");
    let xing_id = lexicon.find(&xing, "行").expect("domain reading member");
    assert_eq!(lexicon.text(hang_id), lexicon.text(xing_id));
    assert!(!is_domain(hang_id));
    assert!(is_domain(xing_id));
    assert_ne!(
        hang_id, xing_id,
        "same text, different reading is not one id"
    );

    // The same-reading duplicate does not displace or duplicate the base record.
    let same_reading = lexicon.lookup(&[SyllableSpec::exact(hang[0])], 10);
    assert_eq!(same_reading, [hang_id]);
}

// --- Cross-layout full-span order ----------------------------------------------------------
//
// A fully typed two-syllable fixture is decoded to the same syllables by every registered table, so
// the full-span candidate order is a shared property of the decoded evidence, not of the scheme.

const LAYOUT_BASE: &str = "\
星河\txing he\t9000
星和\txing he\t8000
醒河\txing he\t7000
星\txing\t600
河\the\t500
";

const LAYOUT_WORDS: [&str; 3] = ["星河", "星和", "醒河"];

fn full_span_texts(engine: &Engine, span: usize) -> Vec<String> {
    engine
        .candidates(0, 200)
        .iter()
        .filter(|candidate| usize::from(candidate.key_span) == span)
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .collect()
}

fn layout_engine(scheme: InputScheme) -> Engine {
    Engine::new(
        Base::from_tsv(LAYOUT_BASE).unwrap(),
        EngineConfig::new(scheme),
    )
}

#[test]
fn full_span_candidate_order_is_identical_across_builtin_double_pinyin_layouts() {
    let mut quanpin = layout_engine(InputScheme::QuanPin);
    for key in "xinghe".bytes() {
        quanpin.handle(KeyEvent::Char(key));
    }
    // QuanPin may add abbreviation spellings of the same keys; only the fixture words are compared.
    let quanpin_order: Vec<String> = full_span_texts(&quanpin, "xinghe".len())
        .into_iter()
        .filter(|text| LAYOUT_WORDS.contains(&text.as_str()))
        .collect();
    assert_eq!(quanpin_order, LAYOUT_WORDS);

    let mut expected: Option<Vec<String>> = None;
    for builtin in pinyin::BuiltinDoublePinyin::ALL {
        let scheme = pinyin::DoublePinyinScheme::builtin(builtin).unwrap();
        let xing = scheme.encode(engine::syllable_id("xing").unwrap()).unwrap();
        let he = scheme.encode(engine::syllable_id("he").unwrap()).unwrap();
        let keys: Vec<u8> = [xing, he].concat();

        let mut engine = layout_engine(InputScheme::DoublePinyin(scheme));
        for key in &keys {
            engine.handle(KeyEvent::Char(*key));
        }
        assert_eq!(engine.display_pinyin(), "xinghe", "{builtin:?}");

        let texts = full_span_texts(&engine, keys.len());
        let filtered: Vec<String> = texts
            .iter()
            .filter(|text| LAYOUT_WORDS.contains(&text.as_str()))
            .cloned()
            .collect();
        assert_eq!(filtered, LAYOUT_WORDS, "{builtin:?}");

        match &expected {
            None => expected = Some(texts),
            Some(first) => assert_eq!(&texts, first, "{builtin:?} shares decoded evidence"),
        }
    }
}
