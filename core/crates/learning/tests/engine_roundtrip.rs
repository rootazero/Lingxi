//! 真实 `Engine` + 真实 `FileLearner` 的端到端用例（终审 I3）：引擎构造的 `Commit`（部分上屏段 +
//! `joined` + `exists`）→ `FileLearner` 建词与重建 → epoch → 引擎重解析末词 → `persist` → 重开。
//! 两边的单测各自用手搭 `Commit` 或 `FakeLearner`，契约只有这里在真实实现之间验证。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use learning::testkit::{current_table, read_table};
use std::path::Path;

use engine::lexicon::is_user;
use engine::testkit::sample_base_with_lm;
use engine::{
    CandidateKind, Commit, CommittedSegment, Engine, EngineConfig, Frame, InputScheme, JoinedWord,
    KeyEvent, Learner, MaintainOutcome, NoLearner, SegmentSource, TextRef, syllable_id,
};
use learning::{FileLearner, LearnerConfig};

fn engine_on(dir: &Path, config: LearnerConfig) -> Engine {
    engine_on_scheme(dir, config, &InputScheme::QuanPin)
}

fn engine_on_scheme(dir: &Path, config: LearnerConfig, scheme: &InputScheme) -> Engine {
    let learner = FileLearner::open(dir, config);
    Engine::new(sample_base_with_lm(), EngineConfig::new(scheme.clone()))
        .with_learner(Box::new(learner))
}

