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
fn restart_keeps_preferences_through_day_thirty_one_and_rollback() {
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
    for day in [130, 131, 1] {
        reopened.set_day(day);
        assert_eq!(
            reopened.selection_preferences(std::slice::from_ref(&reading))[0]
                .target
                .text,
            "号"
        );
    }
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

fn observe_choice(learner: &mut FileLearner, syllable: &str, text: &str, threshold: u32) {
    let reading = vec![syllable_id(syllable).unwrap()];
    let stored = learner.selection_preferences(std::slice::from_ref(&reading));
    let target = engine::SelectionTarget {
        syllables: reading.clone(),
        text: text.into(),
    };
    let eligible: Vec<_> = stored.iter().map(|p| p.target.clone()).collect();
    let context = engine::selection::selection_context(vec![reading], &stored, &eligible);
    learner.on_active_selections(&[engine::ActiveSelection {
        target,
        context,
        threshold: engine::SelectionThreshold::try_from(threshold).unwrap(),
    }]);
}

fn fill_preference_buckets(dir: &Path) -> Vec<Vec<u16>> {
    let mut data = String::from("# learning v1 tick=4096\n");
    let mut readings = Vec::new();
    for i in 0..4096 {
        let syllables: Vec<_> = (0..12)
            .map(|bit| if i & (1 << bit) == 0 { "jia" } else { "yi" })
            .collect();
        let text: String = syllables
            .iter()
            .map(|&s| if s == "jia" { '甲' } else { '乙' })
            .collect();
        readings.push(syllables.iter().map(|s| syllable_id(s).unwrap()).collect());
        let tick = i + 1;
        data.push_str(&format!(
            "{}\t{text}\tP\t0\t0\t{tick}\t{tick}\n",
            syllables.join(" ")
        ));
    }
    std::fs::write(dir.join("selection-preferences-v1.tsv"), data).unwrap();
    readings
}

#[test]
fn overflow_vote_preserves_heads() {
    let dir = tempfile::tempdir().unwrap();
    let readings = fill_preference_buckets(dir.path());
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let heads_before = learner.selection_preferences(&readings);
    assert_eq!(heads_before.len(), 4096);
    let key = vec![syllable_id("hao").unwrap()];
    observe_choice(&mut learner, "hao", "好", 2);
    learner.persist().unwrap();
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    let heads_after_one_overflow_vote = reopened.selection_preferences(&readings);
    assert_eq!(heads_after_one_overflow_vote.len(), 4096);
    assert_eq!(heads_after_one_overflow_vote, heads_before);
    observe_choice(&mut reopened, "hao", "好", 2);
    assert_eq!(reopened.selection_preferences(&[key])[0].target.text, "好");
    assert_eq!(reopened.selection_preferences(&readings).len(), 4095);
    assert!(reopened.selection_preferences(&readings[..1]).is_empty());
}

fn legacy_generation(dir: &Path, day: &str, preferences: &str) {
    let generation = dir.join("learning-generation-1");
    std::fs::create_dir(&generation).unwrap();
    let mut manifest = format!("# learning current v2\ngeneration=1\ntick=8\nday={day}\n");
    for name in [
        "counts.tsv",
        "words.tsv",
        "ngram.tsv",
        "expressions-v1.tsv",
        "selection-preferences-v1.tsv",
    ] {
        let mut data = format!("# learning v2 tick=8 day={day} generation=1\n");
        if name == "selection-preferences-v1.tsv" {
            data.push_str(preferences);
        }
        manifest.push_str(&format!("{name}={}\n", data.len()));
        std::fs::write(generation.join(name), data).unwrap();
    }
    std::fs::write(dir.join("learning-current"), manifest).unwrap();
}

#[test]
fn legacy_day_migration() {
    for (day, last, keep) in [
        ("29", "0", true),
        ("30", "0", false),
        ("31", "0", false),
        ("0", "31", true),
        ("-", "0", true),
        ("31", "-", true),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let data = format!("hao\t好\tP\t0\t0\t3\t3\t{last}\nhao\t豪\tV\t1\t3\t0\t8\t-\nbad row\n");
        legacy_generation(dir.path(), day, &data);
        let backup = std::fs::read(dir.path().join("learning-current")).unwrap();
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        let reading = vec![syllable_id("hao").unwrap()];
        assert!(learner.load_report().blocked_files.is_empty());
        assert_eq!(learner.load_report().skipped_lines, 1);
        learner.set_day(1000);
        learner.persist().unwrap();
        let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
        let stored = reopened.selection_preferences(std::slice::from_ref(&reading));
        assert_eq!(stored.len(), usize::from(keep), "day={day}, last={last}");
        observe_choice(&mut reopened, "hao", "豪", 2);
        assert_eq!(
            reopened.selection_preferences(&[reading])[0].target.text,
            "豪"
        );
        std::fs::write(dir.path().join("learning-current"), backup).unwrap();
        let (rows, report) = learning::tsv::read::load(dir.path());
        assert!(report.blocked_files.is_empty());
        assert_eq!(rows.preferences.len(), usize::from(keep) + 1);
        assert!(
            rows.preferences
                .iter()
                .any(|row| row.text == "豪" && row.count == 1)
        );
    }
}

#[test]
fn standalone_selections_get_distinct_promotion_ticks_across_restarts() {
    let dir = tempfile::tempdir().unwrap();
    let key = vec![syllable_id("hao").unwrap()];
    for text in ["好", "豪"] {
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        observe_choice(&mut learner, "hao", text, 1);
        learner.persist().unwrap();
    }
    let learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let stored = learner.selection_preferences(&[key]);
    assert_eq!(stored.len(), 2);
    assert_eq!(stored[0].target.text, "豪");
    assert!(stored[0].established_tick > stored[1].established_tick);
}

#[test]
fn overflow_retains_stronger_votes_then_more_recent_readings_and_clears_durably() {
    let dir = tempfile::tempdir().unwrap();
    fill_preference_buckets(dir.path());
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for (name, text) in [
        ("hao", "好"),
        ("hao", "好"),
        ("wo", "我"),
        ("ni", "你"),
        ("ta", "他"),
        ("ai", "爱"),
    ] {
        observe_choice(&mut learner, name, text, 3);
    }
    learner.persist().unwrap();
    let (rows, report) = learning::tsv::read::load(dir.path());
    assert_eq!(report.skipped_lines, 0);
    let mut overflow: Vec<_> = rows
        .preferences
        .iter()
        .filter(|row| row.role == learning::preferences::PreferenceRole::Overflow)
        .map(|row| (row.text.as_str(), row.count))
        .collect();
    overflow.sort();
    assert_eq!(overflow, [("他", 1), ("你", 1), ("好", 2), ("爱", 1)]);
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(reopened.clear_statistics().unwrap());
    assert!(
        learning::tsv::read::load(dir.path())
            .0
            .preferences
            .is_empty()
    );
}

#[test]
fn damaged_primary_does_not_resurrect_history_or_discard_an_independent_vote() {
    let dir = tempfile::tempdir().unwrap();
    let key = vec![syllable_id("hao").unwrap()];
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    for (text, threshold) in [("好", 1), ("豪", 1), ("号", 2)] {
        observe_choice(&mut learner, "hao", text, threshold);
    }
    learner.persist().unwrap();
    let path = current_table(dir.path(), "selection-preferences-v1.tsv");
    let body = std::fs::read_to_string(&path).unwrap();
    assert!(body.contains("\tH\t"));
    std::fs::write(&path, body.replace("\tP\t", "\t?\t")).unwrap();
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(reopened.load_report().skipped_lines, 1);
    assert!(reopened.selection_preferences(&[key]).is_empty());
    reopened.persist().unwrap();
    let (rows, report) = learning::tsv::read::load(dir.path());
    assert_eq!(report.skipped_lines, 0);
    assert_eq!(rows.preferences.len(), 1);
    assert_eq!(rows.preferences[0].text, "号");
    assert_eq!(rows.preferences[0].count, 1);
}

#[test]
fn overflow_vote_survives_a_damaged_unrelated_head_and_reuses_the_vacancy() {
    let dir = tempfile::tempdir().unwrap();
    let readings = fill_preference_buckets(dir.path());
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let key = vec![syllable_id("hao").unwrap()];
    observe_choice(&mut learner, "hao", "好", 2);
    learner.persist().unwrap();
    let path = current_table(dir.path(), "selection-preferences-v1.tsv");
    let body = std::fs::read_to_string(&path).unwrap();
    std::fs::write(&path, body.replacen("\tP\t", "\t?\t", 1)).unwrap();
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(reopened.load_report().skipped_lines, 1);
    observe_choice(&mut reopened, "hao", "好", 2);
    assert_eq!(reopened.selection_preferences(&readings).len(), 4095);
    assert_eq!(reopened.selection_preferences(&[key]).len(), 1);
}
