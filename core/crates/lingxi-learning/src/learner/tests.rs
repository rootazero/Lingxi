use super::*;
use crate::tsv::{CountRow, Rows};
use lingxi_engine::{CommittedSegment, JoinedWord, SegmentSource, syllable_id};

fn haode() -> Commit {
    let seg = |text: &str| CommittedSegment {
        text: text.into(),
        syllables: vec![syllable_id(if text == "豪" { "hao" } else { "de" }).unwrap()],
        source: SegmentSource::Static(0),
        selected: true,
    };
    Commit {
        segments: vec![seg("豪"), seg("的")],
        context: Some("我".into()),
        joined: Some(JoinedWord {
            text: "豪的".into(),
            syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            exists: false,
        }),
    }
}

#[test]
fn a_missing_directory_starts_empty() {
    let root = tempfile::tempdir().unwrap();
    let learner = FileLearner::open(&root.path().join("none"), LearnerConfig::default());
    assert_eq!(learner.table_sizes(), TableSizes::default());
    assert_eq!(learner.load_report(), &LoadReport::default());
    assert!(learner.user_words().is_none());
    assert_eq!((learner.user_words_epoch(), learner.tick()), (0, 0));
    assert!(!learner.persist_hint());
}

#[test]
fn persist_then_reopen_round_trips() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = FileLearner::open(&dir, config);
    learner.on_commit(&haode());
    learner.on_commit(&haode());
    learner.persist().unwrap();
    let reopened = FileLearner::open(&dir, config);
    assert_eq!(reopened.table_sizes(), learner.table_sizes());
    assert_eq!(reopened.tick(), 2);
    assert_eq!(reopened.load_report(), &LoadReport::default());
    assert_eq!(
        reopened.user_words().unwrap().find(
            &[
                lingxi_engine::syllable_id("hao").unwrap(),
                lingxi_engine::syllable_id("de").unwrap()
            ],
            "豪的",
        ),
        Some(0)
    );
    for text in ["豪", "的", "豪的", "我"] {
        assert_eq!(reopened.weight(text), learner.weight(text), "{text}");
    }
    assert_eq!(
        reopened.personal_log_prob(&["我"], "豪"),
        learner.personal_log_prob(&["我"], "豪")
    );
    assert!(reopened.personal_log_prob(&["我"], "豪").is_some());
}

#[test]
fn loaded_tables_match_before_after_memory_work() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = FileLearner::open(&dir, config);
    learner.on_commit(&haode());
    learner.on_commit(&haode());
    learner.persist().unwrap();

    let streamed = FileLearner::open(&dir, config);
    let (rows, mut expected_report) = crate::tsv::read::load(&dir);
    let (expected, dropped) = Tables::from_rows(rows, &config);
    expected_report.dropped_entries = expected_report.dropped_entries.saturating_add(dropped);
    assert_eq!(streamed.tables.to_rows(), expected.to_rows());
    assert_eq!(streamed.load_report(), &expected_report);
    for text in ["豪", "的", "豪的", "我"] {
        assert_eq!(streamed.weight(text), expected.weight(text, &config));
    }
    assert_eq!(
        streamed.personal_log_prob(&["我"], "豪"),
        expected.personal_log_prob(&["我"], "豪", &config)
    );
}

#[test]
fn streamed_load_keeps_count_tie_eviction_order() {
    let root = tempfile::tempdir().unwrap();
    let rows = Rows {
        tick: 3,
        words: vec![crate::tsv::WordRow {
            syllables: vec![syllable_id("yi").unwrap()],
            text: "乙".into(),
            tick: 1,
        }],
        counts: ["甲", "乙", "丙"]
            .into_iter()
            .map(|text| CountRow {
                text: text.into(),
                heat: 1.0,
                last_tick: 3,
            })
            .collect(),
        ngrams: Vec::new(),
    };
    write_all(root.path(), &render(&rows)).unwrap();
    let config = LearnerConfig {
        max_counts: 2,
        ..LearnerConfig::default()
    };
    let streamed = FileLearner::open(root.path(), config);
    let (expected, _) = Tables::from_rows(rows, &config);
    assert_eq!(streamed.tables.to_rows(), expected.to_rows());
}

