//! 测试专用旧 Engine 发布成本；不模拟不存在的页导航或 Swift 布局。
#![allow(clippy::unwrap_used, clippy::expect_used)]
#![forbid(unsafe_code)]

use std::hint::black_box;
use std::io::Write;
use std::mem::size_of;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Instant;

use engine::testkit::{SAMPLE_TSV, sample_dictionary};
use engine::{Base, Candidate, Engine, EngineConfig, Frame, InputScheme, KeyEvent, TextRef};

const WARMUP: usize = 100;
const SAMPLES: usize = 10_000;
const ROUNDS: usize = 5;
const FIXTURES: [&str; 3] = ["sample", "homophones_128", "homophones_4096"];
const OPS: [&str; 5] = [
    "engine_key",
    "cold_publish",
    "rebuild",
    "prefix_scan",
    "memory",
];

fn validate_identity(commit: &str, tree: &str) -> Result<(), &'static str> {
    if commit.len() != 40
        || tree.len() != 64
        || !commit
            .bytes()
            .chain(tree.bytes())
            .all(|c| c.is_ascii_hexdigit())
    {
        return Err("missing or malformed source identity");
    }
    Ok(())
}

fn json_string(value: &str) -> String {
    let mut out = String::from("\"");
    for c in value.chars() {
        match c {
            '\"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c < ' ' => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('\"');
    out
}

fn output(program: &str, args: &[&str], cwd: &Path) -> String {
    let out = Command::new(program)
        .args(args)
        .current_dir(cwd)
        .output()
        .unwrap();
    assert!(out.status.success(), "required metadata command failed");
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

fn sha256(bytes: &[u8]) -> String {
    let mut child = Command::new("/usr/bin/shasum")
        .args(["-a", "256"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(bytes).unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success(), "SHA256 command failed");
    String::from_utf8(out.stdout)
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .to_string()
}

fn source_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .unwrap()
        .to_path_buf()
}

// 带路径/长度边界的真实源快照；排除报告、预算、target 与用户数据。
fn source_identity(root: &Path) -> (String, String) {
    let commit = output("git", &["rev-parse", "HEAD"], root);
    let files = output(
        "git",
        &[
            "ls-files",
            "--",
            "core/Cargo.toml",
            "core/Cargo.lock",
            "core/crates/engine",
            "core/crates/dict",
            "core/crates/format",
            "core/crates/lm",
            "core/crates/pinyin",
            "core/assets/sample/sample.tsv",
        ],
        root,
    );
    let mut paths: Vec<_> = files.lines().map(str::to_owned).collect();
    paths.push("core/crates/engine/tests/navigation_perf.rs".into());
    paths.sort();
    paths.dedup();
    let mut bytes = Vec::new();
    for path in paths {
        let contents = std::fs::read(root.join(&path)).unwrap();
        bytes.extend_from_slice(&(path.len() as u64).to_le_bytes());
        bytes.extend_from_slice(path.as_bytes());
        bytes.extend_from_slice(&(contents.len() as u64).to_le_bytes());
        bytes.extend_from_slice(&contents);
    }
    let tree = sha256(&bytes);
    validate_identity(&commit, &tree).unwrap();
    (commit, tree)
}

fn fixture_tsv(name: &str) -> String {
    if name == "sample" {
        return SAMPLE_TSV.to_string();
    }
    let count = match name {
        "homophones_128" => 128,
        "homophones_4096" => 4096,
        _ => panic!("unknown fixture"),
    };
    // 原创序号文本，只在临时 TSV 里存在；不输出文本到记录。
    (0..count)
        .map(|i| format!("测{i:04}\tni\t{}\n", count - i))
        .collect()
}

struct Fixture {
    engine: Engine,
    keys: &'static [u8],
    hash: String,
    entries: usize,
    _dir: tempfile::TempDir,
}

fn fixture(name: &str) -> Fixture {
    let tsv = fixture_tsv(name);
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("fixture.lx");
    let dictionary = if name == "sample" {
        sample_dictionary()
    } else {
        let path = dir.path().join("fixture.tsv");
        std::fs::write(&path, &tsv).unwrap();
        Base::open(&path).unwrap().dict
    };
    let entries = dictionary.len();
    dictionary.save(&path, 1).unwrap();
    Fixture {
        engine: Engine::new(
            Base::open(&path).unwrap(),
            EngineConfig::new(InputScheme::QuanPin),
        ),
        keys: if name == "sample" { b"nihao" } else { b"ni" },
        hash: sha256(tsv.as_bytes()),
        entries,
        _dir: dir,
    }
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        black_box(engine.handle(KeyEvent::Char(key)));
    }
}

fn prepare(f: &mut Fixture, op: &str) {
    if matches!(op, "engine_key" | "cold_publish") {
        f.engine.reset();
        type_keys(&mut f.engine, &f.keys[..f.keys.len() - 1]);
    }
}

struct Materialized {
    frame: Frame,
    candidates: Vec<Candidate>,
    texts: Vec<String>,
}

fn materialize(engine: &Engine, frame: Frame) -> Materialized {
    let candidates = engine.candidates(0, usize::MAX);
    let texts = candidates
        .iter()
        .map(|c| engine.resolve(&c.text).to_string())
        .collect();
    Materialized {
        frame,
        candidates,
        texts,
    }
}

fn candidate_bytes(candidates: &Vec<Candidate>) -> usize {
    candidates.capacity() * size_of::<Candidate>()
        + candidates
            .iter()
            .map(|c| match &c.text {
                TextRef::Owned(s) => s.capacity(),
                TextRef::Static { .. } => 0,
            })
            .sum::<usize>()
}

// capacity accounting，不是通用 allocator/Engine 内部 heap 估算；临时全表保留至计数完成。
fn retained_bytes(m: &Materialized) -> usize {
    candidate_bytes(&m.candidates)
        + candidate_bytes(&m.frame.candidates)
        + m.texts.capacity() * size_of::<String>()
        + m.texts.iter().map(String::capacity).sum::<usize>()
        + m.frame.preedit.capacity() * size_of::<engine::PreeditSegment>()
        + m.frame
            .preedit
            .iter()
            .map(|s| s.text.capacity())
            .sum::<usize>()
        + m.frame.commit.as_ref().map_or(0, String::capacity)
}

fn operation(f: &mut Fixture, op: &str) -> Materialized {
    match op {
        "engine_key" => Materialized {
            frame: f.engine.handle(KeyEvent::Char(*f.keys.last().unwrap())),
            candidates: Vec::new(),
            texts: Vec::new(),
        },
        "cold_publish" => {
            let frame = f.engine.handle(KeyEvent::Char(*f.keys.last().unwrap()));
            materialize(&f.engine, frame)
        }
        "rebuild" => {
            f.engine.reset();
            type_keys(&mut f.engine, f.keys);
            materialize(&f.engine, f.engine.frame())
        }
        "prefix_scan" => {
            let m = materialize(&f.engine, Frame::default());
            // 从零到末候选，访问全部 UTF-8 文本；不做字体/greedy 行布局。
            black_box(m.texts.iter().map(|s| black_box(s.len())).sum::<usize>());
            m
        }
        "memory" => materialize(&f.engine, f.engine.frame()),
        _ => panic!("unknown operation"),
    }
}

// nearest-rank；值来自每一个样本，不用直方图近似或丢弃离群点。
fn percentiles(values: &mut [u64]) -> String {
    assert!(!values.is_empty(), "no samples");
    values.sort_unstable();
    let p = |q: usize| values[(values.len() * q).div_ceil(100) - 1];
    format!("{{\"p50\":{},\"p95\":{},\"p99\":{}}}", p(50), p(95), p(99))
}

fn env(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("required metadata missing: {name}"))
}

fn scope(op: &str) -> &'static str {
    match op {
        "engine_key" => "handle_final_char_including_frame",
        "cold_publish" => "mutated_handle_plus_full_candidates_and_owned_text_copy",
        "rebuild" => "reset_replay_all_keys_plus_frame_full_candidates_owned_text_copy",
        "prefix_scan" => "old_full_candidates_owned_text_copy_forward_walk_to_last_no_layout",
        "memory" => "frame_and_old_full_materialization_owned_text_copy_simultaneously_alive",
        _ => panic!("unknown operation"),
    }
}

