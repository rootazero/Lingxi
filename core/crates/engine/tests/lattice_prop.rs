//! 增量正确性：逐键 push 得到的词图 == 一次 rebuild；push 多键再 pop 回来 == 短序列的词图。
//! 纠错边与模糊边只依赖本边覆盖的按键（spec §7.1），所以开关任意组合下不变量都成立。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::lattice::Lattice;
use engine::scorer::{Context, Scorer};
use engine::testkit::sample_base_with_lm;
use engine::{EngineConfig, InputScheme};
use pinyin::FUZZY_RULES;
use proptest::prelude::*;

fn keys() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(prop_oneof![9 => 97u8..=122, 1 => Just(b'\'')], 0..12)
}

/// 纠错与模糊音显式开关（覆盖双拼开纠错、全拼关纠错）；模糊音开时 11 条全开。
fn config_for(scheme: InputScheme, correction: bool, fuzzy: bool) -> EngineConfig {
    let mut config = EngineConfig::new(scheme);
    config.correction_enabled = correction;
    for rule in FUZZY_RULES {
        config.fuzzy = config.fuzzy.with(rule, fuzzy);
    }
    config
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    #[test]
    fn incremental_equals_rebuild(
        a in keys(),
        b in keys(),
        xiaohe in any::<bool>(),
        correction in any::<bool>(),
        fuzzy in any::<bool>(),
    ) {
        let base = sample_base_with_lm();
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let config = config_for(scheme, correction, fuzzy);
        let scorer = Scorer::for_base(&base, &config);
        let mut incremental = Lattice::new(Context::Start);
        let full: Vec<u8> = a.iter().chain(b.iter()).copied().collect();
        for end in 1..=full.len() {
            incremental.push_key(&scorer, &config, &full[..end]);
        }
        let mut rebuilt = Lattice::new(Context::Start);
        rebuilt.rebuild(&scorer, &config, &full, Context::Start);
        prop_assert_eq!(&incremental, &rebuilt);
        for _ in 0..b.len() {
            incremental.pop_key();
        }
        let mut short = Lattice::new(Context::Start);
        short.rebuild(&scorer, &config, &a, Context::Start);
        prop_assert_eq!(&incremental, &short);
        prop_assert_eq!(incremental.key_count(), a.len());
        if !a.is_empty() {
            let best = incremental.best_traces(1);
            prop_assert_eq!(best.len(), 1);
            prop_assert_eq!(best[0].arcs.last().unwrap().end, a.len());
            prop_assert_eq!(best[0].arcs.first().unwrap().start, 0);

            let traces = incremental.best_traces(usize::MAX);
            let corrected = traces.iter().filter(|trace| trace.correction != 0).count();
            prop_assert!(traces.len() - corrected <= config.beam_width.saturating_mul(2));
            prop_assert!(corrected <= 4);
            prop_assert!(traces.iter().all(|trace| trace.correction <= 1));
        }
    }
}
