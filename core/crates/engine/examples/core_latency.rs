//! 核心调用延迟分位数探针：引擎按键 → L1 候选生成 / 候选导航 → L2 核验 / 登记。
//!
//! 运行：`cargo run --release -p engine --example core_latency`
//!
//! 边界（必须与数字一起读）：
//! - 只测 `Engine` 内部调用，**不是** AppKit 事件到候选面板可见的完整路径；
//! - 不测 FFI / Swift 宿主、云网络、本地模型；
//! - `sample` 夹具是仓库内 `core/assets/sample/sample.tsv`（54 条，非产品词库）；
//! - `homophones_4096` 是合成同音词表（只走真实引擎代码路径，词条内容是合成的）；
//! - L2 提案的编辑脚本是合成的（`nihap` → `nihao`），但文本/读音必须命中真实词条，
//!   否则 `prepare_correction` 返回 `Reading` 错误，探针会直接失败而不是输出假数字。
#![allow(clippy::unwrap_used, clippy::expect_used)]
#![forbid(unsafe_code)]

use std::hint::black_box;
use std::process::Command;
use std::time::Instant;

use engine::correction::{CorrectionProposal, KeyboardEdit};
use engine::{Base, Dictionary, Engine, EngineConfig, Entry, InputScheme, KeyEvent, syllable_id};

/// 仓库内样例词库（`core/assets/sample/sample.tsv`），不是产品词库。
const SAMPLE_TSV: &str = include_str!("../../../assets/sample/sample.tsv");
const WARMUP: usize = 200;
const SAMPLES: usize = 2_000;
const INIT_ROUNDS: usize = 5;
const SYNTHETIC_HOMOPHONES: usize = 4_096;

fn percentile(sorted: &[u64], q: usize) -> u64 {
    assert!(!sorted.is_empty(), "no samples");
    let idx = (sorted.len() * q).div_ceil(100).saturating_sub(1);
    sorted[idx]
}

fn quantiles(mut values: Vec<u64>) -> (u64, u64, u64) {
    values.sort_unstable();
    (
        percentile(&values, 50),
        percentile(&values, 95),
        percentile(&values, 99),
    )
}

fn emit(op: &str, fixture: &str, synthetic: bool, samples: usize, values: Vec<u64>) {
    let n = values.len();
    assert_eq!(n, samples, "sample count drifted for {op}");
    let (p50, p95, p99) = quantiles(values);
    println!(
        "CORE_LATENCY {{\"op\":\"{op}\",\"fixture\":\"{fixture}\",\"synthetic\":{synthetic},\
         \"warmup\":{WARMUP},\"samples\":{n},\"p50_ns\":{p50},\"p95_ns\":{p95},\"p99_ns\":{p99}}}"
    );
}

fn cmd(program: &str, args: &[&str]) -> String {
    match Command::new(program).args(args).output() {
        Ok(out) if out.status.success() => String::from_utf8_lossy(&out.stdout).trim().to_string(),
        _ => "unavailable".into(),
    }
}

fn print_environment() {
    println!(
        "CORE_LATENCY_ENV {{\"os\":\"{}\",\"arch\":\"{}\",\"macos_version\":\"{}\",\
         \"macos_build\":\"{}\",\"rustc\":\"{}\",\"hw_model\":\"{}\",\"cpu_brand\":\"{}\",\
         \"logical_cpus\":{},\"debug_assertions\":{}}}",
        std::env::consts::OS,
        std::env::consts::ARCH,
        cmd("/usr/bin/sw_vers", &["-productVersion"]),
        cmd("/usr/bin/sw_vers", &["-buildVersion"]),
        cmd("rustc", &["--version"]),
        cmd("/usr/sbin/sysctl", &["-n", "hw.model"]),
        cmd("/usr/sbin/sysctl", &["-n", "machdep.cpu.brand_string"]),
        cmd("/usr/sbin/sysctl", &["-n", "hw.ncpu"]),
        cfg!(debug_assertions),
    );
    println!(
        "CORE_LATENCY_SCOPE {{\"measured\":\"engine_core_calls_only\",\
         \"not_measured\":[\"AppKit_event_to_visible_panel\",\"swift_ffi_host\",\
         \"cloud_network\",\"local_model\",\"ime_install_and_process_startup\"]}}"
    );
}

fn sample_engine() -> Result<Engine, String> {
    let base = Base::from_tsv(SAMPLE_TSV).map_err(|e| e.to_string())?;
    Ok(Engine::new(base, EngineConfig::new(InputScheme::QuanPin)))
}

