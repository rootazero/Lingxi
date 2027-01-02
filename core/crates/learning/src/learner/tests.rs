use super::*;
use crate::testkit::{current_table, read_table};
use crate::tsv::{CountRow, Rows, WORDS_FILE};
use engine::{
    ActiveSelection, CommittedSegment, ConfirmedExpression, JoinedWord, SegmentSource,
    SelectionContext, SelectionPreference, SelectionTarget, SelectionThreshold, syllable_id,
};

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
        confirmed: None,
        joined: Some(JoinedWord {
            text: "豪的".into(),
            syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            exists: false,
        }),
    }
}

fn single_commit(text: &str, selected: bool) -> Commit {
    Commit {
        segments: vec![CommittedSegment {
            text: text.into(),
            syllables: vec![syllable_id("hao").unwrap()],
            source: if selected {
                SegmentSource::Static(0)
            } else {
                SegmentSource::Sentence
            },
            selected,
        }],
        context: None,
        confirmed: None,
        joined: None,
    }
}

#[test]
fn passive_same_canonical_commit_keeps_preference_after_day_thirty() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    let reading = vec![syllable_id("hao").unwrap()];
    let target = SelectionTarget {
        syllables: reading.clone(),
        text: "豪".into(),
    };
    let commit = Commit {
        segments: vec![CommittedSegment {
            text: "豪".into(),
            syllables: reading.clone(),
            source: SegmentSource::Sentence,
            selected: false,
        }],
        context: None,
        confirmed: None,
        joined: None,
    };
    learner.on_commit(&commit);
    learner.on_active_selections(&[ActiveSelection {
        target,
        context: SelectionContext {
            readings: vec![reading.clone()],
            winner: None,
            round_tick: 0,
        },
        threshold: SelectionThreshold::try_from(1).unwrap(),
    }]);
    engine::Learner::set_day(&mut learner, 0);
    engine::Learner::set_day(&mut learner, 30);
    assert!(
        !learner
            .selection_preferences(std::slice::from_ref(&reading))
            .is_empty()
    );

    learner.on_commit(&commit);
    assert_eq!(
        learner.selection_preferences(&[reading])[0].target.text,
        "豪"
    );
}

#[test]
fn passive_same_canonical_commit_does_not_refresh_eviction_tick() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    let reading = vec![syllable_id("hao").unwrap()];
    let commit = Commit {
        segments: vec![CommittedSegment {
            text: "豪".into(),
            syllables: reading.clone(),
            source: SegmentSource::Sentence,
            selected: false,
        }],
        context: None,
        confirmed: None,
        joined: None,
    };
    learner.on_commit(&commit);
    learner.on_active_selections(&[ActiveSelection {
        target: SelectionTarget {
            syllables: reading.clone(),
            text: "豪".into(),
        },
        context: SelectionContext {
            readings: vec![reading.clone()],
            winner: None,
            round_tick: 0,
        },
        threshold: SelectionThreshold::try_from(1).unwrap(),
    }]);
    engine::Learner::set_day(&mut learner, 0);
    engine::Learner::set_day(&mut learner, 29);
    let before = learner.tables.to_rows().preferences;
    learner.on_commit(&commit);
    assert_eq!(before, learner.tables.to_rows().preferences);
    engine::Learner::set_day(&mut learner, 58);
    assert_eq!(
        learner
            .selection_preferences(std::slice::from_ref(&reading))
            .len(),
        1
    );
    engine::Learner::set_day(&mut learner, 59);
    assert_eq!(
        learner.selection_preferences(&[reading])[0].target.text,
        "豪"
    );
}

