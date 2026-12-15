//! Saving and reopening must preserve calendar evidence, including a valid UTC day zero.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, Dictionary, Engine, EngineConfig, InputScheme, KeyEvent, Learner, SelectionIntent,
    syllable_id,
};
use learning::testkit::current_table;
use learning::{FileLearner, LearnerConfig};
use std::path::Path;

fn committed(dir: &Path, day: Option<u32>) {
    let base =
        Base::from_dictionary(Dictionary::parse_tsv("好\thao\t1000\n号\thao\t100\n").unwrap());
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin)).with_learner(
        Box::new(FileLearner::open(
            dir,
            LearnerConfig {
                explicit_selection_weight: 1.0,
                ..LearnerConfig::default()
            },
        )),
    );
    engine.set_selection_threshold(engine::SelectionThreshold::try_from(1).unwrap());
    if let Some(day) = day {
        engine.set_learning_day(day);
    }
    for key in b"hao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let index = engine
        .frame()
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "号")
        .unwrap();
    engine.handle_with_selection_intent(KeyEvent::Select(index as u32), SelectionIntent::Explicit);
    engine.persist().unwrap();
}

#[test]
fn unchanged_persistence_reuses_the_publication_but_new_dates_publish() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    learner.set_day(0);
    learner.persist().unwrap();
    let published = std::fs::read(dir.path().join("learning-current")).unwrap();
    for _ in 0..4 {
        learner.set_day(0);
        learner.persist().unwrap();
        learner.maintain().unwrap();
    }
    assert_eq!(
        std::fs::read(dir.path().join("learning-current")).unwrap(),
        published
    );
    learner.set_day(30);
    learner.persist().unwrap();
    assert_ne!(
        std::fs::read(dir.path().join("learning-current")).unwrap(),
        published
    );
    assert_eq!(learning::tsv::read::load(dir.path()).0.day, Some(30));
}

#[test]
fn active_selection_without_an_ordinary_commit_is_persisted() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    learner.persist().unwrap();
    let published = std::fs::read(dir.path().join("learning-current")).unwrap();
    let reading = vec![syllable_id("hao").unwrap()];
    learner.on_active_selections(&[engine::ActiveSelection {
        target: engine::SelectionTarget {
            syllables: reading.clone(),
            text: "号".into(),
        },
        context: engine::SelectionContext {
            readings: vec![reading.clone()],
            winner: None,
            round_tick: 0,
        },
        threshold: engine::SelectionThreshold::try_from(1).unwrap(),
    }]);
    learner.persist().unwrap();
    assert_ne!(
        std::fs::read(dir.path().join("learning-current")).unwrap(),
        published
    );
    let restored = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(
        restored.selection_preferences(&[reading])[0].target.text,
        "号"
    );
}

#[test]
fn successful_publication_keeps_two_generations_and_legacy_files() {
    let dir = tempfile::tempdir().unwrap();
    learning::testkit::write_sample_tables(dir.path());
    let legacy = std::fs::read(dir.path().join("words.tsv")).unwrap();
    for _ in 0..4 {
        committed(dir.path(), Some(0));
    }
    let generations = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with("learning-generation-"))
        .collect::<Vec<_>>();
    assert_eq!(generations.len(), 2, "{generations:?}");
    assert!(
        generations
            .iter()
            .any(|name| name == "learning-generation-3")
    );
    assert!(
        generations
            .iter()
            .any(|name| name == "learning-generation-4")
    );
    assert_eq!(std::fs::read(dir.path().join("words.tsv")).unwrap(), legacy);
    assert!(FileLearner::open(dir.path(), LearnerConfig::default()).weight("号") > 0.0);
}

#[test]
fn restart_preserves_day_zero_and_thirty_day_heat() {
    let dir = tempfile::tempdir().unwrap();
    committed(dir.path(), Some(0));
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    reopened.set_day(30);
    assert!((reopened.weight("号").exp_m1() - 0.5).abs() < 0.00001);
    assert!(dir.path().join("learning-current").is_file());
}

