#![allow(clippy::unwrap_used)]

use std::path::{Path, PathBuf};
use std::sync::Arc;

use dict::wubi::{Wubi86Row, Wubi86Table};
use engine::testkit::sample_base_with_lm;
use engine::{
    Engine, EngineConfig, Frame, InputScheme, KeyEvent, Learner, SelectionIntent, TextRef,
};
use learning::{FileLearner, LearnerConfig};

fn wubi_engine(dir: &Path) -> Engine {
    let rows: Vec<_> = [
        ("a", "工", 4),
        ("a", "式", 10),
        ("aa", "攻", 4),
        ("aa", "戒", 3),
        ("ab", "邛", 2),
        ("ab", "戒", 1),
        ("cd", "友", 1),
    ]
    .into_iter()
    .map(|(code, text, weight)| Wubi86Row {
        code: code.into(),
        text: text.into(),
        weight,
    })
    .collect();
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    let mut engine = Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    engine.replace_wubi86_table(Some(Arc::new(table)));
    engine.set_wubi86().unwrap();
    engine
}

fn type_code(engine: &mut Engine, code: &str) -> Frame {
    let mut frame = engine.handle(KeyEvent::Escape);
    for byte in code.bytes() {
        frame = engine.handle(KeyEvent::Char(byte));
    }
    frame
}

fn first(frame: &Frame) -> &str {
    match &frame.candidates[0].text {
        TextRef::Owned(value) => value,
        _ => panic!("Wubi should not expose a phonetic word ID"),
    }
}

#[test]
fn wubi_learning_is_exact_private_and_persistent() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = wubi_engine(dir.path());
    let a_order = first(&type_code(&mut engine, "a")).to_string();
    assert!(matches!(a_order.as_str(), "工" | "式"));
    assert_eq!(first(&type_code(&mut engine, "aa")), "攻");
    // Raw `KeyEvent::Select` never learns (it has no privacy decision for the resolved
    // text); `select_wubi86_checked` with `allow_learning = true` is the sole path that
    // can make this selection learnable.
    assert_eq!(
        engine
            .select_wubi86_checked(1, usize::MAX, true)
            .commit
            .as_deref(),
        Some("戒")
    );
    assert_eq!(first(&type_code(&mut engine, "aa")), "戒");
    assert_eq!(first(&type_code(&mut engine, "ab")), "邛");
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("ab"));
    assert_eq!(first(&type_code(&mut engine, "c")), "友");
    assert_eq!(engine.handle(KeyEvent::Space).commit.as_deref(), Some("友"));
    assert_eq!(first(&type_code(&mut engine, "a")), a_order);
    assert!(engine.handle(KeyEvent::Select(1)).commit.is_some());
    assert_eq!(first(&type_code(&mut engine, "aa")), "戒");
    engine.set_learning(false);
    assert_eq!(first(&engine.frame()), "攻");
    assert_eq!(
        engine.handle(KeyEvent::Select(1)).commit.as_deref(),
        Some("戒")
    );
    engine.set_learning(true);
    assert_eq!(first(&type_code(&mut engine, "aa")), "戒");
    let draft = engine.handle_for_draft(KeyEvent::Select(0), SelectionIntent::Passive);
    assert_eq!(draft.accepted.as_deref(), Some("戒"));
    assert!(draft.frame.commit.is_none());
    assert!(!dir.path().join("learning-current").exists());
    assert_eq!(engine.learning_statistics().tick, 0);
    engine.persist().unwrap();
    drop(engine);

    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.wubi86_weight("aa", "戒"), 1);
    assert_eq!(learner.wubi86_weight("ab", "戒"), 0);
    assert_eq!(learner.wubi86_weight("cd", "友"), 0);
    assert_eq!(learner.wubi86_weight("a", "式"), 0);
    assert_eq!(learner.weight("戒"), 0.0);
    assert_eq!(first(&type_code(&mut wubi_engine(dir.path()), "aa")), "戒");
    assert!(learner.clear_statistics().unwrap());
    assert!(!learner.clear_statistics().unwrap());
    assert_eq!(first(&type_code(&mut wubi_engine(dir.path()), "aa")), "攻");
}

