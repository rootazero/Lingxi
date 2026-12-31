#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Commit, CommittedSegment, ConfirmedExpression, Engine, EngineConfig,
    InputScheme, KeyEvent, Learner, SegmentSource, SyllableSpec, TextRef, UserLexicon, syllable_id,
};
use learning::testkit::current_table;
use learning::{FileLearner, LearnerConfig};

fn key(reading: &str) -> Vec<u16> {
    reading
        .split_whitespace()
        .map(|s| syllable_id(s).unwrap())
        .collect()
}
fn confirm(learner: &mut FileLearner, text: &str, reading: &str) {
    let syllables = key(reading);
    learner.on_commit(&Commit {
        context: None,
        segments: vec![CommittedSegment {
            text: text.into(),
            syllables: syllables.clone(),
            source: SegmentSource::L2Candidate,
            selected: true,
        }],
        joined: None,
        confirmed: Some(ConfirmedExpression {
            text: text.into(),
            syllables,
            sources: vec![SegmentSource::L2Candidate],
        }),
    });
}
fn engine(learner: FileLearner, scheme: &str) -> Engine {
    Engine::new(
        Base::from_dictionary(
            dict::Dictionary::parse_tsv("好\thao\t100\n我\two\t100\n先\txian\t100\n").unwrap(),
        ),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
    .with_learner(Box::new(learner))
}
fn type_keys(engine: &mut Engine, keys: &str) {
    for b in keys.bytes() {
        engine.handle(KeyEvent::Char(b));
    }
}
fn choose_explicitly(engine: &mut Engine, text: &str) {
    let at = engine
        .candidates(0, 1000)
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap();
    engine.handle_with_selection_intent(
        KeyEvent::Select(at as u32),
        engine::SelectionIntent::Explicit,
    );
}
fn choose(engine: &mut Engine, text: &str) -> engine::Frame {
    let at = engine
        .candidates(0, 1000)
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap();
    engine.handle(KeyEvent::Select(at as u32))
}

#[test]
fn personal_expression_head_preserves_l2_pinyin_without_a_lattice_sentence() {
    for (scheme, raw, text, reading) in [
        ("quanpin", "lilin", "砾林", "li lin"),
        ("xiaohe", "lilb", "砾林", "li lin"),
        ("quanpin", "xianxian", "西安西安", "xi an xi an"),
        (
            "quanpin",
            "haohaohaohaohaohaohaohaohao",
            "好好好好好好好好浩",
            "hao hao hao hao hao hao hao hao hao",
        ),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        confirm(&mut learner, text, reading);
        let mut engine = engine(learner, scheme);
        // One confirmation is not a stable first choice; the configured explicit picks are.
        engine.set_selection_threshold(engine::SelectionThreshold::try_from(1).unwrap());
        type_keys(&mut engine, raw);
        choose_explicitly(&mut engine, text);
        engine.reset();
        type_keys(&mut engine, raw);
        let frame = engine.frame();
        assert_eq!(
            engine.resolve(&frame.candidates[0].text),
            text,
            "{scheme} {raw}"
        );
        assert!(matches!(
            frame.candidates[0].kind,
            CandidateKind::PersonalExpression { .. }
        ));
        assert!(
            frame
                .preedit
                .iter()
                .all(|segment| segment.kind == engine::PreeditKind::Pending)
        );
        assert_eq!(
            engine.l2_request_pinyin().as_deref(),
            Some(reading),
            "{scheme} {raw}"
        );
    }
}

#[test]
fn learned_expression_is_selectable_without_ai() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(
        &mut learner,
        "好好好好好好好好浩",
        "hao hao hao hao hao hao hao hao hao",
    );
    let mut engine = engine(learner, "quanpin");
    type_keys(&mut engine, "haohaohaohaohaohaohaohaohao");
    let candidates = engine.candidates(0, 100);
    let candidate = candidates
        .iter()
        .find(|c| engine.resolve(&c.text) == "好好好好好好好好浩")
        .unwrap();
    assert_eq!(engine.resolve(&candidate.text), "好好好好好好好好浩");
    assert!(matches!(
        candidate.kind,
        CandidateKind::PersonalExpression { .. }
    ));
    assert!(matches!(candidate.text, TextRef::Owned(_)));
    let frame = choose(&mut engine, "好好好好好好好好浩");
    assert_eq!(frame.commit.as_deref(), Some("好好好好好好好好浩"));
    assert_eq!(
        frame.confirmed_expression.unwrap().syllables,
        key("hao hao hao hao hao hao hao hao hao")
    );
    assert_eq!(frame.usage.unwrap().usage.commits, 1);
    assert_eq!(engine.learning_statistics().tick, 2);
    engine.persist().unwrap();
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(
        reopened.personal_expressions(&key("hao hao hao hao hao hao hao hao hao"))[0].uses,
        2
    );
}

