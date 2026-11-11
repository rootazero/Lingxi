//! Explicit acceptance against the unchanged release dictionaries.
//! Run with LINGXI_L1_RESOURCES and --ignored; these files are not bundled in unit fixtures.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;

use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};

fn engine() -> Engine {
    let root = PathBuf::from(
        std::env::var_os("LINGXI_L1_RESOURCES").expect("set LINGXI_L1_RESOURCES explicitly"),
    );
    Engine::new(
        Base::open_with_domain(&root.join("base.lx"), Some(&root.join("domain.lx"))).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
}

#[test]
#[ignore = "requires the full base.lx and domain.lx release resources"]
fn production_sentence_first() {
    let mut engine = engine();
    for &key in b"xiangquzijieshangban" {
        engine.handle(KeyEvent::Char(key));
    }
    assert_eq!(
        engine.resolve(&engine.frame().candidates[0].text),
        "想去字节上班"
    );
}

#[test]
#[ignore = "requires the full base.lx and domain.lx release resources"]
fn production_correct_input_and_edit_recall() {
    let mut engine = engine();
    for (keys, expected) in [
        ("zhongg", "中国"),
        ("zhongguo", "中国"),
        ("nihao", "你好"),
        ("woaibeijing", "我爱北京"),
    ] {
        engine.reset();
        for key in keys.bytes() {
            engine.handle(KeyEvent::Char(key));
        }
        assert_eq!(
            engine.resolve(&engine.frame().candidates[0].text),
            expected,
            "{keys}"
        );
    }
    for keys in ["zhobgguo", "zhognguo", "zhonggguo", "zhonguo", "zhongguoo"] {
        engine.reset();
        for key in keys.bytes() {
            engine.handle(KeyEvent::Char(key));
        }
        assert!(
            engine
                .candidates(0, 64)
                .iter()
                .any(|candidate| engine.resolve(&candidate.text) == "中国"),
            "{keys}"
        );
    }
}
