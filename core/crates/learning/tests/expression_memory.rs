#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Commit, CommittedSegment, ConfirmedExpression, Engine, EngineConfig,
    InputScheme, KeyEvent, Learner, SegmentSource, syllable_id,
};
use learning::{FileLearner, LearnerConfig};

fn type_keys(e: &mut Engine, keys: &str) {
    for b in keys.bytes() {
        e.handle(KeyEvent::Char(b));
    }
}
fn choose(e: &mut Engine, text: &str) {
    let at = e
        .frame()
        .candidates
        .iter()
        .position(|c| e.resolve(&c.text) == text)
        .unwrap();
    assert_eq!(
        e.handle(KeyEvent::Select(at as u32)).commit.as_deref(),
        Some(text)
    );
}
#[test]
fn verified_singletons_join_only_in_memory_until_explicit_selection() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(
        Base::from_tsv("我\two\t100\n爱\tai\t100\n好\thao\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    for (keys, text, id) in [("wo", "我", 1), ("ai", "爱", 2)] {
        type_keys(&mut e, keys);
        choose(&mut e, text);
        e.observe_expression_output(id, 9, id * 10);
    }
    e.persist().unwrap();
    let key = vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()];
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(reopened.personal_expressions(&key).is_empty());
    assert!(reopened.personal_expressions(&key[..1]).is_empty());
    assert!(reopened.personal_expressions(&key[1..]).is_empty());
    type_keys(&mut e, "woai");
    let matches = e
        .frame()
        .candidates
        .into_iter()
        .filter(|c| {
            e.resolve(&c.text) == "我爱"
                && matches!(c.kind, CandidateKind::PersonalExpression { .. })
        })
        .count();
    assert_eq!(matches, 1);
    choose(&mut e, "我爱");
    e.observe_expression_output(3, 9, 30);
    e.observe_expression_output(3, 9, 31);
    e.clear_expression_memory();
    e.reset();
    e.persist().unwrap();
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(reopened.personal_expressions(&key)[0].uses, 1);
    type_keys(&mut e, "woai");
    assert!(
        e.frame()
            .candidates
            .iter()
            .any(|c| e.resolve(&c.text) == "我爱"
                && matches!(c.kind, CandidateKind::PersonalExpression { .. }))
    );
}

#[test]
fn failed_statistics_marker_write_preserves_confirmed_chain_and_pending_output() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(
        Base::from_tsv("我\two\t100\n爱\tai\t100\n好\thao\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    for (keys, text, id) in [("wo", "我", 1), ("ai", "爱", 2)] {
        type_keys(&mut e, keys);
        choose(&mut e, text);
        e.observe_expression_output(id, 9, id * 10);
    }
    type_keys(&mut e, "hao");
    choose(&mut e, "好");
    std::fs::create_dir(dir.path().join("statistics.clear")).unwrap();
    assert!(e.clear_learning_statistics().is_err());
    e.observe_expression_output(3, 9, 30);
    type_keys(&mut e, "woaihao");
    assert!(
        e.frame()
            .candidates
            .iter()
            .any(|c| e.resolve(&c.text) == "我爱好"
                && matches!(c.kind, CandidateKind::PersonalExpression { .. })),
        "failed marker write must preserve both confirmed outputs and pending 好"
    );
}

#[test]
fn successful_statistics_clear_drops_confirmed_chain_and_pending_output() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(
        Base::from_tsv("我\two\t100\n爱\tai\t100\n好\thao\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    for (keys, text, id) in [("wo", "我", 1), ("ai", "爱", 2), ("hao", "好", 3)] {
        type_keys(&mut e, keys);
        choose(&mut e, text);
        if id < 3 {
            e.observe_expression_output(id, 9, id * 10);
        }
    }
    e.clear_learning_statistics().unwrap();
    e.observe_expression_output(3, 9, 30);
    type_keys(&mut e, "woaihao");
    assert!(
        !e.frame()
            .candidates
            .iter()
            .any(|c| e.resolve(&c.text) == "我爱好"
                && matches!(c.kind, CandidateKind::PersonalExpression { .. })),
        "successful statistics clear must discard confirmed spans and pending facts"
    );
}

#[test]
fn durable_and_ephemeral_canonical_bucket_is_deduplicated_and_capped() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let key = vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()];
    for text in ["我爱", "我哎", "窝爱", "窝哎"] {
        learner.on_commit(&Commit {
            segments: vec![CommittedSegment {
                text: text.into(),
                syllables: key.clone(),
                source: SegmentSource::Sentence,
                selected: true,
            }],
            context: None,
            joined: None,
            confirmed: Some(ConfirmedExpression {
                text: text.into(),
                syllables: key.clone(),
                sources: vec![SegmentSource::Sentence],
            }),
        });
    }
    let mut e = Engine::new(
        Base::from_tsv("我\two\t100\n窝\two\t100\n爱\tai\t100\n矮\tai\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner));
    for (keys, text, id) in [
        ("wo", "我", 1),
        ("ai", "爱", 2),
        ("wo", "窝", 3),
        ("ai", "矮", 4),
    ] {
        type_keys(&mut e, keys);
        choose(&mut e, text);
        e.observe_expression_output(id, 9, id * 10);
    }
    type_keys(&mut e, "woai");
    let texts = e
        .frame()
        .candidates
        .into_iter()
        .filter(|c| matches!(c.kind, CandidateKind::PersonalExpression { .. }))
        .map(|c| e.resolve(&c.text).to_string())
        .collect::<Vec<_>>();
    assert_eq!(texts.len(), 4);
    // The current path supplies stronger joint evidence for 我爱; recency breaks ties among
    // the remaining rows rather than discarding that path evidence merely because it is older.
    assert_eq!(
        texts.iter().filter(|t| *t == "我哎").count(),
        0,
        "{texts:?}"
    );
    let mut expected = vec![
        "窝哎".to_string(),
        "窝爱".to_string(),
        "我爱".to_string(),
        "窝矮".to_string(),
    ];
    expected.sort();
    let mut sorted = texts.clone();
    sorted.sort();
    assert_eq!(sorted, expected);
    let mut unique = texts.clone();
    unique.sort();
    unique.dedup();
    assert_eq!(texts.len(), unique.len());
    assert_eq!(
        e.frame()
            .candidates
            .into_iter()
            .filter(|c| matches!(c.kind, CandidateKind::PersonalExpression { .. }))
            .map(|c| e.resolve(&c.text).to_string())
            .collect::<Vec<_>>(),
        texts
    );
}