fn metadata(op: &str, intervals: &str) -> String {
    let tools = [
        "NAV_RUST",
        "NAV_SWIFT",
        "NAV_OS",
        "NAV_BUILD",
        "NAV_MACHINE",
    ]
    .map(|name| json_string(&env(name)));
    format!(
        concat!(
            "{{\"rust_version\":{},\"swift_version\":{},\"os\":{},",
            "\"os_build\":{},\"machine\":{},\"scope\":{},\"font\":null,\"width\":null,",
            "\"scale\":null,\"dimensions_applicability\":\"Engine_has_no_layout\",",
            "\"event_timing\":{{\"mode\":\"burst_microbenchmark\",\"now_ms\":null,",
            "\"logical_100hz_injection\":false,\"wall_intercall_ns\":{},",
            "\"wall_intercall_scope\":\"operation_start_to_start_including_preparation_and_output_drop_not_all_key_events\"}},",
            "\"engine_tick\":\"existing_commit_tick_no_commits_in_probe\",",
            "\"config\":\"default_quanpin_no_lm_mmap\",",
            "\"rss_scope\":\"isolated_operation_round_process_high_water_including_setup_and_warmup\",",
            "\"retained_bytes_scope\":\"max_simultaneously_live_output_capacity_bytes_before_drop\",",
            "\"accounting_excludes\":[\"Engine_internal_heap\",\"allocator_rounding\",\"mmap\",\"stack\"],",
            "\"prefix_target\":\"last_actual_candidate\",\"swift_reference_layout\":false}}"
        ),
        tools[0],
        tools[1],
        tools[2],
        tools[3],
        tools[4],
        json_string(scope(op)),
        intervals
    )
}