#[test]
fn confirmed_aggregate_does_not_refresh_eviction_tick() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    let reading = [syllable_id("hao").unwrap(), syllable_id("de").unwrap()];
    let target = SelectionTarget {
        syllables: reading.to_vec(),
        text: "豪的".into(),
    };
    learner.on_active_selections(&[ActiveSelection {
        target,
        context: SelectionContext {
            readings: vec![reading.to_vec()],
            winner: None,
            round_tick: 0,
        },
        threshold: SelectionThreshold::try_from(1).unwrap(),
    }]);
    engine::Learner::set_day(&mut learner, 0);
    engine::Learner::set_day(&mut learner, 29);
    let before = learner.tables.to_rows().preferences;
    learner.on_commit(&Commit {
        segments: Vec::new(),
        context: None,
        confirmed: Some(ConfirmedExpression {
            text: "豪的".into(),
            syllables: reading.to_vec(),
            sources: Vec::new(),
        }),
        joined: None,
    });
    assert_eq!(before, learner.tables.to_rows().preferences);
    engine::Learner::set_day(&mut learner, 58);
    assert_eq!(learner.selection_preferences(&[reading.to_vec()]).len(), 1);
    engine::Learner::set_day(&mut learner, 59);
    assert!(
        !learner
            .selection_preferences(&[reading.to_vec()])
            .is_empty()
    );
}
#[test]
fn challenger_vote_does_not_replace_incumbent_after_thirty_days() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    let reading = vec![syllable_id("hao").unwrap()];
    let incumbent = SelectionTarget {
        syllables: reading.clone(),
        text: "豪".into(),
    };
    learner.on_active_selections(&[ActiveSelection {
        target: incumbent.clone(),
        context: SelectionContext {
            readings: vec![reading.clone()],
            winner: None,
            round_tick: 0,
        },
        threshold: SelectionThreshold::try_from(1).unwrap(),
    }]);
    engine::Learner::set_day(&mut learner, 0);
    engine::Learner::set_day(&mut learner, 29);
    learner.on_active_selections(&[ActiveSelection {
        target: SelectionTarget {
            syllables: reading.clone(),
            text: "好".into(),
        },
        context: SelectionContext {
            readings: vec![reading.clone()],
            winner: Some(SelectionPreference {
                target: incumbent,
                established_tick: 1,
            }),
            round_tick: 1,
        },
        threshold: SelectionThreshold::try_from(2).unwrap(),
    }]);
    engine::Learner::set_day(&mut learner, 30);
    assert_eq!(
        learner.selection_preferences(&[reading])[0].target.text,
        "豪"
    );
}

#[test]
fn file_learner_uses_injected_days_and_preserves_tick() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        heat_half_life: 10.0,
        ..LearnerConfig::default()
    };
    let mut learner = FileLearner::open(root.path(), config);
    learner.on_commit(&single_commit("甲", true));
    for _ in 0..9 {
        learner.on_commit(&single_commit("乙", false));
    }
    engine::Learner::set_day(&mut learner, 0);
    let migrated = (1.0 + 2.0 * 2.0_f32.powf(-9.0 / 10.0)).ln();
    assert!((learner.weight("甲") - migrated).abs() < 1e-6);
    let tick = learner.tick();
    for _ in 0..200 {
        learner.on_commit(&single_commit("乙", false));
    }
    assert!((learner.weight("甲") - migrated).abs() < 1e-6);
    engine::Learner::set_day(&mut learner, 30);
    let half = (1.0 + 2.0 * 2.0_f32.powf(-9.0 / 10.0) * 0.5).ln();
    assert!((learner.weight("甲") - half).abs() < 1e-6);
    assert_eq!(learner.tick(), tick + 200);
    engine::Learner::set_day(&mut learner, 0);
    assert!((learner.weight("甲") - half).abs() < 1e-6);
}

#[test]
fn file_learner_clear_removes_dated_statistics_and_keeps_user_words() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    learner.on_commit(&haode());
    engine::Learner::set_day(&mut learner, 0);
    assert!(learner.clear_statistics().unwrap());
    assert_eq!(learner.table_sizes().counts, 0);
    assert_eq!(learner.weight("豪"), 0.0);
    assert_eq!(learner.tick(), 1);
    assert!(learner.user_words().is_some());
    assert!(!learner.clear_statistics().unwrap());
}
#[test]
fn versioned_generation_round_trips_fractional_dated_mass_without_second_decay() {
    let root = tempfile::tempdir().unwrap();
    let rows = Rows {
        tick: 9,
        day: Some(30),
        dated_counts: vec![crate::tsv::DatedCountRow {
            text: "豪".into(),
            mass: 1.5,
            day: Some(0),
            last_tick: 9,
        }],
        ..Rows::default()
    };
    crate::tsv::generation::persist(root.path(), &rows).unwrap();
    let mut loaded = Vec::new();
    let report = crate::tsv::generation::load_into(root.path(), |row| {
        if let crate::tsv::generation::LoadRow::DatedCount(row) = row {
            loaded.push(row);
        }
        true
    });
    assert!(report.blocked_files.is_empty());
    assert_eq!(loaded[0].mass, 1.5);
    assert_eq!(loaded[0].day, Some(0));
}

