//! Opt-in pure Engine timing with the same formal resources and preference workloads as Swift.
//! Instant and filesystem output are test-only; no timing hooks enter production Engine.
#![allow(clippy::unwrap_used, clippy::expect_used)]
#![forbid(unsafe_code)]

use engine::{Base, Engine, EngineConfig, KeyEvent, SelectionIntent};
use learning::{FileLearner, LearnerConfig};
use std::{hint::black_box, path::Path, time::Instant};

fn preferences(scenario: &str) -> String {
    let mut rows = String::new();
    match scenario {
        "4096" => {
            let sounds = [
                "a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben",
                "beng", "bi", "bian", "biao",
            ];
            for index in 0..4095 {
                let reading = (0..3)
                    .map(|shift| sounds[(index >> (shift * 4)) & 15])
                    .collect::<Vec<_>>()
                    .join(" ");
                let last = char::from_u32(0x4e00 + index as u32).unwrap();
                rows.push_str(&format!(
                    "{reading}\t甲甲{last}\tP\t0\t0\t{}\t{}\n",
                    index + 2,
                    index + 2
                ));
            }
            rows.push_str("hao\t好\tP\t0\t0\t1\t1\n");
        }
        "four_challengers" => {
            rows.push_str("hao\t好\tP\t0\t0\t1\t1\n");
            for text in ["豪", "浩", "耗", "号"] {
                rows.push_str(&format!("hao\t{text}\tV\t1\t1\t0\t2\n"));
            }
        }
        "multiple_readings" => {
            rows.push_str("xi an\t西安\tP\t0\t0\t1\t1\nxian\t先\tP\t0\t0\t2\t2\n")
        }
        "empty" | "continuous_commits" | "maintenance" | "domain_prefix" => {}
        _ => panic!("unknown performance scenario"),
    }
    if rows.is_empty() {
        rows
    } else {
        format!("# learning v1 tick=5000\n{rows}")
    }
}

#[test]
#[ignore = "opt-in formal-resource pure Engine performance; requires isolated output path"]
fn formal_resource_engine_key_latency() {
    let scenario = std::env::var("LINGXI_ENGINE_PERF_SCENARIO").unwrap();
    let base = std::env::var("LINGXI_L1_BASE").unwrap();
    let domain = std::env::var("LINGXI_L1_DOMAIN").unwrap();
    let output = std::env::var("LINGXI_ENGINE_PERF_OUTPUT").unwrap();
    assert!(
        !Path::new(&output).exists(),
        "preserve earlier measurements"
    );
    let directory = tempfile::tempdir().unwrap();
    let rows = preferences(&scenario);
    if !rows.is_empty() {
        std::fs::write(directory.path().join("selection-preferences-v1.tsv"), rows).unwrap();
    }
    let learner = FileLearner::open(directory.path(), LearnerConfig::default());
    assert!(learner.load_report().blocked_files.is_empty());
    let correction_enabled = match std::env::var("LINGXI_ENGINE_PERF_CORRECTION").as_deref() {
        Err(std::env::VarError::NotPresent) | Ok("1") => true,
        Ok("0") => false,
        _ => panic!("LINGXI_ENGINE_PERF_CORRECTION must be 0 or 1"),
    };
    let mut engine = Engine::new(
        Base::open_with_domain(Path::new(&base), Some(Path::new(&domain))).unwrap(),
        EngineConfig {
            correction_enabled,
            ..EngineConfig::default()
        },
    )
    .with_learner(Box::new(learner));
    let keys = match scenario.as_str() {
        "domain_prefix" => "chuandaoqiao",
        "multiple_readings" => "xian",
        _ => "hao",
    };
    let warmups = 200;
    let samples = 2000;
    let diagnostic = std::env::var_os("LINGXI_ENGINE_PERF_DIAGNOSTIC").is_some();
    let mut observations = Vec::with_capacity(if diagnostic { samples * keys.len() } else { 0 });
    let mut durations = Vec::with_capacity(samples * keys.len());
    for iteration in 0..warmups + samples {
        engine.advance_expression_time(100 + iteration as u64 * 1000);
        engine.reset();
        for key in keys.bytes() {
            let start = Instant::now();
            let frame =
                engine.handle_with_all_candidates(KeyEvent::Char(key), SelectionIntent::Passive);
            let elapsed = start.elapsed().as_nanos() as u64;
            assert!(!frame.candidates.is_empty());
            if iteration >= warmups {
                durations.push(elapsed);
                if diagnostic {
                    observations.push((
                        iteration - warmups,
                        char::from(key),
                        elapsed,
                        frame.candidates.len(),
                    ));
                }
            }
            black_box(frame);
        }
        if scenario == "continuous_commits" {
            black_box(
                engine.handle_with_selection_intent(KeyEvent::Select(0), SelectionIntent::Explicit),
            );
        }
        if scenario == "maintenance" {
            engine.persist().unwrap();
            engine.maintain().unwrap();
        }
    }
    durations.sort_unstable();
    let percentile = |fraction: f64| {
        durations[((durations.len() - 1) as f64 * fraction) as usize] as f64 / 1_000_000.0
    };
    let record = serde_json::json!({
        "scope": "Direct Engine::handle_with_all_candidates, including candidate generation; excludes FFI, Swift, panel and AI",
        "scenario": scenario, "warmups": warmups, "samples": samples, "key_samples": durations.len(),
        "scheme": "quanpin", "correction_enabled": correction_enabled,
        "p50_ms": percentile(0.50), "p95_ms": percentile(0.95), "p99_ms": percentile(0.99),
        "base_path": base, "domain_path": domain,
        "diagnostic_samples_iteration_key_nanos_candidates": observations,
    });
    std::fs::write(output, serde_json::to_vec_pretty(&record).unwrap()).unwrap();
    assert_eq!(durations.len(), samples * keys.len());
    assert!(
        percentile(0.99) <= 5.0,
        "pure Engine key P99 must meet 5ms: {record}"
    );
}