struct Observations {
    timings: Vec<u64>,
    intervals: Vec<u64>,
    warmup_count: usize,
    peak_owned: usize,
}

fn measure(f: &mut Fixture, op: &str, total: usize) -> Observations {
    let mut warmup_count = 0;
    for _ in 0..WARMUP {
        prepare(f, op);
        black_box(operation(f, op));
        warmup_count += 1;
    }
    let mut timings = Vec::with_capacity(SAMPLES);
    let mut intervals = Vec::with_capacity(SAMPLES - 1);
    let mut previous = None;
    let mut peak_owned = 0;
    for _ in 0..SAMPLES {
        prepare(f, op);
        let call_start = Instant::now();
        if let Some(prev) = previous {
            intervals.push(call_start.duration_since(prev).as_nanos() as u64);
        }
        previous = Some(call_start);
        let start = Instant::now();
        let result = operation(f, op);
        let ns = start.elapsed().as_nanos() as u64;
        peak_owned = peak_owned.max(retained_bytes(&result));
        if op != "engine_key" {
            assert_eq!(result.candidates.len(), total);
        }
        black_box(&result);
        timings.push(ns);
    }
    Observations {
        timings,
        intervals,
        warmup_count,
        peak_owned,
    }
}

fn child_measurement() {
    let name = env("NAV_FIXTURE");
    let op = env("NAV_OP");
    let round: usize = env("NAV_ROUND").parse().unwrap();
    assert!(FIXTURES.contains(&name.as_str()) && OPS.contains(&op.as_str()) && round < ROUNDS);
    validate_identity(&env("NAV_COMMIT"), &env("NAV_TREE")).unwrap();
    let mut f = fixture(&name);
    type_keys(&mut f.engine, f.keys);
    let total = f.engine.candidates(0, usize::MAX).len();
    assert!(total > 0, "fixture has no actual candidates");
    let Observations {
        mut timings,
        mut intervals,
        warmup_count,
        peak_owned,
    } = measure(&mut f, &op, total);
    let timing = if op == "memory" {
        "null".into()
    } else {
        percentiles(&mut timings)
    };
    println!(
        concat!(
            "NAV_PERF {{\"schema_version\":1,\"probe\":\"engine\",\"case_id\":{},",
            "\"category\":\"real-Engine\",\"operation\":{},\"round\":{},\"warmup_count\":{},",
            "\"sample_count\":{},\"fixture_sha256\":{},\"actual_total\":{},\"fixture_entry_count\":{},",
            "\"source_commit\":{},\"source_tree_sha256\":{},\"metadata\":{},\"timing_ns\":{},",
            "\"memory\":{{\"peak_process_rss_bytes\":null,\"retained_bytes\":{}}}}}"
        ),
        json_string(&name),
        json_string(&op),
        round,
        warmup_count,
        timings.len(),
        json_string(&f.hash),
        total,
        f.entries,
        json_string(&env("NAV_COMMIT")),
        json_string(&env("NAV_TREE")),
        metadata(&op, &percentiles(&mut intervals)),
        timing,
        peak_owned
    );
}

fn parse_peak(stderr: &str) -> u64 {
    let peak = stderr
        .lines()
        .find(|line| line.contains("maximum resident set size"))
        .and_then(|line| line.split_whitespace().next())
        .and_then(|number| number.parse::<u64>().ok())
        .expect("BLOCKED: /usr/bin/time -l did not report process RSS high water");
    assert!(peak > 0, "BLOCKED: invalid process RSS high water");
    peak
}

