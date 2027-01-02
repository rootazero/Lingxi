//! Real Engine + FileLearner: local one-edit candidates keep original keys and canonical learning.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;

use engine::correction::{CorrectionProposal, KeyboardEdit};
use engine::{
    Base, CandidateKind, Dictionary, Engine, EngineConfig, Frame, InputScheme, KeyEvent, Learner,
    syllable_id,
};
use learning::{FileLearner, LearnerConfig};

fn engine_on(dir: &Path) -> Engine {
    let base = Base::from_dictionary(
        Dictionary::parse_tsv(
            "想\txiang\t100\n去\tqu\t100\n想去\txiang qu\t1000\n上班\tshang ban\t1000\n中国\tzhong guo\t2000\n中\tzhong\t200\n国\tguo\t200\n你\tni\t500\n好\thao\t500\n你好\tni hao\t1000\n吗\tma\t500\n",
        )
        .unwrap(),
    )
    .with_domain(
        Dictionary::parse_tsv("字节\tzi jie\t1000\n字节跳动\tzi jie tiao dong\t500\n").unwrap(),
    );
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = true;
    Engine::new(base, config)
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let index = engine
        .frame()
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == text)
        .expect("the real candidate pipeline offers the fixture word");
    engine.handle_with_selection_intent(
        KeyEvent::Select(u32::try_from(index).unwrap()),
        engine::SelectionIntent::Explicit,
    )
}

#[test]
fn sentence_partial_input_and_domain_completion_are_already_wired() {
    let dir = tempfile::tempdir().unwrap();
    for (keys, expected) in [
        (b"xiangquzijieshangban".as_slice(), "想去字节上班"),
        (b"zhongguo", "中国"),
    ] {
        let mut engine = engine_on(dir.path());
        type_keys(&mut engine, keys);
        assert_eq!(engine.resolve(&engine.frame().candidates[0].text), expected);
    }
    let mut engine = engine_on(dir.path());
    type_keys(&mut engine, b"zhongg");
    assert!(engine.frame().candidates.iter().any(|candidate| {
        engine.resolve(&candidate.text) == "中国" && usize::from(candidate.key_span) == 6
    }));
    engine.handle(KeyEvent::Escape);
    type_keys(&mut engine, b"zijie");
    assert!(engine.frame().candidates.iter().any(|candidate| {
        engine.resolve(&candidate.text) == "字节跳动" && candidate.kind == CandidateKind::Completion
    }));
}

#[test]
fn corrected_partial_commit_preserves_raw_suffix_and_restore() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = engine_on(dir.path());
    type_keys(&mut engine, b"nihapma");
    let frame = select_text(&mut engine, "你好");
    assert!(frame.commit.is_none());
    assert_eq!(engine.keys(), b"ma");
    engine.handle(KeyEvent::Char(b'g'));
    assert_eq!(engine.keys(), b"mag");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"ma");
    engine.handle(KeyEvent::Backspace);
    engine.handle(KeyEvent::Backspace);
    assert!(engine.keys().is_empty());
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"nihap");
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("nihap"));
}

#[test]
fn raw_enter_never_inserts_corrected_spelling_or_learns_it() {
    for raw in [b"nihap".as_slice(), b"zhognguo", b"zhongguoo", b"zhonguo"] {
        let dir = tempfile::tempdir().unwrap();
        let mut engine = engine_on(dir.path());
        type_keys(&mut engine, raw);
        let frame = engine.handle(KeyEvent::Enter);
        assert_eq!(
            frame.commit.as_deref(),
            Some(std::str::from_utf8(raw).unwrap())
        );
        engine.persist().unwrap();
        let learner = FileLearner::open(dir.path(), LearnerConfig::default());
        assert_eq!(learner.tick(), 0);
        assert_eq!(learner.weight("你好"), 0.0);
        assert_eq!(learner.weight("中国"), 0.0);
    }
}