#[test]
fn personal_expression_preserves_alternate_readings_and_paths() {
    for (scheme, raw, reading) in [
        ("quanpin", "xian", "xi an"),
        ("quanpin", "xi'an", "xi an"),
        ("xiaohe", "xian", "xi an"),
        ("quanpin", "hanghang", "hang hang"),
        ("quanpin", "xingxing", "xing xing"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        for (text, reading) in [
            ("西安", "xi an"),
            ("行行", "hang hang"),
            ("行行", "xing xing"),
        ] {
            confirm(&mut learner, text, reading);
        }
        let mut engine = engine(learner, scheme);
        type_keys(&mut engine, raw);
        if scheme == "quanpin" && raw == "xian" {
            // A complete static word may outrank the learned ambiguous split.
            assert_eq!(engine.resolve(&engine.frame().candidates[0].text), "先");
            assert_eq!(engine.l2_request_pinyin().as_deref(), Some("xian"));
        }
        let text = if reading == "xi an" {
            "西安"
        } else {
            "行行"
        };
        let candidate = engine
            .candidates(0, 1000)
            .into_iter()
            .find(|c| engine.resolve(&c.text) == text)
            .unwrap();
        assert!(
            matches!(candidate.kind, CandidateKind::PersonalExpression { .. }),
            "{scheme} {raw}"
        );
        let frame = choose(&mut engine, text);
        assert_eq!(frame.confirmed_expression.unwrap().syllables, key(reading));
        engine.persist().unwrap();
        let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
        assert_eq!(reopened.personal_expressions(&key(reading))[0].uses, 2);
        let other = if reading == "hang hang" {
            "xing xing"
        } else {
            "hang hang"
        };
        assert_eq!(reopened.personal_expressions(&key(other))[0].uses, 1);
    }
}

#[test]
fn exact_personal_reading_beats_same_text_prefix_and_correction_on_selection() {
    for (preferred, correction) in [(true, false), (false, false), (true, true), (false, true)] {
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        confirm(&mut learner, "还得", "hai dei");
        if preferred {
            let mut seed = engine(learner, "quanpin");
            seed.set_selection_threshold(engine::SelectionThreshold::try_from(1).unwrap());
            type_keys(&mut seed, "haidei");
            choose_explicitly(&mut seed, "还得");
            seed.persist().unwrap();
            learner = FileLearner::open(dir.path(), LearnerConfig::default());
        }
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.correction_enabled = correction;
        let mut e = Engine::new(Base::from_tsv("还得\thai de\t100\n").unwrap(), config)
            .with_learner(Box::new(learner));
        type_keys(&mut e, "haidei");
        let candidates = e.candidates(0, usize::MAX);
        let mut matches = candidates
            .iter()
            .enumerate()
            .filter(|(_, c)| e.resolve(&c.text) == "还得");
        let (index, candidate) = matches.next().unwrap();
        assert!(matches.next().is_none());
        let preference = e.current_selection_preference();
        let frame = e.handle(KeyEvent::Select(index as u32));
        assert_eq!(
            frame.commit.as_deref(),
            Some("还得"),
            "preferred={preferred}, correction={correction}"
        );
        assert!(e.keys().is_empty());
        assert_eq!(
            frame.confirmed_expression.unwrap().syllables,
            key("hai dei")
        );
        assert_eq!(candidate.key_span, 6);
        assert!(matches!(
            candidate.kind,
            CandidateKind::PersonalExpression { .. }
        ));
        if preferred {
            assert_eq!(index, 0);
            assert_eq!(preference.unwrap().target.syllables, key("hai dei"));
        }
    }
}

#[test]
fn short_range_alias_is_owned_personal_candidate() {
    for raw in ["hh", "haoha", "haohao"] {
        let dir = tempfile::tempdir().unwrap();
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        confirm(&mut learner, "好浩", "hao hao");
        let view = learner.user_words().unwrap();
        let id = view.find(&key("hao hao"), "好浩").unwrap();
        assert!(view.is_personal_expression(id));
        assert!(!view.is_personal_expression(u32::MAX));
        let mut engine = engine(learner, "quanpin");
        type_keys(&mut engine, raw);
        let candidates = engine.candidates(0, 1000);
        assert!(
            candidates.iter().all(|candidate| !matches!(candidate.text,
            TextRef::Static { word_id } if engine::lexicon::is_user(word_id))),
            "derived aliases must never retain a public Word identity: {raw}"
        );
        let found = candidates
            .into_iter()
            .filter(|c| engine.resolve(&c.text) == "好浩")
            .collect::<Vec<_>>();
        assert_eq!(found.len(), 1);
        assert!(
            matches!(found[0].kind, CandidateKind::PersonalExpression { .. }),
            "{raw}"
        );
        assert_eq!(
            choose(&mut engine, "好浩")
                .confirmed_expression
                .unwrap()
                .syllables,
            key("hao hao")
        );
    }
}

#[test]
fn legacy_and_static_ownership_are_preserved() {
    let dictionary = dict::Dictionary::parse_tsv("好好\thao hao\t1\n").unwrap();
    let id = UserLexicon::find(&dictionary, &key("hao hao"), "好好").unwrap();
    assert!(!dictionary.is_personal_expression(id));
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        current_table(dir.path(), "words.tsv"),
        "# learning v1 tick=1\nhao hao\t好好\t1\n",
    )
    .unwrap();
    std::fs::write(
        current_table(dir.path(), "counts.tsv"),
        "# learning v1 tick=1\n好好\t2\t1\n",
    )
    .unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "好好", "hao hao");
    let view = learner.user_words().unwrap();
    let id = view.find(&key("hao hao"), "好好").unwrap();
    assert!(!view.is_personal_expression(id));
    let mut engine = engine(learner, "quanpin");
    type_keys(&mut engine, "haohao");
    let found = engine
        .candidates(0, 1000)
        .into_iter()
        .filter(|c| engine.resolve(&c.text) == "好好")
        .collect::<Vec<_>>();
    assert_eq!(found.len(), 1);
    assert!(matches!(found[0].kind, CandidateKind::Word));
}

