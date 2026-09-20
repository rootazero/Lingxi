//! 增量正确性：逐键 push 得到的词图 == 一次 rebuild；push 多键再 pop 回来 == 短序列的词图。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::lattice::Lattice;
use lingxi_engine::scorer::Context;
use lingxi_engine::testkit::sample_base_with_lm;
use lingxi_engine::{EngineConfig, InputScheme};
use proptest::prelude::*;

fn keys() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(prop_oneof![9 => 97u8..=122, 1 => Just(b'\'')], 0..12)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    #[test]
    fn incremental_equals_rebuild(a in keys(), b in keys(), xiaohe in any::<bool>()) {
        let base = sample_base_with_lm();
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let config = EngineConfig::new(scheme);
        let mut incremental = Lattice::new(Context::Start);
        let full: Vec<u8> = a.iter().chain(b.iter()).copied().collect();
        for end in 1..=full.len() {
            incremental.push_key(&base, &config, &full[..end]);
        }
        let mut rebuilt = Lattice::new(Context::Start);
        rebuilt.rebuild(&base, &config, &full, Context::Start);
        prop_assert_eq!(&incremental, &rebuilt);
        for _ in 0..b.len() {
            incremental.pop_key();
        }
        let mut short = Lattice::new(Context::Start);
        short.rebuild(&base, &config, &a, Context::Start);
        prop_assert_eq!(&incremental, &short);
        prop_assert_eq!(incremental.key_count(), a.len());
        if !a.is_empty() {
            let best = incremental.best_traces(1);
            prop_assert_eq!(best.len(), 1);
            prop_assert_eq!(best[0].arcs.last().unwrap().end, a.len());
            prop_assert_eq!(best[0].arcs.first().unwrap().start, 0);
        }
    }
}
