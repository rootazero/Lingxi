#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, Learner, MaintainOutcome,
    syllable_id,
};
use learning::testkit::{current_table, read_table};
use learning::{FileLearner, LearnerConfig};

fn engine(dir: &std::path::Path) -> Engine {
    Engine::new(
        Base::from_tsv("我\two\t100\n爱\tai\t100\n好\thao\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}
fn output(e: &mut Engine, keys: &str, id: Option<u64>) {
    for b in keys.bytes() {
        e.handle(KeyEvent::Char(b));
    }
    assert!(e.handle(KeyEvent::Select(0)).commit.is_some());
    if let Some(id) = id {
        e.observe_expression_output(id, 9, id * 10);
    }
}
fn recalled(e: &mut Engine, keys: &str, text: &str) -> bool {
    for b in keys.bytes() {
        e.handle(KeyEvent::Char(b));
    }
    e.frame().candidates.iter().any(|c| {
        matches!(c.kind, CandidateKind::PersonalExpression { .. }) && e.resolve(&c.text) == text
    })
}
fn seed(dir: &std::path::Path) {
    std::fs::write(
        current_table(dir, "expressions-v1.tsv"),
        "# learning v1 tick=4\nwo ai\t我爱\t3\t4\n",
    )
    .unwrap();
    std::fs::write(
        current_table(dir, "words.tsv"),
        "# learning v1 tick=4\nhao hao\t好好\t1\n",
    )
    .unwrap();
}
#[test]
fn scoped_clear_keeps_legacy_and_reopens_empty() {
    let dir = tempfile::tempdir().unwrap();
    seed(dir.path());
    let words = read_table(dir.path(), "words.tsv").into_bytes();
    let mut e = engine(dir.path());
    assert_eq!(
        e.clear_personal_expressions().unwrap(),
        MaintainOutcome::Merged
    );
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(
        reopened
            .personal_expressions(&[syllable_id("wo").unwrap(), syllable_id("ai").unwrap()])
            .is_empty()
    );
    assert_eq!(read_table(dir.path(), "words.tsv").into_bytes(), words);
    let mut reopened_engine = engine(dir.path());
    for b in b"haohao" {
        reopened_engine.handle(KeyEvent::Char(*b));
    }
    let frame = reopened_engine.frame();
    let legacy = frame
        .candidates
        .iter()
        .position(|c| reopened_engine.resolve(&c.text) == "好好")
        .expect("legacy user word remains selectable after scoped clear");
    assert!(
        reopened_engine
            .handle(KeyEvent::Select(legacy as u32))
            .commit
            .is_some()
    );
}
#[test]
fn both_successes_drop_spans_and_pending_facts() {
    for personal in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = engine(dir.path());
        output(&mut e, "wo", Some(1));
        output(&mut e, "ai", Some(2));
        output(&mut e, "hao", None);
        if personal {
            e.clear_personal_expressions().unwrap();
        } else {
            e.clear_learning_statistics().unwrap();
        }
        e.observe_expression_output(3, 9, 30);
        assert!(!recalled(&mut e, "woaihao", "我爱好"));
        e.reset();
        assert!(!recalled(&mut e, "woai", "我爱"));
    }
}
#[test]
fn clear_personal_expressions_reports_failure_and_preserves_pending_chain() {
    let dir = tempfile::tempdir().unwrap();
    seed(dir.path());
    let mut e = engine(dir.path());
    output(&mut e, "wo", Some(1));
    output(&mut e, "ai", Some(2));
    output(&mut e, "hao", None);
    let before = read_table(dir.path(), "expressions-v1.tsv").into_bytes();
    std::fs::create_dir(dir.path().join("learning-current.tmp")).unwrap();
    assert!(e.clear_personal_expressions().is_err());
    assert_eq!(
        read_table(dir.path(), "expressions-v1.tsv").into_bytes(),
        before
    );
    e.observe_expression_output(3, 9, 30);
    assert!(recalled(&mut e, "woaihao", "我爱好"));
}
#[test]
fn active_composition_defers_scoped_clear_without_losing_candidate() {
    let dir = tempfile::tempdir().unwrap();
    seed(dir.path());
    let mut e = engine(dir.path());
    assert!(recalled(&mut e, "woai", "我爱"));
    let frame = e.frame();
    let c = frame
        .candidates
        .iter()
        .find(|c| matches!(c.kind, CandidateKind::PersonalExpression { .. }))
        .unwrap();
    let text = c.text.clone();
    assert_eq!(
        e.clear_personal_expressions().unwrap(),
        MaintainOutcome::Deferred
    );
    assert_eq!(e.resolve(&text), "我爱");
    assert!(
        e.handle(KeyEvent::Select(
            frame
                .candidates
                .iter()
                .position(|c| c.text == text)
                .unwrap() as u32
        ))
        .commit
        .is_some()
    );
}
#[test]
fn statistics_retains_readings_and_partial_marker_recovers_without_resurrection() {
    for fail_after_marker in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        seed(dir.path());
        let mut e = engine(dir.path());
        if fail_after_marker {
            std::fs::create_dir(dir.path().join("learning-current.tmp")).unwrap();
        }
        let result = e.clear_learning_statistics();
        assert_eq!(result.is_err(), fail_after_marker);
        let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
        assert_eq!(
            reopened.statistics().unwrap().statistics_clear_pending,
            fail_after_marker
        );
        let key = [syllable_id("wo").unwrap(), syllable_id("ai").unwrap()];
        let rows = reopened.personal_expressions(&key);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "我爱");
        assert_eq!(rows[0].uses, 0);
        assert_eq!(rows[0].syllables, key);
        if fail_after_marker {
            std::fs::remove_dir(dir.path().join("learning-current.tmp")).unwrap();
            reopened.persist().unwrap();
        }
        assert!(!dir.path().join("statistics.clear").exists());
        assert_eq!(
            FileLearner::open(dir.path(), LearnerConfig::default()).personal_expressions(&key)[0]
                .uses,
            0
        );
    }
}
