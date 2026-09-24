//! 真实 `Engine` + 真实 `FileLearner` 的端到端用例（终审 I3）：引擎构造的 `Commit`（部分上屏段 +
//! `joined` + `exists`）→ `FileLearner` 建词与重建 → epoch → 引擎重解析末词 → `persist` → 重开。
//! 两边的单测各自用手搭 `Commit` 或 `FakeLearner`，契约只有这里在真实实现之间验证。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;

use lingxi_engine::lexicon::is_user;
use lingxi_engine::testkit::sample_base_with_lm;
use lingxi_engine::{CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, TextRef};
use lingxi_learning::{FileLearner, LearnerConfig};

fn engine_on(dir: &Path, config: LearnerConfig) -> Engine {
    let learner = FileLearner::open(dir, config);
    Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner))
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = engine.frame();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts(engine: &Engine, frame: &Frame) -> Vec<String> {
    frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text).to_string())
        .collect()
}

/// 候选里有用户词典的「豪的」（`Static` 且 id 带用户标记）；整句拼出的同文本不算。
fn offers_user_haode(engine: &Engine, frame: &Frame) -> bool {
    frame.candidates.iter().any(|c| {
        matches!(c.text, TextRef::Static { word_id } if is_user(word_id))
            && engine.resolve(&c.text) == "豪的"
    })
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let frame = engine.frame();
    let index = texts(engine, &frame)
        .iter()
        .position(|t| t == text)
        .unwrap_or_else(|| panic!("`{text}` not among {:?}", texts(engine, &frame)));
    engine.handle(KeyEvent::Select(u16::try_from(index).unwrap()))
}

/// 拼选「豪」+「的」：两段显式点选，全覆盖上屏时引擎报 `joined = 豪的, exists = false`。
fn build_haode(engine: &mut Engine) {
    type_keys(engine, "haode");
    select_text(engine, "豪");
    let frame = select_text(engine, "的");
    assert_eq!(frame.commit.as_deref(), Some("豪的"));
}

/// `haodeni` 的前缀层（跳过整句与原文）首位是用户词「豪的」，覆盖 5 键。
fn assert_user_word_leads(engine: &mut Engine) {
    let frame = type_keys(engine, "haodeni");
    let first = frame
        .candidates
        .iter()
        .find(|c| !matches!(c.kind, CandidateKind::Sentence | CandidateKind::Raw))
        .unwrap();
    assert_eq!(engine.resolve(&first.text), "豪的");
    assert_eq!(first.key_span, 5);
    engine.handle(KeyEvent::Escape);
}

/// 直接选中用户词「豪的」全覆盖上屏：末词 id 带 `USER_WORD_TAG`，且能解析回原文本。先上屏「我」，
/// 在从未作过前词的「我」之后打 `haode`：句首学过 `<s> → 豪`、`豪 → 的`，两词整句「豪」+「的」会先进
/// 整句 K 条、按文本去重遮住同文本的用户词（spec §13），句首选不到用户词本身。
fn assert_last_word_is_user(engine: &mut Engine) {
    type_keys(engine, "wo");
    engine.handle(KeyEvent::Space);
    type_keys(engine, "haode");
    select_text(engine, "豪的");
    let last = engine.last_commit().unwrap().clone();
    assert!(is_user(last.id), "{last:?}");
    assert_eq!(last.text, "豪的");
    let text = TextRef::Static { word_id: last.id };
    assert_eq!(engine.resolve(&text), "豪的");
}

#[test]
fn a_joined_word_is_built_persisted_and_reloaded() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut engine = engine_on(&dir, config);
    let frame = type_keys(&mut engine, "haode");
    assert!(!offers_user_haode(&engine, &frame));
    engine.handle(KeyEvent::Escape);

    build_haode(&mut engine);
    assert_user_word_leads(&mut engine);
    assert_last_word_is_user(&mut engine);

    engine.reset();
    assert!(engine.persist_hint(), "reset with unsaved learning");
    engine.persist().unwrap();
    assert!(!engine.persist_hint());
    let words = std::fs::read_to_string(dir.join("words.tsv")).unwrap();
    assert!(
        words.lines().any(|line| line == "hao de\t豪的\t1"),
        "{words}"
    );

    let mut reopened = engine_on(&dir, config);
    assert_user_word_leads(&mut reopened);
    assert_last_word_is_user(&mut reopened);
}

