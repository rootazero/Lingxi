//! Mixed input behavior through the production Engine, with hand-written dictionaries.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::user_dictionary;
use engine::{
    Base, CandidateKind, Engine, EngineConfig, EnglishIndex, Frame, InputScheme, KeyEvent,
    PreeditKind,
};

fn base() -> Base {
    let mut resource = String::from(engine::ENGLISH_RESOURCE_HEADER);
    for (key, display) in [
        ("a", "A"),
        ("an", "an"),
        ("app", "app"),
        ("application", "application"),
        ("aw", "aw"),
        ("bung", "bung"),
        ("can", "can"),
        ("github", "GitHub"),
        ("hove", "hove"),
        ("in", "IN"),
        ("l", "L"),
        ("net", "net"),
        ("wall", "wall"),
        ("wechat", "WeChat"),
        ("women", "women"),
    ] {
        resource.push_str(&format!(
            "\n{key}\t{display}\t9000\tmeasured\ttest\tenglish"
        ));
    }
    Base::from_dictionary(user_dictionary(&[
        ("啊", "a"),
        ("了", "le"),
        ("安", "an"),
        ("餐", "can"),
        ("我们", "wo men"),
        ("或者", "huo zhe"),
        ("不能", "bu neng"),
        ("我", "wo"),
        ("爱", "ai"),
        ("你", "ni"),
    ]))
    .with_english(EnglishIndex::from_bytes(resource.as_bytes()).unwrap())
}

fn engine(scheme: &str) -> Engine {
    let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
    config.correction_enabled = false;
    Engine::new(base(), config)
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    keys.bytes().fold(Frame::default(), |_, key| {
        engine.handle(KeyEvent::Char(key))
    })
}

#[test]
fn canonical_merge_preserves_english_prefix_frequency_order() {
    // Literal Zipf ordering deliberately differs from the required lexical input-file order.
    let resource = format!(
        "{}\napplicability\tapplicability\t1000\tmeasured\ttest\tenglish\napplicable\tapplicable\t500\tmeasured\ttest\tenglish\napplication\tapplication\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    for scheme in ["quanpin", "xiaohe"] {
        let base = base().with_english(EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
        let mut engine = Engine::new(
            base,
            EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
        );
        let frame = type_keys(&mut engine, "applic");
        let english: Vec<_> = frame
            .candidates
            .iter()
            .filter(|candidate| candidate.kind == CandidateKind::English)
            .map(|candidate| engine.resolve(&candidate.text))
            .collect();
        assert_eq!(
            english,
            ["application", "applicability", "applicable"],
            "{scheme}"
        );
        assert_eq!(
            engine.handle(KeyEvent::Select(0)).commit.as_deref(),
            Some("application")
        );
    }
}

#[test]
fn single_letter_english_does_not_participate_in_normal_candidates() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "a");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "啊");
    assert!(
        frame
            .candidates
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::English)
    );

    engine.handle(KeyEvent::Escape);
    let frame = type_keys(&mut engine, "l");
    assert!(
        frame
            .candidates
            .iter()
            .all(|candidate| candidate.kind != CandidateKind::English)
    );
    assert!(
        frame
            .candidates
            .iter()
            .any(|candidate| engine.resolve(&candidate.text) == "了")
    );
}

#[test]
fn exact_english_candidate_uses_resource_display_spelling() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "in");
    assert_eq!(frame.candidates[0].kind, CandidateKind::English);
    assert_eq!(engine.resolve(&frame.candidates[0].text), "IN");
    assert_eq!(engine.handle(KeyEvent::Space).commit.as_deref(), Some("IN"));
}

#[test]
fn exact_english_commits_display_spelling_while_raw_stays_lowercase() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "wechat");
    assert_eq!(frame.candidates[0].kind, CandidateKind::English);
    assert_eq!(engine.resolve(&frame.candidates[0].text), "WeChat");
    assert_eq!(frame.candidates[0].key_span as usize, "wechat".len());
    assert_eq!(engine.keys(), b"wechat");
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("WeChat")
    );
}

#[test]
fn prefix_english_commits_display_spelling() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "githu");
    let at = frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "GitHub")
        .expect("prefix English candidate");
    assert_eq!(frame.candidates[at].kind, CandidateKind::English);
    assert_eq!(frame.candidates[at].key_span as usize, "githu".len());
    assert_eq!(engine.keys(), b"githu");
    assert_eq!(
        engine.handle(KeyEvent::Select(at as u32)).commit.as_deref(),
        Some("GitHub")
    );
}

