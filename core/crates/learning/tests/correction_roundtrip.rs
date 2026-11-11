//! 纠错候选 commit 的真实学习层验收（Task 2）：真实 Engine + 真实 FileLearner。
//!
//! - TSV 落盘只包含规范词、规范读音与真实上下文，绝不出现错键串/纠正键串等 AI 原始材料；
//! - 容量满时新选择仍只上屏一次（沿用原学习降级策略，不为纠错开新通道）。
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use learning::testkit::current_table;
use std::path::Path;

use engine::correction::{CorrectionProposal, KeyboardEdit};
use engine::testkit::CORRECTION_TSV;
use engine::{
    Base, Dictionary, Engine, EngineConfig, Frame, InputScheme, KeyEvent, Learner, SENTENCE_START,
    syllable_id,
};
use learning::{FileLearner, LearnerConfig};

fn engine_on(dir: &Path, config: LearnerConfig) -> Engine {
    let learner = FileLearner::open(dir, config);
    let dict = Dictionary::parse_tsv(CORRECTION_TSV).expect("fixture parses");
    Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner))
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap_or_else(|| panic!("`{text}` not among candidates"));
    engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()))
}

/// 打完 `nihap` 后登记并选中 你好（p→o 纠错），返回上屏帧。
fn select_nihao_correction(engine: &mut Engine) -> Frame {
    let proposal = CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".to_string(),
        syllables: vec![syllable_id("ni").unwrap(), syllable_id("hao").unwrap()],
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    };
    let prepared = engine.prepare_correction(&proposal).expect("prepare");
    let token = engine.install_corrections(vec![prepared]).expect("install")[0];
    engine.select_correction(token)
}

fn read(dir: &Path, name: &str) -> String {
    learning::testkit::read_table(dir, name)
}

/// 真实 FileLearner：纠错上屏后 TSV 只含规范词与真实上下文；重开后权重与二元链可用。
#[test]
fn correction_commit_persists_canonical_word_and_real_context() {
    let tmp = tempfile::tempdir().expect("tempdir");
    let dir = tmp.path();
    let mut engine = engine_on(dir, LearnerConfig::default());

    // 先正常上屏 好的（作为下一条 commit 的真实上下文）。
    type_keys(&mut engine, b"haode");
    let frame = select_text(&mut engine, "好的");
    assert_eq!(frame.commit.as_deref(), Some("好的"));

    // 再打错键 nihap，经纠错候选上屏 你好。
    type_keys(&mut engine, b"nihap");
    let frame = select_nihao_correction(&mut engine);
    assert_eq!(frame.commit.as_deref(), Some("你好"));

    engine.persist().expect("persist");

    let counts = read(dir, "counts.tsv");
    let ngrams = read(dir, "ngram.tsv");
    let words = read(dir, "words.tsv");

    // 规范词进入计数表。
    assert!(
        counts.lines().any(|line| line.starts_with("你好\t")),
        "counts.tsv must contain 你好: {counts}"
    );
    assert!(
        counts.lines().any(|line| line.starts_with("好的\t")),
        "counts.tsv must contain 好的: {counts}"
    );
    // 真实上下文链：<s> → 好的，好的 → 你好。
    assert!(
        ngrams.lines().any(|line| line.starts_with("好的\t你好\t")),
        "ngram.tsv must contain 好的→你好: {ngrams}"
    );
    assert!(
        ngrams
            .lines()
            .any(|line| line.starts_with(&format!("{SENTENCE_START}\t好的\t"))),
        "ngram.tsv must contain <s>→好的: {ngrams}"
    );
    // AI 原始材料（错键串/纠正键串）绝不落盘；单词段上屏不造用户词。
    for (name, content) in [
        ("counts.tsv", &counts),
        ("ngram.tsv", &ngrams),
        ("words.tsv", &words),
    ] {
        assert!(
            !content.contains("nihap"),
            "{name} must not contain wrong keys"
        );
        assert!(
            !content.contains("nihao"),
            "{name} must not contain corrected keys"
        );
    }
    assert!(
        !words.lines().any(|line| line.contains("你好")),
        "single-segment correction commit must not create a user word: {words}"
    );

    // 重开：权重与二元链可复现。
    let reopened = FileLearner::open(dir, LearnerConfig::default());
    assert!(reopened.weight("你好") > 0.0);
    assert!(reopened.weight("好的") > 0.0);
    assert!(
        reopened.personal_log_prob(&["好的"], "你好").is_some(),
        "bigram 好的→你好 must survive the roundtrip"
    );
    assert!(
        reopened
            .personal_log_prob(&[SENTENCE_START], "好的")
            .is_some(),
        "bigram <s>→好的 must survive the roundtrip"
    );
}

/// 容量满（max_counts=2，预填两条）时，纠错选择仍恰好上屏一次；
/// 淘汰沿用原学习降级策略（不为纠错开新通道），TSV 仍无错键串。
#[test]
fn capacity_eviction_keeps_single_commit() {
    let tmp = tempfile::tempdir().expect("tempdir");
    let dir = tmp.path();
    std::fs::write(
        current_table(dir, "counts.tsv"),
        "# learning v1 tick=1\n好的\t10\t1\n我们\t10\t1\n",
    )
    .expect("prefill counts");

    let config = LearnerConfig {
        max_counts: 2,
        ..Default::default()
    };
    let mut engine = engine_on(dir, config);

    type_keys(&mut engine, b"nihap");
    let frame = select_nihao_correction(&mut engine);
    assert_eq!(frame.commit.as_deref(), Some("你好"));

    engine.persist().expect("persist at capacity");

    let counts = read(dir, "counts.tsv");
    // tick 恰好 +1：证明只有一次 on_commit（重复学习会是 tick=3）。
    assert!(
        counts.starts_with("# learning v1 tick=2\n"),
        "exactly one commit must be applied: {counts}"
    );
    assert!(!counts.contains("nihap"));
    assert!(!counts.contains("nihao"));

    // 淘汰后计数表不超容量（沿用原降级：热度最低者被淘汰）。
    let reopened = FileLearner::open(dir, config);
    assert!(
        reopened.table_sizes().counts <= 2,
        "capacity must hold after eviction"
    );
    assert!(
        reopened.load_report().blocked_files.is_empty(),
        "roundtrip must not be blocked"
    );
}