#[test]
fn personal_expression_selection_rejects_stale_frame() {
    use format::ai_contract::digest;
    use format::commit_contract::{CursorAnchor, DocumentAnchor};
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "行行", "hang hang");
    let mut engine = engine(learner, "quanpin");
    let target = |engine: &mut Engine, document_revision| {
        engine.set_commit_target(
            DocumentAnchor {
                document_id: digest(b"field"),
                document_revision,
                target_prefix_utf8_digest: digest(b""),
                target_suffix_utf8_digest: digest(b""),
            },
            CursorAnchor {
                document_id: digest(b"field"),
                utf16_offset: 0,
                selection_empty: true,
                surrounding_utf8_digest: digest(b""),
            },
        )
    };
    target(&mut engine, 1);
    type_keys(&mut engine, "hanghang");
    let index = engine
        .candidates(0, 1000)
        .iter()
        .position(|c| engine.resolve(&c.text) == "行行")
        .unwrap() as u32;
    let identity = engine.l1_candidate_identity(index).unwrap();
    assert!(identity.l1_base_id.is_none());
    assert!(identity.l2_token_id.is_none());
    let preview = engine.preview_l1_candidate(identity.clone()).unwrap();
    assert_eq!(preview.normalized_reading(), key("hang hang"));
    target(&mut engine, 2);
    assert!(engine.preview_l1_candidate(identity).is_err());
    assert_eq!(engine.learning_statistics().tick, 1);
}

#[test]
fn capped_bucket_and_static_duplicate_keep_source_ownership() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for text in ["好好", "好号", "好浩", "号好", "浩好", "号浩"] {
        confirm(&mut learner, text, "hao hao");
    }
    let mut expected = learner
        .personal_expressions(&key("hao hao"))
        .into_iter()
        .map(|row| row.text)
        .collect::<Vec<_>>();
    assert_eq!(expected.len(), 4);
    // The base sentence retains ownership even when it is among the first four admissions.
    expected.retain(|text| text != "好好");
    expected.sort();
    let mut engine = engine(learner, "quanpin");
    type_keys(&mut engine, "hh");
    let actual = engine
        .candidates(0, 1000)
        .iter()
        .filter(|candidate| matches!(candidate.kind, CandidateKind::PersonalExpression { .. }))
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .collect::<Vec<_>>();
    assert_eq!(actual, expected);

    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "好好", "hao hao");
    let mut engine = Engine::new(
        Base::from_dictionary(
            dict::Dictionary::parse_tsv("好好\thao hao\t100\n好\thao\t100\n").unwrap(),
        ),
        EngineConfig::default(),
    )
    .with_learner(Box::new(learner));
    type_keys(&mut engine, "haohao");
    let actual = engine
        .candidates(0, 1000)
        .into_iter()
        .filter(|candidate| engine.resolve(&candidate.text) == "好好")
        .collect::<Vec<_>>();
    assert_eq!(actual.len(), 1);
    assert_eq!(actual[0].kind, CandidateKind::Word);
    assert!(matches!(actual[0].text, TextRef::Static { .. }));
}