#[test]
fn each_edit_family_commits_and_learns_the_canonical_word() {
    for raw in [
        b"zhobgguo".as_slice(),
        b"zhognguo",
        b"zhongguoo",
        b"zhonggguo",
        b"zhonguo",
    ] {
        let dir = tempfile::tempdir().unwrap();
        let mut engine = engine_on(dir.path());
        type_keys(&mut engine, raw);
        let frame = select_text(&mut engine, "中国");
        assert_eq!(frame.commit.as_deref(), Some("中国"));
        assert!(engine.keys().is_empty());
        engine.persist().unwrap();
        let learner = FileLearner::open(dir.path(), LearnerConfig::default());
        assert_eq!(learner.tick(), 1);
        assert!(
            learner.weight("中国") > 0.0,
            "raw={:?}, sizes={:?}",
            std::str::from_utf8(raw),
            learner.table_sizes()
        );
        let reading = ["zhong", "guo"].map(|s| syllable_id(s).unwrap());
        assert_eq!(frame.confirmed_expression.unwrap().syllables, reading);
        assert!(learner.personal_expressions(&reading).is_empty());
        assert!(
            learner
                .user_words()
                .is_none_or(|words| words.find(&reading, "中国").is_none())
        );
    }
}

#[test]
fn corrected_prefixes_consume_their_original_variable_lengths() {
    for raw in [
        b"zhobgguo".as_slice(),
        b"zhognguo",
        b"zhonggguo",
        b"zhonguo",
    ] {
        let dir = tempfile::tempdir().unwrap();
        let mut engine = engine_on(dir.path());
        type_keys(&mut engine, raw);
        type_keys(&mut engine, b"ma");
        assert!(select_text(&mut engine, "中国").commit.is_none());
        assert_eq!(engine.keys(), b"ma", "raw={:?}", std::str::from_utf8(raw));
        assert_eq!(
            select_text(&mut engine, "吗").commit.as_deref(),
            Some("中国吗")
        );
        engine.persist().unwrap();
        assert_eq!(
            FileLearner::open(dir.path(), LearnerConfig::default()).tick(),
            1
        );
    }
}

#[test]
fn cancel_invalid_and_stale_selection_do_not_learn() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = engine_on(dir.path());
    type_keys(&mut engine, b"nihap");
    assert!(engine.handle(KeyEvent::Select(u32::MAX)).commit.is_none());
    assert_eq!(engine.keys(), b"nihap");
    let prepared = engine
        .prepare_correction(&CorrectionProposal {
            original_keys: b"nihap".to_vec(),
            corrected_keys: b"nihao".to_vec(),
            text: "你好".to_string(),
            syllables: vec![syllable_id("ni").unwrap(), syllable_id("hao").unwrap()],
            edits: vec![KeyboardEdit {
                at: 4,
                from: Some(b'p'),
                to: Some(b'o'),
            }],
        })
        .unwrap();
    let token = engine.install_corrections(vec![prepared]).unwrap()[0];
    engine.handle(KeyEvent::Char(b'm'));
    assert!(engine.select_correction(token).commit.is_none());
    assert_eq!(engine.keys(), b"nihapm");
    engine.handle(KeyEvent::Escape);
    type_keys(&mut engine, b"nihapma");
    assert!(select_text(&mut engine, "你好").commit.is_none());
    engine.handle(KeyEvent::Escape);
    engine.persist().unwrap();
    let learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.tick(), 0);
    assert_eq!(learner.weight("你好"), 0.0);
    assert_eq!(learner.weight("你好吗"), 0.0);
}

#[test]
fn partial_then_complete_learns_once_with_canonical_reading_and_sequence() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = engine_on(dir.path());
    type_keys(&mut engine, b"nihapma");
    assert!(select_text(&mut engine, "你好").commit.is_none());
    engine.persist().unwrap();
    assert_eq!(
        FileLearner::open(dir.path(), LearnerConfig::default()).tick(),
        0
    );
    let frame = select_text(&mut engine, "吗");
    assert_eq!(frame.commit.as_deref(), Some("你好吗"));
    assert!(engine.handle(KeyEvent::Space).commit.is_none());
    engine.persist().unwrap();
    let learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(learner.tick(), 1);
    assert!(learner.weight("你好") > 0.0);
    assert!(learner.weight("吗") > 0.0);
    assert!(learner.personal_log_prob(&["你好"], "吗").is_some());
    assert_eq!(learner.weight("nihap"), 0.0);
    let reading = ["ni", "hao", "ma"].map(|syllable| syllable_id(syllable).unwrap());
    assert!(learner.personal_expressions(&reading).is_empty());
    let mut reopened = engine_on(dir.path());
    type_keys(&mut reopened, b"nihaoma");
    let first = &reopened.candidates(0, 1)[0];
    assert_eq!(first.kind, engine::CandidateKind::Sentence);
    assert_eq!(reopened.resolve(&first.text), "你好吗");
    assert_eq!(
        reopened
            .current_selection_preference()
            .unwrap()
            .target
            .syllables,
        reading
    );
}