#[test]
fn sentence_start_transitions_survive_persist_and_reopen() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = FileLearner::open(&dir, config);
    let at_start = Commit {
        context: None,
        ..haode()
    };
    learner.on_commit(&at_start);
    learner.on_commit(&at_start);
    learner.persist().unwrap();
    let ngram = std::fs::read_to_string(dir.join("ngram.tsv")).unwrap();
    assert!(ngram.lines().any(|line| line == "<s>\t豪\t2"), "{ngram}");
    let reopened = FileLearner::open(&dir, config);
    assert_eq!(reopened.load_report(), &LoadReport::default());
    let start = [lingxi_engine::SENTENCE_START];
    assert!(learner.personal_log_prob(&start, "豪").is_some());
    assert_eq!(
        reopened.personal_log_prob(&start, "豪"),
        learner.personal_log_prob(&start, "豪")
    );
}

#[test]
fn the_hint_counts_commits_and_clears_on_every_persist_even_failed_ones() {
    let root = tempfile::tempdir().unwrap();
    let blocker = root.path().join("file");
    let config = LearnerConfig {
        persist_every_commits: 2,
        ..LearnerConfig::default()
    };
    let mut learner = FileLearner::open(&blocker, config);
    // 加载成功后制造写入故障，避免提前进入 LoadBlocked 分支。
    std::fs::write(&blocker, "x").unwrap();
    learner.on_commit(&haode());
    assert!(!learner.persist_hint());
    learner.on_commit(&haode());
    assert!(learner.persist_hint());
    let err = learner.persist().unwrap_err();
    assert!(matches!(err, LearnError::Persist { .. }));
    assert!(!learner.persist_hint());
    // 内存表照旧，用户文件没被动
    assert_eq!(learner.table_sizes().user_words, 1);
    assert_eq!(std::fs::read_to_string(&blocker).unwrap(), "x");
}

#[test]
fn persist_marks_and_the_rebuild_waits_until_asked() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        heat_half_life: 1.0,
        ..LearnerConfig::default()
    };
    let mut learner = FileLearner::open(root.path(), config);
    learner.on_commit(&haode());
    let empty = Commit {
        segments: Vec::new(),
        context: None,
        joined: None,
    };
    for _ in 0..6 {
        learner.on_commit(&empty);
    }
    learner.persist().unwrap();
    assert!(learner.user_words().is_some(), "persist never rebuilds");
    let epoch = learner.user_words_epoch();
    learner.rebuild_if_pending();
    assert!(learner.user_words().is_none());
    assert_eq!(learner.user_words_epoch(), epoch + 1);
}

#[test]
fn maintain_applies_pending_visibility_without_the_legacy_hook() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        heat_half_life: 1.0,
        ..LearnerConfig::default()
    };
    let mut learner = FileLearner::open(root.path(), config);
    learner.on_commit(&haode());
    for _ in 0..6 {
        learner.on_commit(&Commit {
            segments: Vec::new(),
            context: None,
            joined: None,
        });
    }
    let epoch = learner.user_words_epoch();
    learner.persist().unwrap();
    assert!(learner.user_words().is_some());
    assert_eq!(
        learner.user_words_epoch(),
        epoch,
        "persist cannot merge or hide"
    );
    assert!(learner.maintain().unwrap());
    assert!(learner.user_words().is_none());
    assert_eq!(learner.user_words_epoch(), epoch + 1);
    assert!(!learner.maintain().unwrap());
    assert_eq!(learner.user_words_epoch(), epoch + 1);
    assert_eq!(
        learner.table_sizes().user_words,
        1,
        "hidden word remains in source table"
    );
}

#[test]
fn a_zero_persist_interval_is_clamped_to_one() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        persist_every_commits: 0,
        ..LearnerConfig::default()
    };
    let mut learner = FileLearner::open(root.path(), config);
    assert!(!learner.persist_hint(), "nothing to save right after open");
    learner.on_commit(&haode());
    assert!(learner.persist_hint());
}

