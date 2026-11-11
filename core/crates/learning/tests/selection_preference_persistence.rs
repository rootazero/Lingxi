#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::selection::selection_context;
use engine::{
    ActiveSelection, Commit, Learner, SelectionIntent, SelectionTarget, SelectionThreshold,
};
use learning::testkit::current_table;
use learning::{FileLearner, LearnerConfig};
use std::path::Path;

const FILE: &str = "selection-preferences-v1.tsv";

fn target() -> SelectionTarget {
    SelectionTarget {
        text: "豪".into(),
        syllables: vec![engine::syllable_id("hao").unwrap()],
    }
}

fn choose(learner: &mut FileLearner, threshold: u32) {
    let choice = target();
    let readings = vec![choice.syllables.clone()];
    let context = selection_context(
        readings.clone(),
        &learner.selection_preferences(&readings),
        std::slice::from_ref(&choice),
    );
    let selection = ActiveSelection::for_intent(
        SelectionIntent::Explicit,
        choice,
        context,
        SelectionThreshold::try_from(threshold).unwrap(),
    )
    .unwrap();
    learner.on_commit(&Commit {
        segments: Vec::new(),
        context: None,
        joined: None,
        confirmed: None,
    });
    learner.on_active_selections(&[selection]);
}

fn open(path: &Path) -> FileLearner {
    FileLearner::open(path, LearnerConfig::default())
}

fn preferred(learner: &FileLearner) -> Option<String> {
    learner
        .selection_preferences(&[target().syllables])
        .first()
        .map(|p| p.target.text.clone())
}

// A permissive codec would publish malformed targets or turn pending votes into winners.
#[test]
fn preference_codec_validates_roles_readings_text_and_ticks() {
    use learning::tsv::preferences::{line, parse};
    let valid = "hao\t豪\tP\t0\t0\t7\t9";
    assert_eq!(
        line(&parse(valid).unwrap()).as_deref(),
        Some("hao\t豪\tP\t0\t0\t7\t9\n")
    );
    for invalid in [
        "hao\t豪\tP\t1\t0\t7\t9",
        "hao\t豪\tP\t0\t1\t7\t9",
        "hao\t豪\tP\t0\t0\t10\t9",
        "hao\t豪\tV\t0\t0\t0\t9",
        "hao\t豪\tV\t1\t10\t0\t9",
        "hao\t豪\tV\t1\t0\t7\t9",
        "hao\t豪\tV\t5\t0\t0\t9",
        "hao\t豪\tP\t0\t0\t7\t9\textra",
        "\t豪\tP\t0\t0\t7\t9",
        "hao\t豪豪\tP\t0\t0\t7\t9",
        "hao\tx\tP\t0\t0\t7\t9",
        "unknown\t豪\tP\t0\t0\t7\t9",
    ] {
        assert!(parse(invalid).is_none(), "{invalid}");
    }
    let mut row = parse(valid).unwrap();
    row.syllables = vec![u16::MAX];
    assert!(line(&row).is_none());
    row.syllables = vec![engine::syllable_id("hao").unwrap(); 16];
    row.text = "豪".repeat(16);
    assert!(line(&row).is_some());
    row.syllables.push(engine::syllable_id("hao").unwrap());
    row.text.push('豪');
    assert!(line(&row).is_none());
    row.syllables = vec![engine::syllable_id("hao").unwrap(); 16];
    row.text = "𠀀".repeat(16);
    assert!(line(&row).is_some());
}

#[test]
fn pending_votes_and_winner_survive_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 2);
    assert_eq!(preferred(&learner), None);
    learner.persist().unwrap();
    let mut learner = open(dir.path());
    assert_eq!(learner.tick(), 1);
    choose(&mut learner, 2);
    assert_eq!(learner.tick(), 2);
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    learner.persist().unwrap();
    assert_eq!(preferred(&open(dir.path())).as_deref(), Some("豪"));
}

#[test]
fn failed_persist_preserves_in_memory_preference() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 1);
    let block = dir.path().join("learning-current.tmp");
    std::fs::create_dir(&block).unwrap();
    assert!(learner.persist().is_err());
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    std::fs::remove_dir(block).unwrap();
    learner.persist().unwrap();
    assert_eq!(preferred(&open(dir.path())).as_deref(), Some("豪"));
}

#[test]
fn loading_over_capacity_drops_only_the_coldest_key() {
    let dir = tempfile::tempdir().unwrap();
    let mut body = String::from("# learning v1 tick=5000\n");
    for index in 0..4097 {
        let width = if index == 4096 { 13 } else { 12 };
        let reading: Vec<_> = (0..width)
            .map(|bit| if index & (1 << bit) == 0 { "yi" } else { "jia" })
            .collect();
        body.push_str(&format!(
            "{}\t{}\tP\t0\t0\t{}\t{}\n",
            reading.join(" "),
            "甲".repeat(width),
            index + 1,
            index + 1
        ));
    }
    std::fs::write(current_table(dir.path(), FILE), body).unwrap();
    let learner = open(dir.path());
    let first = vec![engine::syllable_id("yi").unwrap(); 12];
    let mut second = first.clone();
    second[0] = engine::syllable_id("jia").unwrap();
    assert!(learner.selection_preferences(&[first]).is_empty());
    assert_eq!(learner.selection_preferences(&[second]).len(), 1);
    assert_eq!(learner.load_report().dropped_entries, 1);
}

