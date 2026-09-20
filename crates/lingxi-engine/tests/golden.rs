//! 样例词库（可选样例语言模型）上的端到端黄金用例（spec §11.1）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::testkit::{sample_base_with_lm, sample_dictionary};
use lingxi_engine::{
    Base, CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, PreeditKind,
    PreeditSegment, TextRef,
};

fn engine(scheme: &str) -> Engine {
    Engine::new(
        Base::from_dictionary(sample_dictionary()),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
}

fn engine_lm(scheme: &str) -> Engine {
    Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts<'a>(engine: &'a Engine, frame: &'a Frame) -> Vec<&'a str> {
    frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect()
}

fn preedit(frame: &Frame) -> Vec<(&str, PreeditKind)> {
    frame
        .preedit
        .iter()
        .map(|s| (s.text.as_str(), s.kind))
        .collect()
}

#[test]
fn xiaohe_hcde_gives_haode() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hcde");
    assert_eq!(
        texts(&engine, &frame),
        ["好的", "好得", "好", "号", "豪", "浩", "耗"]
    );
    assert_eq!(frame.candidates[0].key_span, 4);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert!(matches!(frame.candidates[0].text, TextRef::Static { .. }));
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]
    );
    assert!(!frame.has_more && !frame.truncated && frame.commit.is_none());
}

#[test]
fn quanpin_nihao() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nihao");
    assert_eq!(texts(&engine, &frame), ["你好", "你", "泥"]);
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("ni", PreeditKind::Pending), ("hao", PreeditKind::Pending)]
    );
}

#[test]
fn quanpin_xian_exact_tier_first() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xian");
    assert_eq!(
        texts(&engine, &frame),
        ["先", "西安", "线", "想", "西", "行"]
    );
    let xian = &frame.candidates[1];
    assert_eq!(xian.key_span, 4);
    assert_eq!(xian.kind, CandidateKind::Word);
}

#[test]
fn apostrophe_forces_the_split() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xi'an");
    assert_eq!(texts(&engine, &frame)[0], "西安");
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(
        preedit(&frame),
        [("xi'", PreeditKind::Pending), ("an", PreeditKind::Pending)]
    );
}

#[test]
fn apostrophe_between_words_stays_with_the_previous_syllable() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "wo'ai");
    assert_eq!(texts(&engine, &frame)[0], "我爱");
    assert_eq!(
        preedit(&frame),
        [("wo'", PreeditKind::Pending), ("ai", PreeditKind::Pending)]
    );
}

#[test]
fn backspace_keeps_partial_matches() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(texts(&engine, &frame)[0], "好的");
    assert_eq!(frame.candidates[0].key_span, 3);
    assert_eq!(
        preedit(&frame),
        [("hc", PreeditKind::Pending), ("d", PreeditKind::Pending)]
    );
}

#[test]
fn single_syllable_candidates_are_chars_and_paging_matches() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert!(
        frame
            .candidates
            .iter()
            .all(|c| c.kind == CandidateKind::Char)
    );
    assert_eq!(engine.candidates(1, 2), frame.candidates[1..3].to_vec());
    assert!(engine.candidates(10, 5).is_empty());
}

#[test]
fn unreadable_keys_become_a_raw_candidate() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "iu");
    assert_eq!(texts(&engine, &frame), ["iu"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Raw);
    // 词图对每个不可解释的按键各起一条占位弧（lattice::arcs::placeholder，每条恰好一键），
    // sentence::Bound 逐弧记录，build_preedit 逐 bound 出段：连续 Raw 键当前不合并成一段。
    assert_eq!(
        frame.preedit,
        vec![
            PreeditSegment {
                text: "i".into(),
                kind: PreeditKind::Raw
            },
            PreeditSegment {
                text: "u".into(),
                kind: PreeditKind::Raw
            }
        ]
    );
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("iu"));
    assert!(engine.predictions(3).is_empty());
}

#[test]
fn language_model_flips_woxian() {
    let mut with = engine_lm("quanpin");
    let frame = type_keys(&mut with, "woxian");
    assert_eq!(texts(&with, &frame)[0], "我线");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert_eq!(frame.candidates[0].key_span, 6);
    assert!(matches!(frame.candidates[0].text, TextRef::Owned(_)));
    let mut without = engine("quanpin");
    let frame = type_keys(&mut without, "woxian");
    assert_eq!(texts(&without, &frame)[0], "我先");
}

