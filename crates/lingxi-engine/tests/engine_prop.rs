//! 任意事件流不 panic，且 preedit 长度恒等于按键数、候选覆盖不超过按键数。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use proptest::prelude::*;

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn event() -> impl Strategy<Value = KeyEvent> {
    prop_oneof![
        any::<u8>().prop_map(KeyEvent::Char),
        Just(KeyEvent::Backspace),
        Just(KeyEvent::Escape),
        Just(KeyEvent::Space),
        Just(KeyEvent::Enter),
        (0u16..8).prop_map(KeyEvent::Select),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn never_panics_and_keeps_invariants(events in prop::collection::vec(event(), 0..80), xiaohe in any::<bool>()) {
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let mut engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::new(scheme));
        for event in events {
            let frame = engine.handle(event);
            let preedit_len: usize = frame.preedit.iter().map(|s| s.text.len()).sum();
            prop_assert_eq!(preedit_len, engine.keys().len());
            prop_assert!(engine.keys().len() <= 48);
            prop_assert!(frame.candidates.len() <= 64);
            prop_assert!(frame.candidates.iter().all(|c| usize::from(c.key_span) <= engine.keys().len()));
        }
    }
}