#[test]
fn invalid_current_generation_manifest_blocks_v1_fallback() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(
        root.path().join(crate::tsv::generation::CURRENT_MANIFEST),
        "truncated",
    )
    .unwrap();
    let report = crate::tsv::generation::load_into(root.path(), |_| true);
    assert!(!report.blocked_files.is_empty());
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
                engine::syllable_id("hao").unwrap(),
                engine::syllable_id("de").unwrap()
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
        preferences: Vec::new(),
        expressions: Vec::new(),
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
        ..Rows::default()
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
    let ngram = read_table(dir.as_ref(), "ngram.tsv");
    assert!(ngram.lines().any(|line| line == "<s>\t豪\t2"), "{ngram}");
    let reopened = FileLearner::open(&dir, config);
    assert_eq!(reopened.load_report(), &LoadReport::default());
    let start = [engine::SENTENCE_START];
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
        confirmed: None,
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
            confirmed: None,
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
        current_table(root.path(), "counts.tsv"),
        "# learning v1 tick=1\n甲\t1\t1\n乙\t1\t1\n丙\t1\t1\n",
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
fn with_unwritable_count(learner: &mut FileLearner) -> u32 {
    let rows = Rows {
        tick: 1,
        counts: vec![CountRow {
            text: "坏".into(),
            heat: f32::NAN,
            last_tick: 1,
        }],
        ..Rows::default()
    };
    let (tables, dropped) = Tables::from_rows(rows, &learner.config);
    learner.tables = tables;
    dropped
}

#[test]
fn invalid_count_mass_is_rejected_before_persist() {
    let root = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(root.path(), LearnerConfig::default());
    assert_eq!(with_unwritable_count(&mut learner), 1);
    learner.persist().unwrap();
    assert_eq!(learner.load_report().dropped_entries, 0);
    assert_eq!(learner.table_sizes().counts, 0);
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
                confirmed: None,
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
    std::fs::write(current_table(root.path(), "words.tsv"), "garbage\n").unwrap();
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
            std::fs::write(
                dir.path().join("learning-current.tmp"),
                "temporary sentinel",
            )
            .unwrap();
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
    let dir = root.path().join("corrupt");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(current_table(dir.as_ref(), "counts.tsv"), [0xff]).unwrap();
    let mut bad = FileLearner::open(&dir, LearnerConfig::default());
    assert_eq!(bad.load_report().corrupt_files, ["counts.tsv"]);
    assert!(bad.load_report().blocked_files.is_empty());
    bad.persist().unwrap();
    assert_eq!(
        std::fs::read(dir.join("counts.tsv.corrupt")).unwrap(),
        [0xff]
    );
    let dir = root.path().join("lines");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(
        current_table(dir.as_ref(), "counts.tsv"),
        "# learning v1 tick=1\nbad row\n",
    )
    .unwrap();
    let mut lines = FileLearner::open(&dir, LearnerConfig::default());
    assert_eq!(lines.load_report().skipped_lines, 1);
    assert!(lines.load_report().blocked_files.is_empty());
    lines.persist().unwrap();
}

// ---- clear_statistics ----

/// 学习目录的同级「词库 / 模型 / 配置」：清统计不许碰它们。
fn sibling_assets(root: &Path) -> Vec<(&'static str, Vec<u8>)> {
    ["base.tsv", "model.bin", "config.json"]
        .into_iter()
        .map(|name| {
            let bytes = format!("{name} payload").into_bytes();
            std::fs::write(root.join(name), &bytes).unwrap();
            (name, bytes)
        })
        .collect()
}

/// 两次 `haode` 上屏后落盘：counts = 豪/的/豪的 各 4，ngram = 3 行，tick = 2。
fn learner_with_statistics(dir: &Path) -> FileLearner {
    let mut learner = FileLearner::open(dir, LearnerConfig::default());
    learner.on_commit(&haode());
    learner.on_commit(&haode());
    learner.persist().unwrap();
    learner
}

const COUNTED_TEXTS: [&str; 3] = ["的", "豪", "豪的"];