fn active_generation(dir: &Path) -> PathBuf {
    let manifest = std::fs::read_to_string(dir.join("learning-current")).unwrap();
    let generation = manifest
        .lines()
        .find_map(|line| line.strip_prefix("generation="))
        .unwrap();
    dir.join(format!("learning-generation-{generation}"))
}

#[test]
fn old_generations_load_and_declared_wubi_data_fails_closed() {
    let dir = tempfile::tempdir().unwrap();
    let open = || FileLearner::open(dir.path(), LearnerConfig::default());
    let mut learner = open();
    learner.persist().unwrap();
    assert!(!active_generation(dir.path()).join("wubi86.tsv").exists());
    let mut learner = open();
    assert!(learner.load_report().blocked_files.is_empty());
    assert_eq!(learner.wubi86_weight("aa", "戒"), 0);
    learner.record_wubi86("aa", "戒").unwrap();
    learner.persist().unwrap();
    let active = active_generation(dir.path());
    std::fs::remove_file(active.join("wubi86.tsv")).unwrap();
    let mut learner = open();
    assert_eq!(learner.load_report().blocked_files[0].file, "wubi86.tsv");
    assert!(learner.persist().is_err());
    assert!(learner.clear_statistics().is_err());
    assert_eq!(active_generation(dir.path()), active);
}

#[test]
fn invalid_wubi_body_blocks_every_table_before_admission() {
    use engine::{Commit, CommittedSegment, SegmentSource, syllable_id};

    let dir = tempfile::tempdir().unwrap();
    let open = || FileLearner::open(dir.path(), LearnerConfig::default());
    let mut learner = open();
    learner.on_commit(&Commit {
        segments: vec![CommittedSegment {
            text: "好".into(),
            syllables: vec![syllable_id("hao").unwrap()],
            source: SegmentSource::Static(0),
            selected: true,
        }],
        context: None,
        joined: None,
        confirmed: None,
    });
    learner.record_wubi86("aa", "戒").unwrap();
    learner.record_wubi86("ab", "邛").unwrap();
    learner.persist().unwrap();
    let previous = open();
    assert_eq!(previous.tick(), 1);
    assert!(previous.weight("好") > 0.0);
    assert_eq!(previous.wubi86_weight("aa", "戒"), 1);
    let table = active_generation(dir.path()).join("wubi86.tsv");
    let mut contents = std::fs::read(&table).unwrap();
    let last_row = contents[..contents.len() - 1]
        .iter()
        .rposition(|&byte| byte == b'\n')
        .unwrap()
        + 1;
    contents[last_row] = 0xff;
    std::fs::write(table, contents).unwrap();
    let broken = open();
    assert_eq!(broken.load_report().blocked_files[0].file, "wubi86.tsv");
    assert_eq!(broken.tick(), 0);
    assert_eq!(broken.weight("好"), 0.0);
    assert_eq!(broken.wubi86_weight("aa", "戒"), 0);
}

#[test]
fn pending_clear_masks_previous_wubi_generation_across_failed_persist() {
    let dir = tempfile::tempdir().unwrap();
    let open = || FileLearner::open(dir.path(), LearnerConfig::default());
    let mut learner = open();
    learner.record_wubi86("aa", "戒").unwrap();
    learner.persist().unwrap();
    let active = active_generation(dir.path());
    let overflow = dir.path().join(format!(".learning-staging-{}", u64::MAX));
    std::fs::create_dir(&overflow).unwrap();
    assert!(learner.clear_statistics().is_err());
    assert_eq!(active_generation(dir.path()), active);
    let mut learner = open();
    assert!(learner.load_report().statistics_clear_pending);
    assert_eq!(learner.wubi86_weight("aa", "戒"), 0);
    assert!(learner.persist().is_err());
    std::fs::remove_dir(overflow).unwrap();
    learner.persist().unwrap();
    assert!(!open().load_report().statistics_clear_pending);
    assert_eq!(open().wubi86_weight("aa", "戒"), 0);
}
