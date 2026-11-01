#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Commit, CommittedSegment, ConfirmedExpression, JoinedWord, Learner, SegmentSource,
    SyllableSpec, syllable_id,
};
use learning::{FileLearner, LearnerConfig};

fn reading(n: usize) -> Vec<u16> {
    vec![syllable_id("hao").unwrap(); n]
}
fn confirm(text: &str, syllables: Vec<u16>) -> Commit {
    Commit {
        context: None,
        segments: vec![CommittedSegment {
            text: text.into(),
            syllables: syllables.clone(),
            source: SegmentSource::L2Candidate,
            selected: true,
        }],
        joined: Some(JoinedWord {
            text: text.into(),
            syllables: syllables.clone(),
            exists: false,
        }),
        confirmed: Some(ConfirmedExpression {
            text: text.into(),
            syllables,
            sources: vec![SegmentSource::L2Candidate],
        }),
    }
}

#[test]
fn confirmed_expression_roundtrip() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for n in [2, 8, 9, 16, 17] {
        let text = "好".repeat(n);
        learner.on_commit(&confirm(&text, reading(n)));
        let found = learner.personal_expressions(&reading(n));
        assert_eq!(found.len(), usize::from(n <= 16));
        if n <= 16 {
            assert_eq!(found[0].text, text);
            assert_eq!(found[0].uses, 1);
            learner.on_commit(&confirm(&text, reading(n)));
            assert_eq!(learner.personal_expressions(&reading(n))[0].uses, 2);
        }
    }
    learner.persist().unwrap();
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    for n in [2, 8, 9, 16] {
        assert_eq!(
            reopened.personal_expressions(&reading(n)),
            learner.personal_expressions(&reading(n))
        );
        if n <= 8 {
            assert!(
                reopened
                    .user_words()
                    .unwrap()
                    .find(&reading(n), &"好".repeat(n))
                    .is_some()
            );
        }
    }
    assert_eq!(
        std::fs::read_to_string(dir.path().join("words.tsv"))
            .unwrap()
            .lines()
            .count(),
        1
    );
}

#[test]
fn same_text_different_reading_is_preserved() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let other = vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()];
    for key in [reading(2), other.clone()] {
        learner.on_commit(&confirm("好的", key));
    }
    learner.persist().unwrap();
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(
        reopened.personal_expressions(&reading(2))[0].syllables,
        reading(2)
    );
    assert_eq!(reopened.personal_expressions(&other)[0].syllables, other);
}

#[test]
fn expression_statistics_clear_survives_restart() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    learner.on_commit(&confirm("好好", reading(2)));
    learner.persist().unwrap();
    assert!(learner.clear_statistics().unwrap());
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    let record = &reopened.personal_expressions(&reading(2))[0];
    assert_eq!((record.uses, record.last_tick), (0, 0));
    assert_eq!(reopened.weight("好好"), 0.0);
    assert!(!reopened.clear_statistics().unwrap());
    assert!(reopened.clear_personal_expressions().unwrap());
    assert!(reopened.personal_expressions(&reading(2)).is_empty());
    assert!(reopened.user_words().is_none());
    assert!(
        FileLearner::open(dir.path(), LearnerConfig::default())
            .personal_expressions(&reading(2))
            .is_empty()
    );
}

#[test]
fn unknown_expression_version_never_overwrites_source() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("expressions-v1.tsv");
    let original = "# learning v2 tick=4\nfuture data\n";
    std::fs::write(&path, original).unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.load_report().blocked_files.len(), 1);
    learner.on_commit(&confirm("好好", reading(2)));
    assert!(learner.persist().is_err());
    assert!(learner.clear_statistics().is_err());
    assert!(learner.clear_personal_expressions().is_err());
    assert_eq!(std::fs::read_to_string(path).unwrap(), original);
}

#[test]
fn legacy_words_and_derived_words_have_one_display_identity() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("words.tsv"),
        "# learning v1 tick=1\nhao hao\t好好\t1\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("counts.tsv"),
        "# learning v1 tick=1\n好好\t2\t1\n",
    )
    .unwrap();
    let original = std::fs::read(dir.path().join("words.tsv")).unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    learner.on_commit(&confirm("好好", reading(2)));
    let specs: Vec<_> = reading(2).into_iter().map(SyllableSpec::exact).collect();
    let words = learner.user_words().unwrap();
    assert_eq!(words.lookup(&specs).len(), 1);
    learner.clear_personal_expressions().unwrap();
    assert!(
        learner
            .user_words()
            .unwrap()
            .find(&reading(2), "好好")
            .is_some()
    );
    assert_eq!(
        std::fs::read(dir.path().join("words.tsv")).unwrap(),
        original
    );
}