#[test]
fn evicted_alias_uses_current_epoch_and_reading() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "好的", "hao de");
    let old_id = learner
        .user_words()
        .unwrap()
        .find(&key("hao de"), "好的")
        .unwrap();
    let old_epoch = learner.user_words_epoch();
    for i in 0..4096 {
        let text = format!(
            "好{}{}",
            char::from_u32(0x4e00 + i / 100).unwrap(),
            char::from_u32(0x4e00 + i % 100).unwrap()
        );
        confirm(&mut learner, &text, "hao hao hao");
    }
    assert_ne!(learner.user_words_epoch(), old_epoch);
    let view = learner.user_words().unwrap();
    assert!(view.find(&key("hao de"), "好的").is_none());
    if view.is_personal_expression(old_id) {
        assert_ne!(view.key_of(old_id), Some(key("hao de")));
        let current = view.text(old_id).unwrap();
        assert!(
            learner
                .personal_expressions(&view.key_of(old_id).unwrap())
                .iter()
                .any(|row| row.text == current)
        );
    }
}

#[test]
fn derived_provenance_expires_on_clear() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "好好", "hao hao");
    let id = learner
        .user_words()
        .unwrap()
        .lookup(&[SyllableSpec::exact(key("hao")[0]); 2])[0];
    assert!(learner.user_words().unwrap().is_personal_expression(id));
    learner.clear_personal_expressions().unwrap();
    assert!(
        learner
            .user_words()
            .is_none_or(|view| !view.is_personal_expression(id))
    );
}

#[test]
fn selection_preserves_committed_prefix_and_paused_learning() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "好好", "hao hao");
    let mut engine = engine(learner, "quanpin");
    type_keys(&mut engine, "wohaohao");
    assert_eq!(choose(&mut engine, "我").commit, None);
    engine.set_learning(false);
    let frame = choose(&mut engine, "好好");
    assert_eq!(frame.commit.as_deref(), Some("我好好"));
    assert_eq!(engine.learning_statistics().tick, 1);
}

#[test]
fn an_unpreferred_expression_follows_an_abbreviated_base_head() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    confirm(&mut learner, "西安", "xi an");
    let build = || {
        let config = EngineConfig::new(InputScheme::QuanPin);
        Engine::new(Base::from_tsv("西阿南\txi a nan\t100\n").unwrap(), config)
    };
    let mut cold = build();
    type_keys(&mut cold, "xian");
    let base = cold.candidates(0, usize::MAX);
    assert_eq!(base[0].kind, CandidateKind::Word);
    assert_eq!(cold.resolve(&base[0].text), "西阿南");
    let mut e = build().with_learner(Box::new(learner));
    type_keys(&mut e, "xian");
    let mut after = e.candidates(0, usize::MAX);
    assert_eq!(after[0], base[0]);
    assert_eq!(e.resolve(&after[1].text), "西安");
    assert!(matches!(
        after.remove(1).kind,
        CandidateKind::PersonalExpression { .. }
    ));
    assert_eq!(after, base);
}

const HOMOPHONES: &str = "好\thao\t100000\n号\thao\t500\n浩\thao\t10\n豪\thao\t5\n耗\thao\t1\n";

fn with_threshold(dir: &std::path::Path, threshold: u32) -> Engine {
    let mut e = Engine::new(Base::from_tsv(HOMOPHONES).unwrap(), EngineConfig::default())
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    e.set_selection_threshold(engine::SelectionThreshold::try_from(threshold).unwrap());
    e
}

fn texts(e: &Engine) -> Vec<String> {
    e.candidates(0, usize::MAX)
        .iter()
        .map(|c| e.resolve(&c.text).to_owned())
        .collect()
}