#[test]
fn entries_over_capacity_at_load_are_counted_in_the_report() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(
        root.path().join("counts.tsv"),
        "# lingxi-learning v1 tick=1\n甲\t1\t1\n乙\t1\t1\n丙\t1\t1\n",
    )
    .unwrap();
    let config = LearnerConfig {
        max_counts: 1,
        ..LearnerConfig::default()
    };
    let learner = FileLearner::open(root.path(), config);
    assert_eq!(learner.table_sizes().counts, 1);
    assert_eq!(learner.load_report().dropped_entries, 2);
}

/// 一条写前校验必丢的计数（热度 NaN；加载与上屏都进不来，只能直接建表）。
fn with_unwritable_count(learner: &mut FileLearner) {
    let rows = Rows {
        tick: 1,
        counts: vec![CountRow {
            text: "坏".into(),
            heat: f32::NAN,
            last_tick: 1,
        }],
        ..Rows::default()
    };
    learner.tables = Tables::from_rows(rows, &learner.config).0;
}

#[test]
fn write_time_drops_count_only_when_the_write_succeeds() {
    let root = tempfile::tempdir().unwrap();
    let blocker = root.path().join("file");
    let mut failing = FileLearner::open(&blocker, LearnerConfig::default());
    std::fs::write(&blocker, "x").unwrap();
    with_unwritable_count(&mut failing);
    assert!(matches!(failing.persist(), Err(LearnError::Persist { .. })));
    assert_eq!(failing.load_report().dropped_entries, 0);

    let mut learner = FileLearner::open(&root.path().join("ok"), LearnerConfig::default());
    with_unwritable_count(&mut learner);
    learner.persist().unwrap();
    assert_eq!(learner.load_report().dropped_entries, 1);
    learner.persist().unwrap();
    assert_eq!(learner.load_report().dropped_entries, 2, "still in memory");
}

#[test]
fn dead_texts_are_reclaimed_even_when_persist_fails() {
    let root = tempfile::tempdir().unwrap();
    let blocker = root.path().join("file");
    let config = LearnerConfig {
        max_counts: 10,
        ..LearnerConfig::default()
    };
    // 句首先接一个 `Raw` 段打断链：否则每条都记 `<s> → 词i`，这些文本保持活跃，驻留表不臃肿
    let raw = CommittedSegment {
        text: "x".into(),
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: false,
    };
    let bloat = |learner: &mut FileLearner| {
        for i in 0..1500 {
            let seg = CommittedSegment {
                text: format!("词{i}"),
                syllables: Vec::new(),
                source: SegmentSource::Static(0),
                selected: true,
            };
            learner.on_commit(&Commit {
                segments: vec![raw.clone(), seg],
                context: None,
                joined: None,
            });
        }
    };
    let mut failing = FileLearner::open(&blocker, config);
    std::fs::write(&blocker, "x").unwrap();
    bloat(&mut failing);
    assert!(matches!(failing.persist(), Err(LearnError::Persist { .. })));
    assert!(failing.tables.intern_stats().1 < 32);
    assert!(!failing.tables.compact_if_bloated());

    let mut learner = FileLearner::open(&root.path().join("ok"), config);
    bloat(&mut learner);
    learner.persist().unwrap();
    assert!(learner.tables.intern_stats().1 < 32);
    assert!(!learner.tables.compact_if_bloated());
}

#[test]
fn corrupt_files_are_reported_on_open() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("words.tsv"), "garbage\n").unwrap();
    let learner = FileLearner::open(root.path(), LearnerConfig::default());
    assert_eq!(learner.load_report().corrupt_files, ["words.tsv"]);
    assert!(root.path().join("words.tsv.corrupt").exists());
}

fn snapshot(dir: &Path) -> std::collections::BTreeMap<std::ffi::OsString, Vec<u8>> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            assert!(e.file_type().unwrap().is_file());
            (e.file_name(), std::fs::read(e.path()).unwrap())
        })
        .collect()
}