#[test]
fn clear_statistics_keeps_user_words_on_disk_and_in_memory() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let assets = sibling_assets(root.path());
    let mut learner = learner_with_statistics(&dir);
    let tick = learner.tick();
    let sizes = learner.table_sizes();
    let epoch = learner.user_words_epoch();
    let words_before = read_table(dir.as_ref(), WORDS_FILE).into_bytes();
    let word_rows = learner.tables.to_rows().words;
    assert!(sizes.counts > 0 && sizes.ngrams > 0, "{sizes:?}");
    assert_eq!(sizes.user_words, 1);

    assert!(learner.clear_statistics().unwrap());

    assert_eq!(
        learner.table_sizes(),
        TableSizes {
            user_words: sizes.user_words,
            counts: 0,
            ngrams: 0,
        }
    );
    assert_eq!(
        learner.tick(),
        tick,
        "tick 不回退，保留词条的建词 tick 年龄才不失真"
    );
    assert_eq!(learner.user_words_epoch(), epoch + 1, "热度视图要失效");
    for text in COUNTED_TEXTS {
        assert_eq!(learner.weight(text), 0.0, "{text}");
    }
    assert!(learner.personal_log_prob(&["我"], "豪").is_none());
    assert_eq!(
        learner.tables.to_rows().words,
        word_rows,
        "词条、读音、建词 tick 原样"
    );
    assert_eq!(
        read_table(dir.as_ref(), WORDS_FILE).into_bytes(),
        words_before
    );
    let empty = format!("# learning v1 tick={tick}\n");
    assert_eq!(read_table(dir.as_ref(), COUNTS_FILE), empty);
    assert_eq!(read_table(dir.as_ref(), NGRAM_FILE), empty);
    assert!(!dir.join(STATISTICS_CLEAR_FILE).exists(), "收尾后标记删除");
    for (name, bytes) in &assets {
        assert_eq!(
            &std::fs::read(root.path().join(name)).unwrap(),
            bytes,
            "{name}"
        );
    }

    assert!(!learner.clear_statistics().unwrap(), "重复调用幂等");
    assert_eq!(
        learner.user_words_epoch(),
        epoch + 1,
        "没统计可清时不动 epoch"
    );
    assert_eq!(learner.tick(), tick);
    assert!(!dir.join(STATISTICS_CLEAR_FILE).exists());
}

#[test]
fn cleared_statistics_stay_empty_after_reopen() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = FileLearner::open(&dir, config);
    learner.on_commit(&haode());
    learner.on_commit(&haode());
    learner.persist().unwrap();
    let tick = learner.tick();
    let user_words = learner.table_sizes().user_words;
    let word_rows = learner.tables.to_rows().words;
    assert!(learner.clear_statistics().unwrap());

    let reopened = FileLearner::open(&dir, config);
    assert_eq!(
        reopened.table_sizes(),
        TableSizes {
            user_words,
            counts: 0,
            ngrams: 0,
        }
    );
    assert_eq!(reopened.tick(), tick);
    assert_eq!(
        reopened.load_report(),
        &LoadReport::default(),
        "标记已收尾，不是加载异常"
    );
    assert_eq!(
        reopened.tables.to_rows().words,
        word_rows,
        "词条与建词 tick 保留"
    );
    for text in COUNTED_TEXTS {
        assert_eq!(reopened.weight(text), 0.0, "{text}");
    }
    assert!(reopened.personal_log_prob(&["我"], "豪").is_none());
}

#[test]
fn learning_after_a_clear_restarts_from_empty_statistics() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = learner_with_statistics(&dir);
    assert!(learner.clear_statistics().unwrap());
    learner.on_commit(&haode());
    learner.persist().unwrap();
    let tick = learner.tick();
    assert_eq!(tick, 3, "tick 接着走，不归零");

    let counts = read_table(dir.as_ref(), COUNTS_FILE);
    let mut lines: Vec<&str> = counts.lines().skip(1).collect();
    lines.sort_unstable();
    assert_eq!(
        lines,
        ["的\t2\t3", "豪\t2\t3", "豪的\t2\t3"],
        "只算清空后的这一次上屏"
    );
    let ngrams = read_table(dir.as_ref(), NGRAM_FILE);
    assert!(ngrams.contains("我\t豪\t1"), "{ngrams}");
    assert!(ngrams.contains("豪\t的\t1"), "{ngrams}");
    assert!(
        ngrams.lines().skip(1).all(|line| !line.ends_with("\t2")),
        "旧统计没被复活：{ngrams}"
    );
    let reopened = FileLearner::open(&dir, config);
    assert_eq!(reopened.tick(), tick);
    assert!(reopened.weight("豪") > 0.0, "新统计照常生效");
    assert!(
        reopened.personal_log_prob(&["我"], "豪").is_some(),
        "清空后重新学到的 n-gram 照常生效"
    );
    assert!(
        reopened.personal_log_prob(&["的"], "我").is_none(),
        "没学过的前文仍没有个人分布"
    );
    assert_eq!(reopened.table_sizes().user_words, 1, "用户词条仍是那一份");
}