// Seed a real legacy delta, independently of the new confirmed-expression source.
fn legacy_engine_on(dir: &Path, config: LearnerConfig, scheme: &InputScheme) -> Engine {
    let mut learner = FileLearner::open(dir, config);
    learner.on_commit(&Commit {
        segments: [("豪", "hao"), ("的", "de")]
            .into_iter()
            .map(|(text, name)| CommittedSegment {
                text: text.into(),
                syllables: vec![syllable_id(name).unwrap()],
                source: SegmentSource::Sentence,
                selected: true,
            })
            .collect(),
        context: None,
        joined: Some(JoinedWord {
            text: "豪的".into(),
            syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            exists: false,
        }),
        confirmed: None,
    });
    Engine::new(sample_base_with_lm(), EngineConfig::new(scheme.clone()))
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

/// 确认表达使用 Owned＋私有 token；真实旧用户词仍保留 Static 身份。
fn offers_user_haode(engine: &Engine, frame: &Frame) -> bool {
    frame.candidates.iter().any(|c| {
        (matches!(c.kind, CandidateKind::PersonalExpression { .. })
            || matches!(c.text, TextRef::Static { word_id } if is_user(word_id)))
            && engine.resolve(&c.text) == "豪的"
    })
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let frame = engine.frame();
    let index = texts(engine, &frame)
        .iter()
        .position(|t| t == text)
        .unwrap_or_else(|| panic!("`{text}` not among {:?}", texts(engine, &frame)));
    engine.handle_with_selection_intent(
        KeyEvent::Select(u32::try_from(index).unwrap()),
        engine::SelectionIntent::Explicit,
    )
}

/// 拼选「豪」+「的」：两段显式点选，全覆盖上屏时引擎报 `joined = 豪的, exists = false`。
fn build_haode(engine: &mut Engine) {
    build_haode_with_keys(engine, "haode");
}

fn build_haode_with_keys(engine: &mut Engine, keys: &str) {
    type_keys(engine, keys);
    select_text(engine, "豪");
    let frame = select_text(engine, "的");
    assert_eq!(frame.commit.as_deref(), Some("豪的"));
}

#[test]
fn full_expression_store_reuses_one_new_engine_confirmation_immediately() {
    let root = tempfile::tempdir().unwrap();
    let mut source = String::from("# learning v1 tick=4\n");
    for i in 0..4096 {
        source.push_str(&format!(
            "hao hao hao\t好{}{}\t1\t4\n",
            char::from_u32(0x4e00 + i / 100).unwrap(),
            char::from_u32(0x4e00 + i % 100).unwrap()
        ));
    }
    std::fs::write(current_table(root.path(), "expressions-v1.tsv"), source).unwrap();
    let mut engine = engine_on(root.path(), LearnerConfig::default());
    build_haode(&mut engine);
    let frame = type_keys(&mut engine, "haode");
    assert!(
        offers_user_haode(&engine, &frame),
        "one confirmation must be reusable at full capacity"
    );
    engine.persist().unwrap();
    let source = read_table(root.path(), "expressions-v1.tsv");
    assert_eq!(source.lines().skip(1).count(), 4096);
    let reopened = FileLearner::open(root.path(), LearnerConfig::default());
    assert_eq!(
        reopened.personal_expressions(&[syllable_id("hao").unwrap(), syllable_id("de").unwrap()])
            [0]
        .text,
        "豪的"
    );
}

#[test]
fn both_schemes_reopen_a_new_word_with_the_same_user_identity() {
    let root = tempfile::tempdir().unwrap();
    for (scheme, keys) in [
        (InputScheme::QuanPin, "haode"),
        (InputScheme::by_name("xiaohe").unwrap(), "hcde"),
    ] {
        let dir = root.path().join(scheme.canonical_name().unwrap());
        let mut engine = engine_on_scheme(&dir, LearnerConfig::default(), &scheme);
        build_haode_with_keys(&mut engine, keys);
        let frame = type_keys(&mut engine, keys);
        assert!(
            offers_user_haode(&engine, &frame),
            "{}",
            scheme.canonical_name().unwrap()
        );
        let index = texts(&engine, &frame)
            .iter()
            .position(|text| text == "豪的")
            .unwrap();
        assert!(
            matches!(
                frame.candidates[index].kind,
                CandidateKind::PersonalExpression { .. }
            ) && matches!(frame.candidates[index].text, TextRef::Owned(_))
        );
        engine.handle(KeyEvent::Escape);
        engine.persist().unwrap();
        let words = read_table(dir.as_ref(), "expressions-v1.tsv");
        assert!(
            words.lines().any(|line| line.starts_with("hao de\t豪的\t")),
            "{words}"
        );

        let mut reopened = engine_on_scheme(&dir, LearnerConfig::default(), &scheme);
        let frame = type_keys(&mut reopened, keys);
        assert!(
            offers_user_haode(&reopened, &frame),
            "{}",
            scheme.canonical_name().unwrap()
        );
        select_text(&mut reopened, "豪的");
        let last = reopened.last_commit().unwrap();
        assert!(is_user(last.id));
        assert_eq!((last.text.as_str(), last.syllables.len()), ("豪的", 2));
    }
}

/// Complete expression recall must not insert a learned prefix into a longer input.
fn assert_user_word_is_offered(engine: &mut Engine) {
    let mut cold = Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    type_keys(&mut cold, "haodeni");
    let longer = type_keys(engine, "haodeni");
    assert!(!offers_user_haode(engine, &longer));
    assert_eq!(
        engine.candidates(0, usize::MAX),
        cold.candidates(0, usize::MAX)
    );
    assert_eq!(engine.current_selection_preference(), None);
    engine.handle(KeyEvent::Escape);
    let frame = type_keys(engine, "haode");
    assert!(offers_user_haode(engine, &frame));
    let candidate = frame
        .candidates
        .iter()
        .find(|c| engine.resolve(&c.text) == "豪的")
        .unwrap();
    assert_eq!(candidate.key_span, 5);
    engine.handle(KeyEvent::Escape);
}

/// The selected personal expression still resolves after an unrelated commit.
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
    assert_user_word_is_offered(&mut engine);
    assert_last_word_is_user(&mut engine);

    engine.reset();
    assert!(engine.persist_hint(), "reset with unsaved learning");
    engine.persist().unwrap();
    assert!(!engine.persist_hint());
    let words = read_table(dir.as_ref(), "expressions-v1.tsv");
    assert!(
        words.lines().any(|line| line.starts_with("hao de\t豪的\t")),
        "{words}"
    );

    let mut reopened = engine_on(&dir, config);
    assert_user_word_is_offered(&mut reopened);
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
    let mut engine = legacy_engine_on(root.path(), config, &InputScheme::QuanPin);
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
fn component_selections_save_expression_without_establishing_a_whole_habit() {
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
    assert_eq!(lead_at_start(&mut engine, "haode"), "好的", "{leads:?}");
    let frame = type_keys(&mut engine, "haode");
    assert!(offers_user_haode(&engine, &frame));
    assert_eq!(
        engine.current_selection_preference(),
        None,
        "the component votes do not create a whole-expression vote"
    );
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
    let ngram = read_table(dir.as_ref(), "ngram.tsv");
    assert!(
        ngram.lines().any(|line| line.starts_with("<s>\t豪\t")),
        "{ngram}"
    );

    let mut reopened = engine_on(&dir, config);
    assert_eq!(lead_at_start(&mut reopened, "hao"), "豪");
}

fn saved_expression_uses(dir: &Path, text: &str) -> u32 {
    FileLearner::open(dir, LearnerConfig::default())
        .personal_expressions(&[syllable_id("hao").unwrap(), syllable_id("de").unwrap()])
        .into_iter()
        .find(|r| r.text == text)
        .unwrap()
        .uses
}

fn saved_heat(dir: &Path, text: &str) -> f32 {
    let counts = read_table(dir, "counts.tsv");
    counts
        .lines()
        .filter_map(|line| {
            let mut fields = line.split('\t');
            (fields.next() == Some(text)).then(|| fields.next().unwrap().parse().unwrap())
        })
        .next()
        .unwrap_or_else(|| panic!("{text} is absent from counts.tsv: {counts}"))
}

#[test]
fn promoted_word_survives_persist_reopen() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig::default();
    for (scheme, keys) in [
        (InputScheme::QuanPin, "haode"),
        (InputScheme::by_name("xiaohe").unwrap(), "hcde"),
    ] {
        let dir = root.path().join(scheme.canonical_name().unwrap());
        let mut engine = engine_on_scheme(&dir, config, &scheme);
        for _ in 0..START_ROUNDS {
            engine.reset();
            build_haode_with_keys(&mut engine, keys);
        }
        engine.reset();
        engine.persist().unwrap();
        let component_uses = saved_expression_uses(&dir, "豪的");
        let before_ngram = read_table(dir.as_ref(), "ngram.tsv");
        assert!(
            !before_ngram
                .lines()
                .any(|line| line.starts_with("<s>\t豪的\t"))
        );
        // Whole-expression establishment requires two actual whole selections, not component votes.
        for _ in 0..2 {
            select_at_start(&mut engine, keys, "豪的");
        }
        engine.reset();
        engine.persist().unwrap();
        let before = saved_expression_uses(&dir, "豪的");
        assert_eq!(before, component_uses + 2);

        let frame = type_keys(&mut engine, keys);
        assert_eq!(
            texts(&engine, &frame)[0],
            "豪的",
            "{}",
            scheme.canonical_name().unwrap()
        );
        assert!(
            matches!(
                frame.candidates[0].kind,
                CandidateKind::PersonalExpression { .. }
            ) && matches!(frame.candidates[0].text, TextRef::Owned(_))
        );
        assert_eq!(
            engine.handle(KeyEvent::Space).commit.as_deref(),
            Some("豪的")
        );
        let last = engine.last_commit().unwrap();
        assert_eq!((last.text.as_str(), last.syllables.len()), ("豪的", 2));
        engine.persist().unwrap();
        assert_eq!(saved_expression_uses(&dir, "豪的"), before + 1);
        let ngram = read_table(dir.as_ref(), "ngram.tsv");
        assert!(ngram.lines().any(|line| line == "<s>\t豪的\t3"), "{ngram}");

        let mut reopened = engine_on_scheme(&dir, config, &scheme);
        let frame = type_keys(&mut reopened, keys);
        assert_eq!(texts(&reopened, &frame)[0], "豪的");
        assert!(
            matches!(
                frame.candidates[0].kind,
                CandidateKind::PersonalExpression { .. }
            ) && matches!(frame.candidates[0].text, TextRef::Owned(_))
        );
        reopened.handle(KeyEvent::Space);
        let last = reopened.last_commit().unwrap();
        assert_eq!(last.text, "豪的");
        assert_eq!(
            last.syllables,
            [
                engine::syllable_id("hao").unwrap(),
                engine::syllable_id("de").unwrap()
            ]
        );
    }
}

