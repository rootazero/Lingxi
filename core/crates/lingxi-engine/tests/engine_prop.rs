//! 任意事件流不 panic，且 Frame 自洽：Pending/Raw 段的字节数 == 剩余键数，Committed 段数
//! == 已上屏段数，键数 ≤ 48，候选 ≤ 64 且覆盖 ≤ 剩余键数，commit 文本非空；键非空时首位候选
//! 存在且覆盖全部剩余键。补全候选的覆盖恰为剩余键数；一半用例先打 zhonghua 以触发补全。
//! 纠错与模糊音开关随机。学习层随机挂或不挂（FakeLearner 带两个用户词与权重）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::testkit::{
    FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary,
};
use lingxi_engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, PreeditKind,
};
use lingxi_pinyin::FUZZY_RULES;
use proptest::prelude::*;

fn event() -> impl Strategy<Value = KeyEvent> {
    prop_oneof![
        6 => (97u8..=122).prop_map(KeyEvent::Char),
        1 => any::<u8>().prop_map(KeyEvent::Char),
        2 => Just(KeyEvent::Backspace),
        1 => Just(KeyEvent::Escape),
        2 => Just(KeyEvent::Space),
        1 => Just(KeyEvent::Enter),
        2 => (0u16..8).prop_map(KeyEvent::Select),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn never_panics_and_keeps_invariants(
        events in prop::collection::vec(event(), 0..80),
        xiaohe in any::<bool>(),
        with_lm in any::<bool>(),
        seeded in any::<bool>(),
        spelling in any::<bool>(),
        learner in any::<bool>(),
    ) {
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let base = if with_lm { sample_base_with_lm() } else { Base::from_dictionary(sample_dictionary()) };
        let mut config = EngineConfig::new(scheme);
        if spelling {
            // 纠错与全部 11 条模糊音都开：边最多的情形
            config.set("correction_enabled", "1").unwrap();
            for rule in FUZZY_RULES {
                config.set(&format!("fuzzy_{}", rule.name()), "1").unwrap();
            }
        }
        let mut engine = Engine::new(base, config);
        if learner {
            engine = engine.with_learner(Box::new(FakeLearner {
                user: Some(user_dictionary(&[("豪的", "hao de"), ("好哒", "hao da")])),
                weights: std::collections::HashMap::from([("豪的".to_string(), 1.0)]),
                ..FakeLearner::default()
            }));
        }
        // seeded：先打 zhonghua（全拼能触发词补全），再接随机事件
        let prefix: &[u8] = if seeded && !xiaohe { b"zhonghua" } else { b"" };
        let seed = prefix.iter().map(|&k| KeyEvent::Char(k));
        for event in seed.chain(events) {
            let frame = engine.handle(event);
            let pending: usize = frame
                .preedit
                .iter()
                .filter(|s| s.kind != PreeditKind::Committed)
                .map(|s| s.text.len())
                .sum();
            let committed = frame.preedit.iter().filter(|s| s.kind == PreeditKind::Committed).count();
            prop_assert_eq!(pending, engine.keys().len());
            prop_assert_eq!(committed, engine.segment_count());
            prop_assert!(engine.keys().len() <= 48);
            prop_assert!(frame.candidates.len() <= 64);
            prop_assert!(frame.candidates.iter().all(|c| usize::from(c.key_span) <= engine.keys().len()));
            prop_assert!(frame
                .candidates
                .iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .all(|c| usize::from(c.key_span) == engine.keys().len()));
            if !engine.keys().is_empty() {
                let first = frame.candidates.first();
                prop_assert!(first.is_some());
                prop_assert_eq!(usize::from(first.unwrap().key_span), engine.keys().len());
            }
            if let Some(commit) = &frame.commit {
                prop_assert!(!commit.is_empty());
                prop_assert!(engine.keys().is_empty() && engine.segment_count() == 0);
            }
            prop_assert!(engine.predictions(5).len() <= 5);
            // 事件流里没有 reset，FakeLearner 也不提示：落盘提示始终为假
            prop_assert!(!frame.persist_hint);
            let _ = engine.candidates(3, 7);
        }
    }
}