#[test]
fn exact_english_precedes_weak_chinese_and_commits_seen_text() {
    for scheme in ["quanpin", "xiaohe"] {
        for word in ["app", "net", "application", "wall"] {
            for select in [KeyEvent::Space, KeyEvent::Select(0)] {
                let mut engine = engine(scheme);
                let frame = type_keys(&mut engine, word);
                assert_eq!(
                    frame.candidates[0].kind,
                    CandidateKind::English,
                    "{scheme}: {word}"
                );
                assert_eq!(engine.resolve(&frame.candidates[0].text), word);
                assert_eq!(frame.candidates[0].key_span as usize, word.len());
                assert_eq!(engine.handle(select).commit.as_deref(), Some(word));
            }
        }
    }
}

#[test]
fn exact_chinese_word_precedes_english() {
    for (scheme, keys, chinese) in [
        ("quanpin", "an", "安"),
        ("quanpin", "can", "餐"),
        ("quanpin", "women", "我们"),
        ("xiaohe", "hove", "或者"),
        ("xiaohe", "bung", "不能"),
    ] {
        let mut engine = engine(scheme);
        let frame = type_keys(&mut engine, keys);
        assert_eq!(engine.resolve(&frame.candidates[0].text), chinese);
        assert_eq!(frame.candidates[1].kind, CandidateKind::English);
        assert_eq!(
            engine.handle(KeyEvent::Space).commit.as_deref(),
            Some(chinese)
        );
    }
}

#[test]
fn missing_english_filters_mixed_fallbacks_and_raw_remains_selectable() {
    for scheme in ["quanpin", "xiaohe"] {
        let mut engine = Engine::new(
            Base::from_dictionary(user_dictionary(&[("我", "wo")])),
            EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
        );
        let frame = type_keys(&mut engine, "awo");
        assert!(frame.candidates.iter().all(|c| {
            let text = engine.resolve(&c.text);
            !(text.contains('我') && text.chars().any(|c| c.is_ascii_alphabetic()))
        }));
        engine.handle(KeyEvent::Escape);
        let frame = type_keys(&mut engine, "iu");
        assert_eq!(frame.candidates[0].kind, CandidateKind::Raw);
        assert_eq!(
            engine.handle(KeyEvent::Select(0)).commit.as_deref(),
            Some("iu")
        );
    }
}

#[test]
fn english_after_selected_chinese_uses_remaining_raw_keys() {
    for (scheme, keys) in [("quanpin", "woapp"), ("xiaohe", "woapp")] {
        let mut engine = engine(scheme);
        type_keys(&mut engine, keys);
        let all = engine.candidates(0, usize::MAX);
        let at = all
            .iter()
            .position(|c| engine.resolve(&c.text) == "我" && c.key_span == 2)
            .unwrap();
        assert!(engine.handle(KeyEvent::Select(at as u32)).commit.is_none());
        assert_eq!(engine.frame().candidates[0].kind, CandidateKind::English);
        assert_eq!(
            engine.handle(KeyEvent::Space).commit.as_deref(),
            Some("我app")
        );
    }
}

#[test]
fn filtered_paths_with_only_prefixes_keep_full_span_raw_first() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nj");
    assert_eq!(
        (frame.candidates[0].kind, frame.candidates[0].key_span),
        (CandidateKind::Raw, 2)
    );
    assert_eq!(engine.resolve(&frame.candidates[0].text), "nj");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "你" && c.key_span == 1)
    );
    assert_eq!(engine.handle(KeyEvent::Space).commit.as_deref(), Some("nj"));
}

#[test]
fn english_first_preedit_is_raw_instead_of_filtered_sentence_bounds() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "application");
    assert_eq!(frame.candidates[0].kind, CandidateKind::English);
    assert!(frame.preedit.iter().all(|p| p.kind == PreeditKind::Raw));
    assert_eq!(
        frame
            .preedit
            .iter()
            .map(|p| p.text.as_str())
            .collect::<String>(),
        "application"
    );
}

#[test]
fn raw_enter_edit_and_cancel_keep_original_keys() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "app");
    let frame = engine.handle(KeyEvent::Backspace);
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::English)
    );
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("ap"));
    type_keys(&mut engine, "app");
    assert!(engine.handle(KeyEvent::Escape).candidates.is_empty());
    assert!(engine.handle(KeyEvent::Space).commit.is_none());
}