fn homophone_engine(count: usize) -> Result<Engine, String> {
    let mut entries: Vec<Entry> = Vec::with_capacity(count);
    for i in 0..count {
        let text = format!("字{i:04}");
        let weight = u32::try_from(count - i).map_err(|_| String::from("weight overflows u32"))?;
        entries.push(Entry::new(&text, "ni", weight).map_err(|e| e.to_string())?);
    }
    let dict = Dictionary::from_entries(entries).map_err(|e| e.to_string())?;
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    // 只测候选生成/分页开销，不叠加简拼与纠错扩展。
    config.jianpin_enabled = false;
    config.correction_enabled = false;
    Ok(Engine::new(Base::from_dictionary(dict), config))
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        black_box(engine.handle(KeyEvent::Char(key)));
    }
}

fn prepare_keys(engine: &mut Engine, keys: &[u8]) {
    engine.reset();
    type_keys(engine, keys);
}

/// 测量“最后一个键”的 `handle` 成本：前 n-1 个键的准备不计时。
fn measure_key(engine: &mut Engine, keys: &[u8]) -> Vec<u64> {
    let (head, last) = keys.split_at(keys.len() - 1);
    let last = last[0];
    prepare_keys(engine, keys);
    for _ in 0..WARMUP {
        prepare_keys(engine, head);
        black_box(engine.handle(KeyEvent::Char(last)));
    }
    let mut timings = Vec::with_capacity(SAMPLES);
    for _ in 0..SAMPLES {
        prepare_keys(engine, head);
        let start = Instant::now();
        black_box(engine.handle(KeyEvent::Char(last)));
        timings.push(start.elapsed().as_nanos() as u64);
    }
    timings
}

/// 候选生成/分页：`candidates(offset, limit)` 每次重算全表再切片，
/// 所以 first page 与 mid page 的差值直接反映“无分页缓存”的代价。
fn measure_candidates(engine: &mut Engine, keys: &[u8], offset: usize, limit: usize) -> Vec<u64> {
    prepare_keys(engine, keys);
    let total = engine.candidates(0, usize::MAX).len();
    assert!(total > 0, "fixture produced no candidates");
    for _ in 0..WARMUP {
        black_box(engine.candidates(offset, limit));
    }
    let mut timings = Vec::with_capacity(SAMPLES);
    for _ in 0..SAMPLES {
        let start = Instant::now();
        black_box(engine.candidates(offset, limit));
        timings.push(start.elapsed().as_nanos() as u64);
    }
    timings
}

fn proposal() -> Result<CorrectionProposal, String> {
    Ok(CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![
            syllable_id("ni").ok_or("unknown syllable ni")?,
            syllable_id("hao").ok_or("unknown syllable hao")?,
        ],
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    })
}

/// L2 核验（validator）：每次都在“刚输入 nihap”的新状态上签发。
fn measure_prepare(engine: &mut Engine, proposal: &CorrectionProposal) -> Result<Vec<u64>, String> {
    for _ in 0..WARMUP {
        prepare_keys(engine, b"nihap");
        engine
            .prepare_correction(proposal)
            .map_err(|e| format!("warmup prepare failed: {e}"))?;
    }
    let mut timings = Vec::with_capacity(SAMPLES);
    for _ in 0..SAMPLES {
        prepare_keys(engine, b"nihap");
        let start = Instant::now();
        let prepared = engine.prepare_correction(proposal);
        let ns = start.elapsed().as_nanos() as u64;
        prepared.map_err(|e| format!("prepare failed: {e}"))?;
        timings.push(ns);
    }
    Ok(timings)
}

/// L2 登记（install）：prepare 在计时区间外；每轮重新键入使上一轮登记项过期，
/// 登记表在 install 内部回收，容量不会被填满。
fn measure_install(engine: &mut Engine, proposal: &CorrectionProposal) -> Result<Vec<u64>, String> {
    let total = WARMUP + SAMPLES;
    let mut timings = Vec::with_capacity(SAMPLES);
    for round in 0..total {
        prepare_keys(engine, b"nihap");
        let prepared = engine
            .prepare_correction(proposal)
            .map_err(|e| format!("prepare failed: {e}"))?;
        let start = Instant::now();
        let tokens = engine.install_corrections(vec![prepared]);
        let ns = start.elapsed().as_nanos() as u64;
        let tokens = tokens.map_err(|e| format!("install failed: {e}"))?;
        black_box(tokens.len());
        if round >= WARMUP {
            timings.push(ns);
        }
    }
    Ok(timings)
}