fn tool_metadata(root: &Path) -> [(&'static str, String); 5] {
    [
        ("NAV_RUST", output("rustc", &["--version"], &root)),
        ("NAV_SWIFT", output("swift", &["--version"], &root)),
        (
            "NAV_OS",
            output("/usr/bin/sw_vers", &["-productVersion"], &root),
        ),
        (
            "NAV_BUILD",
            output("/usr/bin/sw_vers", &["-buildVersion"], &root),
        ),
        (
            "NAV_MACHINE",
            output("/usr/sbin/sysctl", &["-n", "hw.model"], &root),
        ),
    ]
}

fn parent_measurements() {
    assert_eq!(
        std::env::consts::OS,
        "macos",
        "BLOCKED: RSS units require Darwin time -l"
    );
    let root = source_root();
    let (commit, tree) = source_identity(&root);
    let versions = tool_metadata(&root);
    let exe = std::env::current_exe().unwrap();
    for name in FIXTURES {
        for op in OPS {
            for round in 0..ROUNDS {
                let mut command = Command::new("/usr/bin/time");
                command
                    .arg("-l")
                    .arg(&exe)
                    .args([
                        "--ignored",
                        "--exact",
                        "navigation_perf",
                        "--nocapture",
                        "--test-threads=1",
                    ])
                    .env("NAV_FIXTURE", name)
                    .env("NAV_OP", op)
                    .env("NAV_ROUND", round.to_string())
                    .env("NAV_COMMIT", &commit)
                    .env("NAV_TREE", &tree)
                    .envs(versions.iter().map(|(k, v)| (*k, v)));
                println!("{}", execute_record(&mut command));
            }
        }
    }
    assert_eq!(
        source_identity(&root),
        (commit, tree),
        "measured source changed during probe"
    );
}

fn execute_record(command: &mut Command) -> String {
    let out = command.output().unwrap();
    assert!(
        out.status.success(),
        "measurement child failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let rss = parse_peak(&String::from_utf8(out.stderr).unwrap());
    let stdout = String::from_utf8(out.stdout).unwrap();
    let records: Vec<_> = stdout
        .lines()
        .filter(|s| s.starts_with("NAV_PERF "))
        .collect();
    assert_eq!(records.len(), 1, "missing/duplicate measurement record");
    assert!(records[0].contains("\"peak_process_rss_bytes\":null"));
    records[0].replace(
        "\"peak_process_rss_bytes\":null",
        &format!("\"peak_process_rss_bytes\":{rss}"),
    )
}

#[test]
fn baseline_requires_identity_and_frozen_budget() {
    // 预算冻结由 runner/父验证；Engine half 只负责真实身份，不能绕过缺失/坏身份。
    assert!(
        validate_identity("", "").is_err(),
        "missing identity must be rejected"
    );
    assert!(validate_identity(&"z".repeat(40), &"0".repeat(64)).is_err());
    assert!(validate_identity(&"a".repeat(40), &"b".repeat(64)).is_ok());
}

#[test]
fn measurement_helpers_preserve_quantiles_escaping_and_rss() {
    assert_eq!(
        percentiles(&mut [10, 3, 2, 1, 4]),
        "{\"p50\":3,\"p95\":10,\"p99\":10}"
    );
    assert_eq!(
        json_string("\"\\\n\r\t\u{0001}中"),
        "\"\\\"\\\\\\n\\r\\t\\u0001中\""
    );
    assert_eq!(parse_peak(" 123456 maximum resident set size\n"), 123456);
}

#[test]
fn original_fixtures_materialize_real_engine_outputs() {
    for name in FIXTURES {
        let mut f = fixture(name);
        type_keys(&mut f.engine, f.keys);
        let m = materialize(&f.engine, f.engine.frame());
        assert!(!m.candidates.is_empty());
        assert!(m.texts.iter().all(|s| !s.is_empty()));
        assert!(retained_bytes(&m) >= m.texts.iter().map(String::len).sum());
        if name != "sample" {
            assert_eq!(f.entries, if name == "homophones_128" { 128 } else { 4096 });
        }
    }
}

#[test]
#[ignore = "完整 3 fixture × 5 operation × 5 round × (100 warmup + 10000 sample)，release 专用"]
fn navigation_perf() {
    // libtest 单线程会先输出无换行的 test name，先断行保证每条 JSON 的独立行前缀。
    println!();
    if std::env::var_os("NAV_FIXTURE").is_some() {
        child_measurement();
    } else {
        parent_measurements();
    }
}
