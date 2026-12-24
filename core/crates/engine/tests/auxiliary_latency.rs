//! Opt-in core-only latency probe over production dictionaries and an auxiliary code table.
//! LINGXI_L1_RESOURCES=/absolute/core/data/out LINGXI_AUX_TABLE=/absolute/moqi.tsv
//!   LINGXI_AUX_RULE=first_last cargo test -p engine --release
//!   --test auxiliary_latency -- --ignored --nocapture
//!
//! `LINGXI_AUX_TABLE` (absolute path) and `LINGXI_AUX_RULE` (`first_last` / `stroke`) are
//! optional: unset keeps the previous behaviour (`<LINGXI_L1_RESOURCES>/aux-strokes.tsv` with
//! the `stroke` rule). Every number below is engine-only time, not end-to-end typing latency.
//!
//! Two probes: `production_auxiliary_latency_percentiles` measures the key-handling path
//! (L1 / auxiliary / auxiliary-disabled), `production_auxiliary_lookup_latency` measures table
//! parsing and single lookups.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::Instant;

use engine::{
    AuxiliaryConfig, AuxiliaryIndex, AuxiliaryWordRule, Base, Engine, EngineConfig, InputScheme,
    KeyEvent,
};

/// 码表解析的重复次数（取百分位）。
const PARSE_SAMPLES: usize = 30;
/// 单次查表耗时每个样本的重复次数。
const LOOKUP_REPEATS: usize = 1000;
/// 每个「文本 × 前缀」组合的样本数。
const LOOKUP_SAMPLES: usize = 200;
/// 派生词样本：常见双字词；码表只有单字条目，因此走缺码派生路径。
const DERIVED_WORDS: [&str; 8] = [
    "你好", "中国", "学习", "工作", "人民", "我们", "他们", "时间",
];
/// 显式词条样本：码表里的单字，走显式路径。
const EXPLICIT_CHARS: [char; 8] = ['中', '国', '学', '习', '工', '作', '人', '民'];
/// 多码样本：(词, 首码前缀, 备选前缀)。词本身不在码表里，只能派生；
/// 首字与末字在墨奇表里有多个码，首码前缀走最小码，备选前缀走「按首字母另选一码」。
const MULTI_CODE_SAMPLES: [(&str, &str, &str); 3] = [
    ("丰云", "aa", "se"),
    ("串井", "ka", "ve"),
    ("甩止", "kb", "yl"),
];
/// 逐键输入的拼音样本。
const KEY_SAMPLES: [&str; 4] = ["hao", "nihao", "zhongguo", "xiangquzijieshangban"];

/// 读 `LINGXI_AUX_RULE`；未知取值直接失败，避免默默跑成别的规则。
fn rule_from_env() -> AuxiliaryWordRule {
    match std::env::var("LINGXI_AUX_RULE").ok().as_deref() {
        None => AuxiliaryWordRule::Stroke,
        Some("stroke") => AuxiliaryWordRule::Stroke,
        Some("first_last") => AuxiliaryWordRule::FirstLast,
        Some(other) => {
            panic!("unsupported LINGXI_AUX_RULE={other:?}; expected `first_last` or `stroke`")
        }
    }
}

/// 码表路径：`LINGXI_AUX_TABLE` 优先，否则用资源根下的笔画表。
fn table_path(root: &Path) -> PathBuf {
    std::env::var_os("LINGXI_AUX_TABLE")
        .map(PathBuf::from)
        .unwrap_or_else(|| root.join("aux-strokes.tsv"))
}

/// 打印 P50 / P95 / P99（毫秒）。
fn report_ms(label: &str, values: &mut [u128]) {
    values.sort_unstable();
    let percentile = |q: usize| values[(values.len() * q).div_ceil(100) - 1] as f64 / 1_000_000.0;
    println!(
        "{label} samples={} p50_ms={:.4} p95_ms={:.4} p99_ms={:.4}",
        values.len(),
        percentile(50),
        percentile(95),
        percentile(99)
    );
}

/// 打印 P50 / P95 / P99（纳秒）；查表耗时只有百纳秒量级，毫秒精度不足以比较。
fn report_ns(label: &str, values: &mut [f64]) {
    report_ns_matched(label, values, None);
}