#[test]
fn capacity_and_bucket_return_are_bounded() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for i in 0..4100 {
        let text = format!(
            "好{}{}",
            char::from_u32(0x4e00 + i / 100).unwrap(),
            char::from_u32(0x4e00 + i % 100).unwrap()
        );
        learner.on_commit(&confirm(&text, reading(3)));
    }
    let bucket = learner.personal_expressions(&reading(3));
    assert_eq!(bucket.len(), 4);
    let epoch = learner.user_words_epoch();
    assert!(learner.personal_expressions(&reading(2)).is_empty());
    learner.on_commit(&confirm("好好", reading(2)));
    assert_eq!(learner.personal_expressions(&reading(2))[0].uses, 1);
    assert_ne!(learner.user_words_epoch(), epoch);
    assert!(learner.maintain().unwrap());
    assert_eq!(learner.personal_expressions(&reading(2))[0].uses, 1);
    learner.persist().unwrap();
    let source = std::fs::read_to_string(dir.path().join("expressions-v1.tsv")).unwrap();
    assert!(source.lines().skip(1).count() <= 4096);
    assert!(!source.contains("\t0\t0\n"));
    assert_eq!(
        learner.personal_expressions(&reading(3)),
        FileLearner::open(dir.path(), LearnerConfig::default()).personal_expressions(&reading(3))
    );
}

#[test]
fn confirmed_segments_and_ngrams_are_credited_once() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let mut commit = confirm("好好", reading(2));
    commit.segments = ["好", "好"]
        .into_iter()
        .map(|text| CommittedSegment {
            text: text.into(),
            syllables: reading(1),
            source: SegmentSource::Sentence,
            selected: false,
        })
        .collect();
    learner.on_commit(&commit);
    let epoch = learner.user_words_epoch();
    let id = learner
        .user_words()
        .unwrap()
        .find(&reading(2), "好好")
        .unwrap();
    learner.on_commit(&commit);
    assert_ne!(learner.user_words_epoch(), epoch);
    assert_eq!(learner.user_words().unwrap().text(id), Some("好好"));
    learner.persist().unwrap();
    let counts = std::fs::read_to_string(dir.path().join("counts.tsv")).unwrap();
    assert!(
        counts.lines().any(|line| line.starts_with("好\t")),
        "{counts}"
    );
    assert!(
        !counts.lines().any(|line| line.starts_with("好好\t")),
        "{counts}"
    );
    let ngram = std::fs::read_to_string(dir.path().join("ngram.tsv")).unwrap();
    assert!(ngram.lines().any(|line| line == "<s>\t好\t2"), "{ngram}");
    assert!(ngram.lines().any(|line| line == "好\t好\t2"), "{ngram}");
    assert_eq!(learner.personal_expressions(&reading(2))[0].uses, 2);
}

#[test]
fn capacity_admits_once_replaces_one_and_invalid_confirmation_never_evicts() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for i in 0..4096 {
        let text = format!(
            "好{}{}",
            char::from_u32(0x4e00 + i / 100).unwrap(),
            char::from_u32(0x4e00 + i % 100).unwrap()
        );
        learner.on_commit(&confirm(&text, reading(3)));
    }
    learner.on_commit(&confirm("好的", reading(2)));
    assert_eq!(learner.personal_expressions(&reading(2))[0].text, "好的");
    learner.persist().unwrap();
    let source = std::fs::read_to_string(dir.path().join("expressions-v1.tsv")).unwrap();
    assert_eq!(source.lines().skip(1).count(), 4096);
    assert!(
        !source
            .lines()
            .any(|line| line.starts_with("hao hao hao\t好一一\t"))
    );
    learner.on_commit(&confirm("好的", reading(2)));
    assert_eq!(learner.personal_expressions(&reading(2))[0].uses, 2);
    learner.persist().unwrap();
    let before = std::fs::read_to_string(dir.path().join("expressions-v1.tsv")).unwrap();
    let epoch = learner.user_words_epoch();
    for (text, key) in [
        ("好".repeat(17), reading(17)),
        ("好的好".into(), reading(2)),
        ("好a".into(), reading(2)),
        ("好的".into(), vec![u16::MAX; 2]),
    ] {
        learner.on_commit(&confirm(&text, key));
    }
    assert_eq!(learner.user_words_epoch(), epoch);
    learner.persist().unwrap();
    let after = std::fs::read_to_string(dir.path().join("expressions-v1.tsv")).unwrap();
    assert_eq!(
        before.lines().skip(1).collect::<Vec<_>>(),
        after.lines().skip(1).collect::<Vec<_>>()
    );
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(
        reopened.personal_expressions(&reading(2)),
        learner.personal_expressions(&reading(2))
    );
}

#[test]
fn oversized_source_is_bounded_without_pending_admission_eviction() {
    let dir = tempfile::tempdir().unwrap();
    let mut source = String::from("# learning v1 tick=4\n");
    for i in 0..4100 {
        source.push_str(&format!(
            "hao hao hao\t好{}{}\t1\t4\n",
            char::from_u32(0x4e00 + i / 100).unwrap(),
            char::from_u32(0x4e00 + i % 100).unwrap()
        ));
    }
    std::fs::write(dir.path().join("expressions-v1.tsv"), source).unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.load_report().dropped_entries, 4);
    assert!(!learner.maintain().unwrap());
    learner.persist().unwrap();
    let source = std::fs::read_to_string(dir.path().join("expressions-v1.tsv")).unwrap();
    assert_eq!(source.lines().skip(1).count(), 4096);
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(
        reopened.personal_expressions(&reading(3)),
        learner.personal_expressions(&reading(3))
    );
}