#[test]
fn legacy_uses_do_not_become_votes() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        current_table(dir.path(), "expressions-v1.tsv"),
        "# learning v1 tick=20\nhao hao\t豪豪\t99\t20\n",
    )
    .unwrap();
    std::fs::write(
        current_table(dir.path(), "counts.tsv"),
        "# learning v1 tick=20\n豪\t100\t20\n",
    )
    .unwrap();
    let learner = open(dir.path());
    assert!(
        learner
            .selection_preferences(&[target().syllables])
            .is_empty()
    );
    assert_eq!(
        learner.personal_expressions(&[engine::syllable_id("hao").unwrap(); 2])[0].uses,
        99
    );
    assert!(learner.weight("豪") > 0.0);
}

#[test]
fn preferences_only_statistics_clear_is_not_noop() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 1);
    assert_eq!(learner.table_sizes().counts, 0);
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    assert!(learner.clear_statistics().unwrap());
    assert_eq!(preferred(&learner), None);
    assert_eq!(preferred(&open(dir.path())), None);
    assert!(!learner.clear_statistics().unwrap());
}

#[test]
fn clear_marker_blocks_preference_resurrection() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        current_table(dir.path(), FILE),
        "# learning v1 tick=7\nhao\t豪\tP\t0\t0\t7\t7\n",
    )
    .unwrap();
    std::fs::write(
        dir.path().join("statistics.clear"),
        "# learning statistics-clear v1 tick=7\n",
    )
    .unwrap();
    let mut learner = open(dir.path());
    assert!(learner.load_report().statistics_clear_pending);
    assert_eq!(learner.tick(), 7);
    assert_eq!(preferred(&learner), None);
    learner.persist().unwrap();
    assert!(!dir.path().join("statistics.clear").exists());
    assert!(
        !std::fs::read_to_string(current_table(dir.path(), FILE))
            .unwrap()
            .contains("豪")
    );
    assert_eq!(preferred(&open(dir.path())), None);
}

#[test]
fn unreadable_preferences_refuse_all_persist() {
    let dir = tempfile::tempdir().unwrap();
    let counts = current_table(dir.path(), "counts.tsv");
    let original = "# learning v1 tick=5\n豪\t2\t5\n";
    std::fs::write(&counts, original).unwrap();
    std::fs::create_dir(current_table(dir.path(), FILE)).unwrap();
    let mut learner = open(dir.path());
    assert!(
        learner
            .load_report()
            .blocked_files
            .iter()
            .any(|b| b.file == FILE)
    );
    assert!(matches!(
        learner.persist(),
        Err(engine::LearnError::LoadBlocked { .. })
    ));
    assert_eq!(std::fs::read_to_string(counts).unwrap(), original);
    assert!(current_table(dir.path(), FILE).is_dir());
}

#[test]
fn future_version_is_preserved_and_blocks_writes() {
    let dir = tempfile::tempdir().unwrap();
    let original = "# learning v2 tick=7\nfuture data\n";
    std::fs::write(current_table(dir.path(), FILE), original).unwrap();
    let mut learner = open(dir.path());
    assert!(learner.persist().is_err());
    assert_eq!(
        std::fs::read_to_string(current_table(dir.path(), FILE)).unwrap(),
        original
    );
}

#[test]
fn invalid_rows_are_skipped_and_duplicate_winners_are_stable() {
    let dir = tempfile::tempdir().unwrap();
    let content = concat!(
        "# learning v1 tick=7\n",
        "hao\t好\tP\t0\t0\t4\t4\n",
        "hao\t豪\tP\t0\t0\t7\t7\n",
        "hao\twrong\tP\t0\t0\t7\t7\n",
        "bad\t好\tP\t0\t0\t7\t7\n",
        "hao\t豪\tV\t5\t0\t0\t7\n",
        "hao\t豪\tP\t0\t0\t8\t8\n",
        "hao\t豪\tunknown\t0\t0\t7\t7\n"
    );
    std::fs::write(current_table(dir.path(), FILE), content).unwrap();
    let learner = open(dir.path());
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    assert_eq!(learner.load_report().skipped_lines, 5);
    let (rows, report) = learning::tsv::read::load(dir.path());
    assert_eq!(report.skipped_lines, 5);
    assert_eq!(rows.tick, learner.tick());
}

#[test]
fn clear_failure_after_marker_cannot_revive_old_preference() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 1);
    learner.persist().unwrap();
    let block = dir.path().join("learning-current.tmp");
    std::fs::create_dir(&block).unwrap();
    assert!(learner.clear_statistics().is_err());
    assert!(dir.path().join("statistics.clear").is_file());
    assert_eq!(preferred(&learner), None);
    let mut reopened = open(dir.path());
    assert_eq!(preferred(&reopened), None);
    std::fs::remove_dir(block).unwrap();
    reopened.persist().unwrap();
    assert_eq!(preferred(&open(dir.path())), None);
    assert!(!dir.path().join("statistics.clear").exists());
}

#[test]
fn failure_before_clear_marker_preserves_memory() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 1);
    learner.persist().unwrap();
    std::fs::create_dir(dir.path().join("statistics.clear.tmp")).unwrap();
    assert!(learner.clear_statistics().is_err());
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    assert_eq!(preferred(&open(dir.path())).as_deref(), Some("豪"));
}

#[test]
fn clearing_expressions_preserves_existing_lexical_preference_fact() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = open(dir.path());
    choose(&mut learner, 1);
    learner.persist().unwrap();
    learner.clear_personal_expressions().unwrap();
    assert_eq!(preferred(&learner).as_deref(), Some("豪"));
    assert_eq!(preferred(&open(dir.path())).as_deref(), Some("豪"));
}