#[test]
fn sentence_woaibeijing_and_preedit_follows_best_path() {
    let mut engine = engine_lm("quanpin");
    let frame = type_keys(&mut engine, "woaibeijing");
    assert_eq!(texts(&engine, &frame)[0], "我爱北京");
    assert_eq!(
        preedit(&frame),
        [
            ("wo", PreeditKind::Pending),
            ("ai", PreeditKind::Pending),
            ("bei", PreeditKind::Pending),
            ("jing", PreeditKind::Pending)
        ]
    );
    assert_eq!(texts(&engine, &frame)[1], "我");
}

#[test]
fn partial_commit_then_space_commits_whole_text() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    let frame = engine.handle(KeyEvent::Select(1)); // 你
    assert!(frame.commit.is_none());
    assert_eq!(engine.segment_count(), 1);
    assert_eq!(engine.keys(), b"hao");
    assert_eq!(
        preedit(&frame),
        [
            ("你", PreeditKind::Committed),
            ("hao", PreeditKind::Pending)
        ]
    );
    // 精确层 5 个 hao 同音字之后是简拼层：h 作声母简拼命中「行」的 hang 读音（跟
    // `quanpin_xian_exact_tier_first` 里 x 简拼命中「行」的 xing 读音是同一机制，见
    // candidates/prefix.rs 的 `exact_tier_precedes_abbreviated_matches`）。
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗", "行"]);
    assert_eq!(frame.candidates[0].key_span, 3);
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
    assert_eq!(engine.segment_count(), 0);
}

#[test]
fn backspace_restores_the_segment() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(1));
    for _ in 0..3 {
        engine.handle(KeyEvent::Backspace);
    }
    assert!(engine.keys().is_empty() && engine.segment_count() == 1);
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"ni");
    assert_eq!(engine.segment_count(), 0);
    assert_eq!(preedit(&frame), [("ni", PreeditKind::Pending)]);
    assert_eq!(texts(&engine, &frame)[0], "你");
    let frame = engine.handle(KeyEvent::Backspace);
    let frame2 = engine.handle(KeyEvent::Backspace);
    assert_eq!(frame.preedit.len(), 1);
    assert!(frame2.preedit.is_empty() && frame2.commit.is_none());
}

#[test]
fn enter_commits_segments_plus_raw_keys() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "nihao");
    engine.handle(KeyEvent::Select(1));
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("你hao"));
    assert!(engine.keys().is_empty() && engine.segment_count() == 0);
    assert!(engine.predictions(3).is_empty());
    assert!(engine.handle(KeyEvent::Enter).commit.is_none());
}

#[test]
fn predictions_follow_last_commit_escape_keeps_it_reset_clears_it() {
    let mut engine = engine_lm("quanpin");
    type_keys(&mut engine, "wo");
    let frame = engine.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("我"));
    let top3 = engine.predictions(3);
    let predicted: Vec<&str> = top3.iter().map(|c| engine.resolve(&c.text)).collect();
    assert_eq!(predicted, ["线", "是", "爱"]);
    assert!(engine.predictions(3).iter().all(|c| c.key_span == 0));
    // 上下文延续到下一次合成：我→爱 命中 bigram
    let frame = type_keys(&mut engine, "ai");
    assert_eq!(texts(&engine, &frame)[0], "爱");
    engine.handle(KeyEvent::Escape);
    assert!(engine.keys().is_empty());
    assert_eq!(engine.predictions(1).len(), 1);
    engine.reset();
    assert!(engine.predictions(1).is_empty());
}

#[test]
fn select_out_of_range_and_space_without_candidates_echo() {
    let mut engine = engine("xiaohe");
    let before = type_keys(&mut engine, "hc");
    assert_eq!(engine.handle(KeyEvent::Select(50)), before);
    engine.handle(KeyEvent::Escape);
    let empty = engine.handle(KeyEvent::Space);
    assert_eq!(empty, Frame::default());
}

#[test]
fn no_language_model_still_converts_sentences() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "woshizhongguo");
    assert_eq!(texts(&engine, &frame)[0], "我是中国");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
    assert!(engine.predictions(3).is_empty());
}
