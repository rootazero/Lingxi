//! Opt-in core-only latency probe over production dictionaries and the complete stroke table.
//! LINGXI_L1_RESOURCES=/absolute/core/data/out cargo test -p engine --release
//!   --test auxiliary_latency -- --ignored --nocapture
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::hint::black_box;
use std::path::PathBuf;
use std::time::Instant;

use engine::{
    AuxiliaryConfig, AuxiliaryIndex, AuxiliaryWordRule, Base, Engine, EngineConfig, InputScheme,
    KeyEvent,
};

#[test]
#[ignore = "requires full release dictionaries and aux-strokes.tsv; reports core timing only"]
fn production_auxiliary_latency_percentiles() {
    let root =
        PathBuf::from(std::env::var_os("LINGXI_L1_RESOURCES").expect("set release resource path"));
    let mut engine = Engine::new(
        Base::open_with_domain(&root.join("base.lx"), Some(&root.join("domain.lx"))).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.set_auxiliary_index(Some(
        AuxiliaryIndex::parse(
            &std::fs::read_to_string(root.join("aux-strokes.tsv")).unwrap(),
            AuxiliaryWordRule::Stroke,
        )
        .unwrap(),
    ));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            show_annotations: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    for round in 0..3 {
        let mut l1 = Vec::new();
        let mut auxiliary = Vec::new();
        for sample in 0..120 {
            for keys in ["hao", "nihao", "zhongguo", "xiangquzijieshangban"] {
                engine.reset();
                for key in keys.bytes() {
                    let start = Instant::now();
                    black_box(engine.handle(KeyEvent::Char(key)));
                    if sample >= 20 {
                        l1.push(start.elapsed().as_nanos());
                    }
                }
                assert!(engine.can_accept_input_key(b';'));
                let frame = engine.frame();
                let code = frame
                    .candidates
                    .iter()
                    .find_map(|candidate| {
                        engine.auxiliary_annotation(engine.resolve(&candidate.text))
                    })
                    .expect("at least one coded production candidate");
                for key in std::iter::once(b';').chain(code.bytes()) {
                    let start = Instant::now();
                    black_box(engine.handle(KeyEvent::Char(key)));
                    if sample >= 20 {
                        auxiliary.push(start.elapsed().as_nanos());
                    }
                }
                assert!(!engine.frame().candidates.is_empty());
            }
        }
        for (label, mut values) in [("l1_handle", l1), ("auxiliary_handle", auxiliary)] {
            values.sort_unstable();
            let percentile =
                |q: usize| values[(values.len() * q).div_ceil(100) - 1] as f64 / 1_000_000.0;
            println!(
                "round={} {label} samples={} p50_ms={:.4} p95_ms={:.4} p99_ms={:.4}",
                round + 1,
                values.len(),
                percentile(50),
                percentile(95),
                percentile(99)
            );
        }
    }
}