#[test]
fn hidden_word_requires_manual_rejoin_before_promotion() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        heat_half_life: 1.0,
        ..LearnerConfig::default()
    };
    let mut engine = legacy_engine_on(root.path(), config, &InputScheme::QuanPin);
    for keys in ["wo", "wo", "wo", "wo", "wo", "ni"] {
        type_keys(&mut engine, keys);
        engine.handle(KeyEvent::Space);
    }
    engine.persist().unwrap();
    let frame = type_keys(&mut engine, "haode");
    assert!(!offers_user_haode(&engine, &frame));
    engine.handle(KeyEvent::Escape);

    build_haode(&mut engine);
    let frame = type_keys(&mut engine, "haode");
    assert!(offers_user_haode(&engine, &frame));
    let index = texts(&engine, &frame)
        .iter()
        .position(|text| text == "豪的")
        .unwrap();
    assert!(
        matches!(
            frame.candidates[index].kind,
            CandidateKind::PersonalExpression { .. }
        ) && matches!(frame.candidates[index].text, TextRef::Owned(_))
    );
}

#[test]
fn maintain_preserves_promoted_identity_learning_and_last_word_in_both_schemes() {
    let root = tempfile::tempdir().unwrap();
    for (scheme, keys) in [
        (InputScheme::QuanPin, "haode"),
        (InputScheme::by_name("xiaohe").unwrap(), "hcde"),
    ] {
        let dir = root.path().join(scheme.canonical_name().unwrap());
        let mut engine = legacy_engine_on(&dir, LearnerConfig::default(), &scheme);
        let frame = type_keys(&mut engine, keys);
        assert!(offers_user_haode(&engine, &frame), "next input sees delta");
        let candidate = frame
            .candidates
            .iter()
            .find(|c| engine.resolve(&c.text) == "豪的")
            .unwrap()
            .text
            .clone();
        assert!(
            matches!(candidate, TextRef::Static { word_id } if word_id & engine::lexicon::DELTA_USER_TAG != 0)
        );
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Deferred);
        assert_eq!(engine.resolve(&candidate), "豪的");
        select_text(&mut engine, "豪的");
        let last = engine.last_commit().unwrap().clone();
        assert_eq!(last.text, "豪的");
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Merged);
        let merged = engine.last_commit().unwrap().clone();
        assert_eq!(
            (&merged.text, &merged.syllables),
            (&last.text, &last.syllables)
        );
        assert_ne!(merged.id, last.id);
        assert!(is_user(merged.id));
        assert_eq!(
            engine.resolve(&TextRef::Static { word_id: merged.id }),
            "豪的"
        );
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Unchanged);
        assert_eq!(engine.last_commit().unwrap(), &merged);
        assert!(!dir.exists(), "handle and maintain must not write files");
        engine.persist().unwrap();
        let before = saved_heat(&dir, "豪的");
        let frame = type_keys(&mut engine, keys);
        assert!(offers_user_haode(&engine, &frame));
        select_text(&mut engine, "豪的");
        engine.persist().unwrap();
        assert!(saved_heat(&dir, "豪的") > before + 1.0);
        let ngram = read_table(dir.as_ref(), "ngram.tsv");
        assert!(ngram.lines().any(|line| line == "豪的\t豪的\t1"), "{ngram}");
    }
}