#[test]
fn blocked_persist_never_writes_any_table() {
    use crate::tsv::read::load_with;
    use crate::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE};
    for name in [WORDS_FILE, COUNTS_FILE, NGRAM_FILE] {
        for failed_isolation in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            crate::testkit::write_sample_tables(dir.path());
            std::fs::write(dir.path().join("counts.tsv.tmp"), "temporary sentinel").unwrap();
            std::fs::write(dir.path().join("words.tsv.corrupt"), "backup sentinel").unwrap();
            if failed_isolation {
                std::fs::write(dir.path().join(name), "bad header").unwrap();
            }
            let (rows, report) = load_with(
                dir.path(),
                &mut |p| {
                    if !failed_isolation && p.file_name().unwrap() == name {
                        Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied))
                    } else {
                        std::fs::read(p)
                    }
                },
                &mut |_, _| Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied)),
            );
            let config = LearnerConfig {
                persist_every_commits: 1,
                ..LearnerConfig::default()
            };
            let mut learner = FileLearner::from_loaded(dir.path(), config, rows, report);
            learner.on_commit(&haode());
            assert!(learner.persist_hint());
            let before = snapshot(dir.path());
            let rows = learner.tables.to_rows();
            let tick = learner.tick();
            let epoch = learner.user_words_epoch();
            let report = learner.load_report().clone();
            for _ in 0..2 {
                let err = learner.persist().unwrap_err();
                assert!(err.to_string().contains(name));
                assert!(matches!(err, LearnError::LoadBlocked { files } if files == [name]));
                assert_eq!(snapshot(dir.path()), before);
                assert_eq!(learner.tables.to_rows(), rows);
                assert_eq!(learner.tick(), tick);
                assert_eq!(learner.user_words_epoch(), epoch);
                assert_eq!(learner.load_report(), &report);
                assert!(!learner.persist_hint());
            }
        }
    }
}

#[test]
fn permission_recovery_requires_a_new_learner() {
    let dir = tempfile::tempdir().unwrap();
    crate::testkit::write_sample_tables(dir.path());
    let (rows, report) = crate::tsv::read::load_with(
        dir.path(),
        &mut |p| {
            if p.file_name().unwrap() == "counts.tsv" {
                Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied))
            } else {
                std::fs::read(p)
            }
        },
        &mut |_, _| panic!("not corrupt"),
    );
    let mut old = FileLearner::from_loaded(dir.path(), LearnerConfig::default(), rows, report);
    old.on_commit(&haode());
    let before = snapshot(dir.path());
    assert!(old.persist().is_err());
    assert_eq!(snapshot(dir.path()), before);
    let mut fresh = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(fresh.load_report().blocked_files.is_empty());
    assert!(fresh.weight("好哒") > 0.0);
    assert_eq!(fresh.weight("豪的"), 0.0);
    fresh.persist().unwrap();
    assert!(old.persist().is_err());
}

#[test]
fn missing_or_safely_quarantined_tables_can_be_saved() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("new");
    let mut missing = FileLearner::open(&dir, LearnerConfig::default());
    missing.on_commit(&haode());
    missing.persist().unwrap();
    std::fs::write(dir.join("counts.tsv"), [0xff]).unwrap();
    let mut bad = FileLearner::open(&dir, LearnerConfig::default());
    assert_eq!(bad.load_report().corrupt_files, ["counts.tsv"]);
    assert!(bad.load_report().blocked_files.is_empty());
    bad.persist().unwrap();
    assert_eq!(
        std::fs::read(dir.join("counts.tsv.corrupt")).unwrap(),
        [0xff]
    );
    std::fs::write(
        dir.join("counts.tsv"),
        "# lingxi-learning v1 tick=1\nbad row\n",
    )
    .unwrap();
    let mut lines = FileLearner::open(&dir, LearnerConfig::default());
    assert_eq!(lines.load_report().skipped_lines, 1);
    assert!(lines.load_report().blocked_files.is_empty());
    lines.persist().unwrap();
}