#[test]
fn segmented_selection_promotes_only_whole() {
    let whole = "耗好";
    for threshold in [4, 1, 0] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = with_threshold(dir.path(), threshold);
        type_keys(&mut e, "haohao");
        assert!(!texts(&e).contains(&whole.to_owned()));
        choose_explicitly(&mut e, "耗");
        assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some(whole));
        type_keys(&mut e, "haohao");
        let next = texts(&e);
        e.persist().unwrap();
        let mut reopened = with_threshold(dir.path(), 4);
        type_keys(&mut reopened, "haohao");
        assert_eq!(texts(&reopened), next);
        let rows = learning::tsv::read::load(dir.path()).0;
        let part_votes: Vec<_> = rows
            .preferences
            .iter()
            .filter(|r| r.syllables == key("hao"))
            .collect();
        assert!(part_votes.is_empty());
        if threshold == 0 {
            assert_eq!(next[1], whole);
            assert!(rows.preferences.is_empty());
        } else {
            assert_eq!(next[0], whole);
            assert_eq!(rows.preferences.len(), 1);
            assert_eq!(rows.preferences[0].syllables, key("hao hao"));
        }
    }
}

#[test]
fn segmented_existing_sentence_keeps_identity_and_automatic_sentence_only_votes_once() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = with_threshold(dir.path(), 4);
    type_keys(&mut e, "haohao");
    let sentence = e
        .candidates(0, 10)
        .into_iter()
        .find(|c| c.kind == CandidateKind::Sentence && e.resolve(&c.text) != "好好")
        .unwrap();
    let whole = e.resolve(&sentence.text).to_owned();
    choose_explicitly(&mut e, &whole);
    type_keys(&mut e, "haohao");
    assert_eq!(texts(&e)[0], "好好");
    choose_explicitly(&mut e, &whole[..3]);
    assert_eq!(choose(&mut e, &whole[3..]).commit, Some(whole));
    e.persist().unwrap();
    let mut reopened = with_threshold(dir.path(), 4);
    type_keys(&mut reopened, "haohao");
    assert_eq!(reopened.candidates(0, 1)[0], sentence);
    assert!(
        learning::tsv::read::load(dir.path())
            .0
            .expressions
            .is_empty()
    );
}

#[test]
fn restored_or_reset_prefix_never_contributes_to_a_later_commit() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = with_threshold(dir.path(), 4);
    type_keys(&mut e, "haohao");
    choose_explicitly(&mut e, "耗");
    e.reset();
    type_keys(&mut e, "haohao");
    choose_explicitly(&mut e, "耗");
    for _ in 0..4 {
        e.handle(KeyEvent::Backspace);
    }
    choose_explicitly(&mut e, "好");
    e.persist().unwrap();
    let rows = learning::tsv::read::load(dir.path()).0;
    assert!(rows.expressions.is_empty());
    assert_eq!(rows.preferences.len(), 1);
    assert_eq!(rows.preferences[0].text, "好");
    assert_eq!(rows.preferences[0].count, 1);
}

#[test]
fn first_admission_order_reaches_later_pages_and_survives_reuse_and_reload() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let words = ["浩浩", "号号", "豪豪", "耗耗", "豪耗", "浩豪"];
    for word in words {
        confirm(&mut learner, word, "hao hao");
    }
    confirm(&mut learner, "耗耗", "hao hao");
    learner.persist().unwrap();
    let mut e = with_threshold(dir.path(), 4);
    type_keys(&mut e, "haohao");
    for (offset, expected) in words.into_iter().enumerate() {
        let page = e.candidates(offset + 1, 1);
        assert_eq!(e.resolve(&page[0].text), expected);
    }
    assert_eq!(choose(&mut e, "浩豪").commit.as_deref(), Some("浩豪"));
}