#[test]
fn persist_mid_composition_only_marks_and_the_rebuild_waits_for_an_empty_composition() {
    let root = tempfile::tempdir().unwrap();
    // 半衰期 1 次上屏：建词后再上屏 6 次，「豪的」热度 2·2⁻⁶ ≈ 0.03 < 隐藏阈 0.05
    let config = LearnerConfig {
        heat_half_life: 1.0,
        ..LearnerConfig::default()
    };
    let mut engine = engine_on(root.path(), config);
    build_haode(&mut engine);
    // 末次上屏「你」：`haode` 在从未作过前词的「你」之后打，不插值。若在学过的前词（如连上屏的
    // 「我」）之后打，个人 n-gram 会抬高两词整句「豪」+「的」，按文本去重遮住同文本的用户词（spec §13）
    for keys in ["wo", "wo", "wo", "wo", "wo", "ni"] {
        type_keys(&mut engine, keys);
        engine.handle(KeyEvent::Space);
    }
    // 上屏回调不因热度衰减重建：用户词仍在
    let frame = type_keys(&mut engine, "haode");
    assert!(offers_user_haode(&engine, &frame));
    engine.handle(KeyEvent::Escape);

    type_keys(&mut engine, "hao");
    engine.persist().unwrap();
    // 合成非空：persist 只标记待重建，用户词 id 在合成中保持有效
    let frame = type_keys(&mut engine, "de");
    assert!(offers_user_haode(&engine, &frame));
    // 合成清空才执行推迟的重建：隐藏后不再是候选
    engine.handle(KeyEvent::Escape);
    let frame = type_keys(&mut engine, "haode");
    assert!(!offers_user_haode(&engine, &frame));
}

/// 句首次数：每轮 `reset()` 后上屏，个人 n-gram 的前文是 `<s>`；10 次给翻转留余量（spec §11.1）。
const START_ROUNDS: usize = 10;

/// `reset()` 后打 `keys`，返回首位候选文本并 `Escape`（不产生上屏）。
fn lead_at_start(engine: &mut Engine, keys: &str) -> String {
    engine.reset();
    let frame = type_keys(engine, keys);
    let lead = texts(engine, &frame)[0].clone();
    engine.handle(KeyEvent::Escape);
    lead
}

/// `reset()` 后打 `keys` 并选中文本为 `text` 的候选，全覆盖上屏。
fn select_at_start(engine: &mut Engine, keys: &str, text: &str) {
    engine.reset();
    type_keys(engine, keys);
    let frame = select_text(engine, text);
    assert_eq!(frame.commit.as_deref(), Some(text));
}

/// 句首连选 `START_ROUNDS` 次 `text`；返回每轮之后句首打 `keys` 的首位（失败时看翻转过程）。
fn teach_at_start(engine: &mut Engine, keys: &str, text: &str) -> Vec<String> {
    (0..START_ROUNDS)
        .map(|_| {
            select_at_start(engine, keys, text);
            lead_at_start(engine, keys)
        })
        .collect()
}

#[test]
fn a_base_word_selected_at_sentence_start_takes_first_place() {
    let root = tempfile::tempdir().unwrap();
    let mut engine = engine_on(root.path(), LearnerConfig::default());
    assert_ne!(lead_at_start(&mut engine, "hao"), "豪");
    let leads = teach_at_start(&mut engine, "hao", "豪");
    assert_eq!(lead_at_start(&mut engine, "hao"), "豪", "{leads:?}");

    assert_eq!(lead_at_start(&mut engine, "haode"), "好的");
    let leads = teach_at_start(&mut engine, "haode", "好得");
    assert_eq!(lead_at_start(&mut engine, "haode"), "好得", "{leads:?}");
}

#[test]
fn a_built_user_word_leads_at_sentence_start() {
    let root = tempfile::tempdir().unwrap();
    let mut engine = engine_on(root.path(), LearnerConfig::default());
    assert_ne!(lead_at_start(&mut engine, "haode"), "豪的");
    let leads: Vec<String> = (0..START_ROUNDS)
        .map(|_| {
            engine.reset();
            build_haode(&mut engine);
            lead_at_start(&mut engine, "haode")
        })
        .collect();
    // 只钉首位文本：建词记的是 `<s> → 豪`、`豪 → 的`，首位可能是两词整句而非用户词本身（spec §13）
    assert_eq!(lead_at_start(&mut engine, "haode"), "豪的", "{leads:?}");
}

#[test]
fn sentence_start_learning_survives_persist_and_reopen() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("learn");
    let config = LearnerConfig::default();
    let mut engine = engine_on(&dir, config);
    let leads = teach_at_start(&mut engine, "hao", "豪");
    assert_eq!(lead_at_start(&mut engine, "hao"), "豪", "{leads:?}");

    engine.reset();
    engine.persist().unwrap();
    let ngram = std::fs::read_to_string(dir.join("ngram.tsv")).unwrap();
    assert!(
        ngram.lines().any(|line| line.starts_with("<s>\t豪\t")),
        "{ngram}"
    );

    let mut reopened = engine_on(&dir, config);
    assert_eq!(lead_at_start(&mut reopened, "hao"), "豪");
}