#[test]
fn maintain_without_learning_is_unchanged_and_preserves_frames() {
    for learner in [false, true] {
        let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
        if learner {
            engine = engine.with_learner(Box::new(NoLearner));
        }
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Unchanged);
        let frame = type_keys(&mut engine, "haode");
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Deferred);
        assert_eq!(engine.frame(), frame);
        engine.handle(KeyEvent::Escape);
        assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Unchanged);
    }
}

#[test]
fn mid_composition_legacy_id_survives_persist_then_new_expression_uses_its_own_identity() {
    let root = tempfile::tempdir().unwrap();
    let config = LearnerConfig {
        heat_half_life: 1.0,
        ..LearnerConfig::default()
    };
    let mut engine = legacy_engine_on(root.path(), config, &InputScheme::QuanPin);
    for keys in ["wo", "wo", "wo", "wo", "wo", "ni"] {
        type_keys(&mut engine, keys);
        engine.handle(KeyEvent::Space);
    }
    let frame = type_keys(&mut engine, "haode");
    let old = frame
        .candidates
        .iter()
        .find(|c| engine.resolve(&c.text) == "豪的")
        .unwrap()
        .text
        .clone();
    assert!(
        matches!(old, TextRef::Static { word_id } if word_id & engine::lexicon::DELTA_USER_TAG != 0)
    );
    engine.persist().unwrap();
    assert_eq!(engine.resolve(&old), "豪的");
    assert_eq!(engine.maintain().unwrap(), MaintainOutcome::Deferred);
    assert_eq!(engine.frame(), frame);
    engine.handle(KeyEvent::Escape);
    assert_eq!(
        engine.resolve(&old),
        "",
        "hidden only after clearing composition"
    );
    // 旧合成结束后，新确认表达使用派生身份，不接管旧词的增量槽。
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪");
    select_text(&mut engine, "的");
    let frame = type_keys(&mut engine, "haode");
    assert!(offers_user_haode(&engine, &frame));
    let new = frame
        .candidates
        .iter()
        .find(|c| engine.resolve(&c.text) == "豪的")
        .unwrap()
        .text
        .clone();
    assert_ne!(
        new, old,
        "new expressions do not reuse legacy delta identities"
    );
    assert_eq!(engine.resolve(&new), "豪的");
    select_text(&mut engine, "豪的");
    assert_eq!(engine.last_commit().unwrap().text, "豪的");
}