#[test]
fn full_table_protects_promotions_and_does_not_refresh_reused_entries() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for text in ["浩浩", "豪耗", "耗耗"] {
        confirm(&mut learner, text, "hao hao");
    }
    for i in 3..4096 {
        let text = (0..12)
            .map(|bit| if i & (1 << bit) != 0 { '好' } else { '号' })
            .collect::<String>();
        confirm(&mut learner, &text, &"hao ".repeat(12));
    }
    confirm(&mut learner, "豪耗", "hao hao");
    learner.persist().unwrap();
    let mut e = with_threshold(dir.path(), 1);
    type_keys(&mut e, "haohao");
    choose_explicitly(&mut e, "浩浩");
    type_keys(&mut e, "haohao");
    choose_explicitly(&mut e, "豪");
    assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some("豪好"));
    e.maintain().unwrap();
    e.persist().unwrap();
    let rows = learning::tsv::read::load(dir.path()).0;
    assert_eq!(rows.expressions.len(), 4096);
    assert_eq!(rows.expressions.first().unwrap().text, "浩浩");
    assert_eq!(rows.expressions.last().unwrap().text, "豪好");
    assert!(!rows.expressions.iter().any(|row| row.text == "豪耗"));
    let mut reopened = with_threshold(dir.path(), 1);
    type_keys(&mut reopened, "haohao");
    assert_eq!(&texts(&reopened)[..2], ["豪好", "浩浩"]);
}

#[test]
fn all_promoted_eviction_only_removes_preferences_without_another_source() {
    for (oldest, retained) in [("浩耗", false), ("好好", true)] {
        let dir = tempfile::tempdir().unwrap();
        let mut expressions = format!("# learning v1 tick=1\nhao hao\t{oldest}\t1\t1\n");
        let mut preferences = format!("# learning v1 tick=1\nhao hao\t{oldest}\tP\t0\t0\t1\t1\n");
        for i in 1..4096 {
            let parts = (0..12)
                .map(|bit| {
                    if i & (1 << bit) != 0 {
                        ("ni", '你')
                    } else {
                        ("hao", '好')
                    }
                })
                .collect::<Vec<_>>();
            let reading = parts.iter().map(|p| p.0).collect::<Vec<_>>().join(" ");
            let text = parts.iter().map(|p| p.1).collect::<String>();
            expressions.push_str(&format!("{reading}\t{text}\t1\t1\n"));
            preferences.push_str(&format!("{reading}\t{text}\tP\t0\t0\t1\t1\n"));
        }
        std::fs::write(dir.path().join("expressions-v1.tsv"), expressions).unwrap();
        std::fs::write(dir.path().join("selection-preferences-v1.tsv"), preferences).unwrap();
        let mut e = with_threshold(dir.path(), 0);
        type_keys(&mut e, "haohao");
        choose_explicitly(&mut e, "耗");
        assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some("耗好"));
        e.persist().unwrap();
        let (rows, report) = learning::tsv::read::load(dir.path());
        assert_eq!(report.skipped_lines, 0);
        assert_eq!(rows.expressions.len(), 4096);
        assert_eq!(rows.expressions.last().unwrap().text, "耗好");
        assert!(!rows.expressions.iter().any(|row| row.text == oldest));
        assert_eq!(rows.preferences.len(), 4095 + usize::from(retained));
        let mut reopened = with_threshold(dir.path(), 4);
        type_keys(&mut reopened, "haohao");
        assert_eq!(
            reopened
                .current_selection_preference()
                .map(|p| p.target.text),
            retained.then(|| oldest.to_string())
        );
    }
}

#[test]
fn undo_then_reselect_only_the_replacement_prefix_is_used() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = with_threshold(dir.path(), 4);
    type_keys(&mut e, "haohao");
    choose_explicitly(&mut e, "耗");
    for _ in 0..4 {
        e.handle(KeyEvent::Backspace);
    }
    type_keys(&mut e, "hao");
    choose_explicitly(&mut e, "豪");
    assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some("豪好"));
    e.persist().unwrap();
    let mut reopened = with_threshold(dir.path(), 4);
    type_keys(&mut reopened, "haohao");
    let next = texts(&reopened);
    assert_eq!(next[0], "豪好");
    assert!(!next.iter().any(|text| text == "耗好"));
}

#[test]
fn admission_order_merges_ambiguous_readings_after_restart() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for (text, reading) in [
        ("西安号", "xi an hao"),
        ("显浩", "xian hao"),
        ("熙安好", "xi an hao"),
    ] {
        confirm(&mut learner, text, reading);
    }
    learner.persist().unwrap();
    let mut e = engine(
        FileLearner::open(dir.path(), LearnerConfig::default()),
        "quanpin",
    );
    type_keys(&mut e, "xianhao");
    assert_eq!(&texts(&e)[1..4], ["西安号", "显浩", "熙安好"]);
    e.reset();
    type_keys(&mut e, "xi'anhao");
    assert!(!texts(&e).iter().any(|text| text == "显浩"));
}