#[test]
fn restart_does_not_rebaseline_an_expired_preference() {
    let dir = tempfile::tempdir().unwrap();
    committed(dir.path(), Some(100));
    let reading = vec![syllable_id("hao").unwrap()];
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    reopened.set_day(129);
    assert_eq!(
        reopened
            .selection_preferences(std::slice::from_ref(&reading))
            .len(),
        1
    );
    reopened.set_day(130);
    assert!(reopened.selection_preferences(&[reading]).is_empty());
}

#[test]
fn unknown_day_survives_restart_until_first_host_date() {
    let dir = tempfile::tempdir().unwrap();
    committed(dir.path(), None);
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    reopened.set_day(1000);
    assert!((reopened.weight("号").exp_m1() - 1.0).abs() < 0.00001);
    reopened.set_day(1030);
    assert!((reopened.weight("号").exp_m1() - 0.5).abs() < 0.00001);
}

#[test]
fn failed_manifest_publish_preserves_the_previous_generation_and_retry_skips_orphans() {
    let dir = tempfile::tempdir().unwrap();
    committed(dir.path(), Some(0));
    let manifest = dir.path().join("learning-current");
    let before = std::fs::read(&manifest).unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    learner.set_day(30);
    let blocker = dir.path().join("learning-current.tmp");
    std::fs::create_dir(&blocker).unwrap();
    assert!(learner.persist().is_err());
    assert_eq!(std::fs::read(&manifest).unwrap(), before);
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    reopened.set_day(30);
    assert!((reopened.weight("号").exp_m1() - 0.5).abs() < 0.00001);
    std::fs::remove_dir(&blocker).unwrap();
    learner.persist().unwrap();
    assert_ne!(std::fs::read(&manifest).unwrap(), before);
    assert!(dir.path().join("learning-generation-3").is_dir());
    assert!(
        FileLearner::open(dir.path(), LearnerConfig::default())
            .load_report()
            .blocked_files
            .is_empty()
    );
}

#[test]
fn broken_published_tables_block_loading_without_reviving_legacy_files() {
    for (table, damage) in ["counts.tsv", "selection-preferences-v1.tsv"]
        .into_iter()
        .flat_map(|table| {
            ["missing", "truncated", "mixed-generation"].map(|damage| (table, damage))
        })
    {
        let dir = tempfile::tempdir().unwrap();
        committed(dir.path(), Some(0));
        let legacy = "# learning v1 tick=0\n旧\t100\t0\n";
        std::fs::write(dir.path().join("counts.tsv"), legacy).unwrap();
        let current = current_table(dir.path(), table);
        if damage == "missing" {
            std::fs::remove_file(&current).unwrap();
        } else if damage == "truncated" {
            std::fs::write(&current, "# learning v2").unwrap();
        } else {
            let body = std::fs::read_to_string(&current).unwrap();
            std::fs::write(&current, body.replacen("generation=1", "generation=9", 1)).unwrap();
        }
        let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
        assert!(!reopened.load_report().blocked_files.is_empty(), "{damage}");
        assert_eq!(reopened.weight("号"), 0.0, "{damage}");
        assert_eq!(reopened.weight("旧"), 0.0, "{damage}");
        assert!(reopened.persist().is_err(), "{damage}");
        assert_eq!(
            std::fs::read_to_string(dir.path().join("counts.tsv")).unwrap(),
            legacy
        );
    }
}

#[test]
fn failed_statistics_clear_is_durable_and_keeps_words_until_retry() {
    let dir = tempfile::tempdir().unwrap();
    learning::testkit::write_sample_tables(dir.path());
    committed(dir.path(), Some(0));
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let words = learner.table_sizes().user_words;
    assert!(words > 0);
    let blocker = dir.path().join("learning-current.tmp");
    std::fs::create_dir(&blocker).unwrap();
    assert!(learner.clear_statistics().is_err());
    assert!(dir.path().join("statistics.clear").is_file());
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(reopened.weight("号"), 0.0);
    assert_eq!(reopened.table_sizes().user_words, words);
    assert!(
        reopened
            .selection_preferences(&[vec![syllable_id("hao").unwrap()]])
            .is_empty()
    );
    std::fs::remove_dir(&blocker).unwrap();
    learner.persist().unwrap();
    assert!(!dir.path().join("statistics.clear").exists());
    assert_eq!(
        FileLearner::open(dir.path(), LearnerConfig::default()).weight("号"),
        0.0
    );
}