/// 同上，并附带「该组前缀是否全部命中」。
fn report_ns_matched(label: &str, values: &mut [f64], matched: Option<bool>) {
    values.sort_by(|left, right| left.partial_cmp(right).expect("no NaN sample"));
    let percentile = |q: usize| values[(values.len() * q).div_ceil(100) - 1];
    let matched = matched
        .map(|matched| format!(" matched={matched}"))
        .unwrap_or_default();
    println!(
        "{label} samples={} p50_ns={:.1} p95_ns={:.1} p99_ns={:.1}{matched}",
        values.len(),
        percentile(50),
        percentile(95),
        percentile(99)
    );
}

/// 测一条「文本 × 前缀」的查表耗时：每个样本是 `LOOKUP_REPEATS` 次调用的均值（纳秒）。
fn measure_lookup(index: &AuxiliaryIndex, text: &str, prefix: &[u8]) -> Vec<f64> {
    let mut samples = Vec::with_capacity(LOOKUP_SAMPLES);
    for _ in 0..LOOKUP_SAMPLES {
        let start = Instant::now();
        for _ in 0..LOOKUP_REPEATS {
            black_box(index.any_code_starts_with(black_box(text), black_box(prefix)));
        }
        samples.push(start.elapsed().as_nanos() as f64 / LOOKUP_REPEATS as f64);
    }
    samples
}

/// 查表样本：派生词的命中 / 不命中前缀，与显式单字的命中前缀，三类分开统计。
fn lookup_samples(index: &AuxiliaryIndex) -> (Vec<f64>, Vec<f64>, Vec<f64>) {
    let mut derived_match = Vec::new();
    let mut derived_miss = Vec::new();
    let mut explicit_match = Vec::new();
    for word in DERIVED_WORDS {
        let Some(code) = index.first_code(word) else {
            continue;
        };
        let hit = &code.as_bytes()[..1];
        let miss: &[u8] = if hit == b"q" { b"w" } else { b"q" };
        assert!(
            !index.any_code_starts_with(word, miss),
            "不命中前缀 {miss:?} 实际命中了 {word}"
        );
        derived_match.extend(measure_lookup(index, word, hit));
        derived_miss.extend(measure_lookup(index, word, miss));
    }
    for ch in EXPLICIT_CHARS {
        let text = ch.to_string();
        let Some(code) = index.first_code(&text) else {
            continue;
        };
        let hit = &code.as_bytes()[..1];
        explicit_match.extend(measure_lookup(index, &text, hit));
    }
    (derived_match, derived_miss, explicit_match)
}

/// 码表是否含这个多码样本：首字与末字都要同时有以首码前缀、备选前缀对应字母开头的显式码。
/// 只看单字（显式词条路径），与「首末规则」的实现无关，两版二进制判定一致。
fn has_multi_code_sample(
    index: &AuxiliaryIndex,
    word: &str,
    first_prefix: &str,
    alt_prefix: &str,
) -> bool {
    let mut chars = word.chars();
    let (Some(first), Some(last)) = (chars.next(), chars.next_back()) else {
        return false;
    };
    [first, last].iter().enumerate().all(|(position, ch)| {
        let text = ch.to_string();
        [first_prefix, alt_prefix].iter().all(|prefix| {
            index
                .matching_code(&text, &prefix.as_bytes()[position..=position])
                .is_some()
        })
    })
}

/// 多码样本的查表耗时：首码前缀（应命中）与备选前缀。
/// 返回 `None` 表示当前码表没有多码样本（例如万象表每字只有一码）。
fn multi_code_samples(index: &AuxiliaryIndex) -> Option<(Vec<f64>, Vec<f64>, bool, bool)> {
    let usable: Vec<(&str, &str, &str)> = MULTI_CODE_SAMPLES
        .iter()
        .copied()
        .filter(|(word, first, alt)| has_multi_code_sample(index, word, first, alt))
        .collect();
    if usable.is_empty() {
        return None;
    }
    let mut first = Vec::new();
    let mut alt = Vec::new();
    let mut first_matched = true;
    let mut alt_matched = true;
    for (word, first_prefix, alt_prefix) in usable {
        assert_eq!(
            index
                .matching_code(word, first_prefix.as_bytes())
                .as_deref(),
            Some(first_prefix),
            "首码前缀 {first_prefix:?} 应当命中 {word}"
        );
        first_matched &= index.any_code_starts_with(word, first_prefix.as_bytes());
        alt_matched &= index.any_code_starts_with(word, alt_prefix.as_bytes());
        first.extend(measure_lookup(index, word, first_prefix.as_bytes()));
        alt.extend(measure_lookup(index, word, alt_prefix.as_bytes()));
    }
    Some((first, alt, first_matched, alt_matched))
}

