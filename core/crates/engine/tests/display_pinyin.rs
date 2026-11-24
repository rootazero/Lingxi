//! 原始按键与显示拼音分离：显示可以解码，上屏必须是原始编码（spec 阶段 B）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::sample_dictionary;
use engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};

fn engine(scheme: &str) -> Engine {
    Engine::new(
        Base::from_dictionary(sample_dictionary()),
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

#[test]
fn xiaohe_displays_decoded_pinyin_but_enter_commits_raw() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "uurufa");
    // 显示：小鹤 uu = shu、ru = ru、fa = fa。
    assert_eq!(engine.display_pinyin(), "shurufa");
    // preedit 仍是原始按键，没有任何解码结果混入。
    let raw: String = frame.preedit.iter().map(|s| s.text.as_str()).collect();
    assert_eq!(raw, "uurufa");
    // Enter 必须原样提交 uurufa，而不是 shurufa。
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("uurufa"));
    assert_eq!(engine.display_pinyin(), "");
}

#[test]
fn xiaohe_unseparated_pairs_keep_display_and_raw_enter() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    assert_eq!(engine.display_pinyin(), "haode");
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("hcde"));
}

#[test]
fn quanpin_display_is_raw() {
    let mut engine = engine("quanpin");
    type_keys(&mut engine, "shurufa");
    assert_eq!(engine.display_pinyin(), "shurufa");
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("shurufa"));
}

#[test]
fn partial_commit_keeps_remaining_keys_raw_for_enter() {
    let mut engine = engine("xiaohe");
    // hcde = 好的；选「好」只提交前两个键，剩下的 de 留在组合里。
    let frame = type_keys(&mut engine, "hcde");
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "好")
        .expect("好 应在候选里");
    let frame = engine.handle(KeyEvent::Select(index as u32));
    assert_eq!(frame.commit, None, "部分选词不上屏");
    // 剩下的键仍是原始编码 de，显示也按原始 de 解码。
    assert_eq!(engine.display_pinyin(), "de");
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("好de"));
}
