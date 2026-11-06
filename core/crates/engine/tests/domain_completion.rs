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