#[test]
#[ignore = "requires full release dictionaries and an auxiliary code table; reports core timing only"]
fn production_auxiliary_latency_percentiles() {
    let root =
        PathBuf::from(std::env::var_os("LINGXI_L1_RESOURCES").expect("set release resource path"));
    let rule = rule_from_env();
    let table = table_path(&root);
    let table_text = std::fs::read_to_string(&table)
        .unwrap_or_else(|error| panic!("read auxiliary table {}: {error}", table.display()));

    let mut engine = Engine::new(
        Base::open_with_domain(&root.join("base.lx"), Some(&root.join("domain.lx"))).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.set_auxiliary_index(Some(AuxiliaryIndex::parse(&table_text, rule).unwrap()));
    engine
        .configure_auxiliary(AuxiliaryConfig {
            enabled: true,
            show_annotations: true,
            ..AuxiliaryConfig::default()
        })
        .unwrap();
    let mut disabled = Engine::new(
        Base::open_with_domain(&root.join("base.lx"), Some(&root.join("domain.lx"))).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for round in 0..3 {
        let mut l1 = Vec::new();
        let mut auxiliary = Vec::new();
        let mut l1_disabled = Vec::new();
        for sample in 0..120 {
            for keys in KEY_SAMPLES {
                engine.reset();
                disabled.reset();
                for key in keys.bytes() {
                    let start = Instant::now();
                    black_box(engine.handle(KeyEvent::Char(key)));
                    let l1_elapsed = start.elapsed();
                    let start = Instant::now();
                    black_box(disabled.handle(KeyEvent::Char(key)));
                    let disabled_elapsed = start.elapsed();
                    if sample >= 20 {
                        l1.push(l1_elapsed.as_nanos());
                        l1_disabled.push(disabled_elapsed.as_nanos());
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
        for (label, mut values) in [
            ("l1_handle", l1),
            ("auxiliary_handle", auxiliary),
            ("l1_disabled", l1_disabled),
        ] {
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

#[test]
#[ignore = "requires an auxiliary code table; reports core timing only"]
fn production_auxiliary_lookup_latency() {
    let root =
        PathBuf::from(std::env::var_os("LINGXI_L1_RESOURCES").expect("set release resource path"));
    let rule = rule_from_env();
    let table = table_path(&root);
    let table_text = std::fs::read_to_string(&table)
        .unwrap_or_else(|error| panic!("read auxiliary table {}: {error}", table.display()));

    let mut parse_samples = Vec::with_capacity(PARSE_SAMPLES);
    let mut index = None;
    for _ in 0..PARSE_SAMPLES {
        let start = Instant::now();
        let parsed = AuxiliaryIndex::parse(&table_text, rule).unwrap();
        parse_samples.push(start.elapsed().as_nanos());
        index = Some(parsed);
    }
    report_ms("aux_parse", &mut parse_samples);
    let index = index.expect("at least one parse sample");

    let (mut derived_match, mut derived_miss, mut explicit_match) = lookup_samples(&index);
    report_ns("aux_lookup_derived_match", &mut derived_match);
    report_ns("aux_lookup_derived_miss", &mut derived_miss);
    report_ns("aux_lookup_explicit_match", &mut explicit_match);
    match multi_code_samples(&index) {
        Some((mut first, mut alt, first_matched, alt_matched)) => {
            report_ns_matched("aux_lookup_multi_first", &mut first, Some(first_matched));
            report_ns_matched("aux_lookup_multi_alt", &mut alt, Some(alt_matched));
        }
        None => println!("aux_lookup_multi skipped: no multi-code sample"),
    }
}