/// 冷启动/初始化：与稳态分位数分开报告，样本数少，不做分位数外推。
fn measure_init() -> Result<Vec<f64>, String> {
    let mut samples = Vec::with_capacity(INIT_ROUNDS);
    for _ in 0..INIT_ROUNDS {
        let start = Instant::now();
        let engine = sample_engine()?;
        let ns = start.elapsed().as_nanos() as f64;
        black_box(&engine);
        samples.push(ns / 1_000_000.0);
    }
    Ok(samples)
}

fn run() -> Result<(), String> {
    println!(
        "CORE_LATENCY_PROTOCOL {{\"schema\":1,\"warmup\":{WARMUP},\"samples\":{SAMPLES},\
         \"quantile\":\"nearest_rank\",\"clock\":\"Instant.monotonic_ns\"}}"
    );
    print_environment();

    let mut sample = sample_engine()?;
    let mut synthetic = homophone_engine(SYNTHETIC_HOMOPHONES)?;
    let proposal = proposal()?;

    // 有效性自查：不足候选数就不是“满容量”测量。
    prepare_keys(&mut sample, b"nihao");
    let sample_total = sample.candidates(0, usize::MAX).len();
    prepare_keys(&mut synthetic, b"ni");
    let synthetic_total = synthetic.candidates(0, usize::MAX).len();
    assert!(sample_total > 0, "sample fixture produced no candidates");
    assert_eq!(
        synthetic_total, SYNTHETIC_HOMOPHONES,
        "synthetic fixture should saturate the candidate list"
    );
    println!(
        "CORE_LATENCY_FIXTURE {{\"sample_entries\":{},\"sample_candidates_nihao\":{},\
         \"synthetic_entries\":{},\"synthetic_candidates_ni\":{}}}",
        Base::from_tsv(SAMPLE_TSV)
            .map_err(|e| e.to_string())?
            .dict
            .len(),
        sample_total,
        SYNTHETIC_HOMOPHONES,
        synthetic_total,
    );

    let init = measure_init()?;
    let init_ms: Vec<String> = init.iter().map(|ms| format!("{ms:.3}")).collect();
    println!(
        "CORE_LATENCY_INIT {{\"op\":\"engine_new_from_tsv\",\"fixture\":\"sample\",\
         \"rounds\":{INIT_ROUNDS},\"each_ms\":[{}],\"note\":\"cold open+parse+construct, \
         not a quantile claim\"}}",
        init_ms.join(",")
    );

    let key_sample = measure_key(&mut sample, b"nihao");
    emit("engine_key", "sample", false, SAMPLES, key_sample);

    let key_synthetic = measure_key(&mut synthetic, b"ni");
    emit(
        "engine_key",
        "homophones_4096",
        true,
        SAMPLES,
        key_synthetic,
    );

    // 候选列表 total 固定后，first/mid page 的差值是“每次重算全表”的直接证据。
    let full_sample = measure_candidates(&mut sample, b"nihao", 0, usize::MAX);
    emit("l1_candidates_full", "sample", false, SAMPLES, full_sample);

    let full_synthetic = measure_candidates(&mut synthetic, b"ni", 0, usize::MAX);
    emit(
        "l1_candidates_full",
        "homophones_4096",
        true,
        SAMPLES,
        full_synthetic,
    );

    let first_page = measure_candidates(&mut sample, b"nihao", 0, 9);
    emit("l1_page_first", "sample", false, SAMPLES, first_page);

    let mid_offset = sample_total.saturating_sub(9).min(sample_total / 2);
    let mid_page = measure_candidates(&mut sample, b"nihao", mid_offset, 9);
    emit("l1_page_navigation", "sample", false, SAMPLES, mid_page);

    // 同一次 9 条分页，在 4096 候选的合成表上：若分页有缓存/按需生成，
    // 成本应远低于 l1_candidates_full；否则说明每次重算全表。
    let first_page_synthetic = measure_candidates(&mut synthetic, b"ni", 0, 9);
    emit(
        "l1_page_first",
        "homophones_4096",
        true,
        SAMPLES,
        first_page_synthetic,
    );

    let prepare = measure_prepare(&mut sample, &proposal)?;
    emit("l2_validator_prepare", "sample", false, SAMPLES, prepare);

    let install = measure_install(&mut sample, &proposal)?;
    emit("l2_install_commit", "sample", false, SAMPLES, install);

    println!(
        "CORE_LATENCY_DONE {{\"disclaimer\":\"core engine calls only; no AppKit, FFI, network \
         or local model; sample lexicon is the in-repo 54-entry fixture, not a product dictionary\"}}"
    );
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("CORE_LATENCY_ERROR {error}");
        std::process::exit(1);
    }
}
