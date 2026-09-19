//! 样例词库上的端到端黄金用例（spec 11.1）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::{
    Base, CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, PreeditKind,
};

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn engine(scheme: &str) -> Engine {
    Engine::new(
        Base::from_tsv(SAMPLE).unwrap(),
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

fn preedit(frame: &Frame) -> Vec<&str> {
    frame.preedit.iter().map(|s| s.text.as_str()).collect()
}

#[test]
fn xiaohe_hcde_gives_haode() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hcde");
    let texts = texts(&engine, &frame);
    assert_eq!(&texts[..2], ["好的", "好得"]);
    assert!(texts.contains(&"好"));
    assert_eq!(frame.candidates[0].key_span, 4);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(preedit(&frame), ["hc", "de"]);
    assert!(frame.preedit.iter().all(|s| s.kind == PreeditKind::Pending));
    assert!(!frame.has_more && !frame.truncated && frame.commit.is_none());
}

#[test]
fn quanpin_nihao() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nihao");
    assert_eq!(texts(&engine, &frame), ["你好", "你", "泥"]);
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(preedit(&frame), ["ni", "hao"]);
}

#[test]
fn quanpin_xian_keeps_both_splits() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xian");
    let texts = texts(&engine, &frame);
    assert_eq!(texts[0], "先");
    assert!(texts.contains(&"西安"));
    assert!(texts.contains(&"想"));
    let xian = frame
        .candidates
        .iter()
        .find(|c| engine.resolve(&c.text) == "西安")
        .unwrap();
    assert_eq!(xian.key_span, 4);
    assert_eq!(xian.kind, CandidateKind::Word);
}

#[test]
fn apostrophe_forces_the_split() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xi'an");
    assert_eq!(texts(&engine, &frame)[0], "西安");
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(preedit(&frame), ["xi'", "an"]);
}

#[test]
fn backspace_keeps_partial_matches() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(texts(&engine, &frame)[0], "好的");
    assert_eq!(frame.candidates[0].key_span, 3);
    assert_eq!(preedit(&frame), ["hc", "d"]);
}

#[test]
fn single_syllable_candidates_are_chars() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert!(
        frame
            .candidates
            .iter()
            .all(|c| c.kind == CandidateKind::Char)
    );
}

#[test]
fn paging_returns_the_same_order() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    let page = engine.candidates(1, 2);
    assert_eq!(page, frame.candidates[1..3].to_vec());
    assert!(engine.candidates(10, 5).is_empty());
}

#[test]
fn unreadable_keys_show_raw_preedit() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "iu");
    assert!(frame.candidates.is_empty());
    assert_eq!(
        frame.preedit,
        vec![lingxi_engine::PreeditSegment {
            text: "iu".into(),
            kind: PreeditKind::Raw
        }]
    );
}