#[test]
fn an_interrupted_clear_reads_as_empty_and_heals_on_the_next_persist() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let learner = learner_with_statistics(&dir);
    let tick = learner.tick();
    let words_before = read_table(dir.as_ref(), WORDS_FILE).into_bytes();
    assert!(read_table(dir.as_ref(), NGRAM_FILE).lines().count() > 1);
    // 模拟清理中途断电：标记已落盘，下一代只写了 counts.tsv，尚未发布。
    std::fs::write(
        dir.join(STATISTICS_CLEAR_FILE),
        statistics_clear_marker(tick),
    )
    .unwrap();
    let staging = dir.join(".learning-staging-2");
    std::fs::create_dir(&staging).unwrap();
    std::fs::write(staging.join(COUNTS_FILE), header(tick)).unwrap();

    let mut reopened = FileLearner::open(&dir, config);
    assert!(reopened.load_report().statistics_clear_pending);
    assert_eq!(
        reopened.table_sizes(),
        TableSizes {
            user_words: 1,
            counts: 0,
            ngrams: 0,
        }
    );
    assert!(
        reopened.personal_log_prob(&["我"], "豪").is_none(),
        "旧 ngram.tsv 必须被忽略"
    );
    assert_eq!(
        read_table(dir.as_ref(), WORDS_FILE).into_bytes(),
        words_before
    );

    reopened.persist().unwrap();
    assert!(!dir.join(STATISTICS_CLEAR_FILE).exists());
    assert_eq!(
        read_table(dir.as_ref(), NGRAM_FILE),
        format!("# learning v1 tick={tick}\n")
    );
    let healed = FileLearner::open(&dir, config);
    assert_eq!(
        healed.table_sizes(),
        TableSizes {
            user_words: 1,
            counts: 0,
            ngrams: 0,
        }
    );
    assert_eq!(healed.load_report(), &LoadReport::default());
}

#[test]
fn a_failed_clear_leaves_a_marker_so_readers_never_see_half_cleared_statistics() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut learner = learner_with_statistics(&dir);
    let tick = learner.tick();
    let user_words = learner.table_sizes().user_words;
    // 已发布的表保持完整，只让 manifest 的最终发布失败。
    std::fs::create_dir_all(dir.join("learning-current.tmp").join("inner")).unwrap();

    let err = learner.clear_statistics().unwrap_err();
    assert!(matches!(err, LearnError::Persist { .. }), "{err}");
    assert!(err.to_string().contains("learning-current"), "{err}");
    assert!(dir.join(STATISTICS_CLEAR_FILE).exists(), "标记必须留下");
    assert_eq!(
        learner.table_sizes().counts,
        0,
        "内存已清，不会把旧统计写回"
    );

    // 读取方一致：统计读成空，词条还在
    let reopened = FileLearner::open(&dir, config);
    assert_eq!(
        reopened.table_sizes(),
        TableSizes {
            user_words,
            counts: 0,
            ngrams: 0,
        }
    );
    assert_eq!(read_table(dir.as_ref(), WORDS_FILE).lines().count(), 2);

    // 故障修好后一次调用收尾
    std::fs::remove_dir_all(dir.join("learning-current.tmp")).unwrap();
    assert!(!learner.clear_statistics().unwrap(), "内存里已经没有统计");
    assert!(!dir.join(STATISTICS_CLEAR_FILE).exists());
    assert_eq!(
        read_table(dir.as_ref(), COUNTS_FILE),
        format!("# learning v1 tick={tick}\n")
    );
}

#[test]
fn clear_is_refused_when_a_table_could_not_be_loaded() {
    let dir = tempfile::tempdir().unwrap();
    crate::testkit::write_sample_tables(dir.path());
    std::fs::write(
        current_table(dir.path(), COUNTS_FILE),
        "# learning v2 tick=99\n未来\n",
    )
    .unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.load_report().blocked_files.len(), 1);
    let before = snapshot(dir.path());
    match learner.clear_statistics().unwrap_err() {
        LearnError::LoadBlocked { files } => assert_eq!(files, [COUNTS_FILE]),
        other => panic!("{other}"),
    }
    assert_eq!(snapshot(dir.path()), before, "没有写标记也没有动任何表");
}

#[test]
fn clearing_an_empty_learner_writes_nothing() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let mut learner = FileLearner::open(&dir, LearnerConfig::default());
    assert!(!learner.clear_statistics().unwrap());
    assert!(!dir.exists(), "没统计可清就不建目录、不写标记");
}
