//! real-FFI：既有 host kind7 / 输入 / Reset 与真实 Frame 深复制的 burst 探针。
//! 不含 Swift 队列、字体、布局或新 query；prefix greedy / expand 在此范围无法测量。
//! 仅测试读时钟与系统 RSS；生产代码无改动。内存计数器使计时成为 instrumented baseline。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::alloc::{GlobalAlloc, Layout, System};
use std::hint::black_box;
use std::io::Write;
use std::mem::size_of;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::Relaxed};
use std::time::Instant;

use engine::testkit::SAMPLE_TSV;
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_MOVE_PAGE, LX_EV_RESET,
    LX_HOST_CONFIG_VERSION, LxBytes, LxCandidate, LxEvent, LxFrame, LxHostConfig, LxStatus,
};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_process};

const WARMUPS: usize = 100;
const SAMPLES: usize = 10_000;
const ROUNDS: usize = 5;
const LOGICAL_STEP_MS: u64 = 10;
const CASES: [&str; 3] = ["sample", "homophones_128", "homophones_4096"];
const OPS: [&str; 4] = ["warm_navigation", "cold_publish", "rebuild", "memory"];

// 进程 requested-layout 字节，不含 malloc 元数据、栈或 mmap；不是 RSS。
struct CountingAllocator;
static LIVE: AtomicUsize = AtomicUsize::new(0);
static ACTIVE: AtomicBool = AtomicBool::new(false);
static PEAK: AtomicUsize = AtomicUsize::new(0);
static CALLS: AtomicUsize = AtomicUsize::new(0);
static BYTES: AtomicUsize = AtomicUsize::new(0);

fn allocated(bytes: usize) {
    let live = LIVE.fetch_add(bytes, Relaxed) + bytes;
    if ACTIVE.load(Relaxed) {
        PEAK.fetch_max(live, Relaxed);
        CALLS.fetch_add(1, Relaxed);
        BYTES.fetch_add(bytes, Relaxed);
    }
}

// SAFETY：原样委托 System 的合法布局和指针；原子计数不分配、不解引用用户内存。
unsafe impl GlobalAlloc for CountingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let ptr = unsafe { System.alloc(layout) };
        if !ptr.is_null() {
            allocated(layout.size());
        }
        ptr
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        let ptr = unsafe { System.alloc_zeroed(layout) };
        if !ptr.is_null() {
            allocated(layout.size());
        }
        ptr
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        LIVE.fetch_sub(layout.size(), Relaxed);
        unsafe { System.dealloc(ptr, layout) };
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        // realloc 可能同时保留旧块与新块；保守计入两者，不遗漏临时峰值。
        let next = unsafe { System.realloc(ptr, layout, size) };
        if !next.is_null() {
            allocated(size);
            LIVE.fetch_sub(layout.size(), Relaxed);
        }
        next
    }
}

#[global_allocator]
static ALLOCATOR: CountingAllocator = CountingAllocator;

fn begin_allocations() -> usize {
    let start = LIVE.load(Relaxed);
    PEAK.store(start, Relaxed);
    CALLS.store(0, Relaxed);
    BYTES.store(0, Relaxed);
    ACTIVE.store(true, Relaxed);
    start
}

fn end_allocations(start: usize) -> (usize, usize, usize) {
    ACTIVE.store(false, Relaxed);
    (
        PEAK.load(Relaxed).saturating_sub(start),
        CALLS.load(Relaxed),
        BYTES.load(Relaxed),
    )
}

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn event(kind: u32, arg0: u64, arg1: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 0,
        arg0,
        arg1,
    }
}

struct Host(*mut LxHost, u64);

impl Host {
    fn new(dict: &Path) -> Self {
        let config = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(dict.to_str().unwrap()),
            learn_dir: LxBytes {
                ptr: ptr::null(),
                len: 0,
                _pad: 0,
            },
            page_size: 1,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: ffi::abi::LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: LxBytes {
                ptr: ptr::null(),
                len: 0,
                _pad: 0,
            },
            emoji_path: LxBytes {
                ptr: ptr::null(),
                len: 0,
                _pad: 0,
            },
            english_candidates_enabled: 1,
            emoji_candidates_enabled: 1,
        };
        let mut out = ptr::null_mut();
        // SAFETY：config / path 活到调用结束；out 可写且句柄随后由 Drop 唯一释放。
        assert_eq!(unsafe { lx_host_create(&config, &mut out) }, LxStatus::Ok);
        assert!(!out.is_null());
        Self(out, 0)
    }

    fn process(&mut self, mut ev: LxEvent) -> Snapshot {
        // 逻辑 100Hz 注入；不 sleep，不冒充持续 100Hz 的墙钟端到端测试。
        self.1 += LOGICAL_STEP_MS;
        ev.now_ms = self.1;
        let mut out = ptr::null();
        // SAFETY：独占的有效句柄、合法 ev 与 out；在下次调用前复制所有借用字段。
        assert_eq!(
            unsafe { lx_host_process(self.0, black_box(&ev), &mut out) },
            LxStatus::Ok
        );
        assert!(!out.is_null());
        unsafe { Snapshot::copy(out) }
    }

    fn feed(&mut self, keys: &str) -> Snapshot {
        let mut last = None;
        for b in keys.bytes() {
            last = Some(self.process(event(LX_EV_CHAR, u64::from(b), 0)));
        }
        last.expect("fixture must have input")
    }

    fn reset_feed(&mut self, keys: &str) -> Snapshot {
        self.process(event(LX_EV_RESET, 0, 0));
        self.feed(keys)
    }

    fn page(&mut self, delta: i16) -> Snapshot {
        self.process(event(LX_EV_MOVE_PAGE, 0, i64::from(delta) as u64))
    }

    fn total(&mut self) -> usize {
        let last = self.page(i16::MAX);
        assert_eq!(last.has_more, 0, "fixture exceeds one maximum kind7 jump");
        let total = last.window_start as usize + last.candidates.len();
        self.page(i16::MIN);
        total
    }

    fn materialize(&mut self, total: usize) -> Materialized {
        let mut frame = self.page(i16::MIN);
        let mut candidates = Vec::with_capacity(total);
        loop {
            assert_eq!(frame.window_start as usize, candidates.len());
            candidates.append(&mut frame.candidates);
            if frame.has_more == 0 {
                break;
            }
            frame = self.page(1);
        }
        assert_eq!(candidates.len(), total);
        Materialized { candidates }
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        // 既有 ffi_guard 在 unwind 中 take_hook 会二次 panic；失败测试只泄漏该句柄，
        // 保留原始断言原因，不改生产 panic containment。正常路径始终 destroy。
        if !std::thread::panicking() {
            // SAFETY：该句柄仍存活、仅这里销毁；Drop 后不再使用。
            unsafe { lx_host_destroy(self.0) };
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct OwnedCandidate {
    text: Vec<u8>,
    key_span: u32,
    kind: u32,
    source: u32,
}

struct Snapshot {
    generation: u64,
    session_id: u64,
    window_start: u32,
    highlight: u32,
    has_more: u32,
    candidates: Vec<OwnedCandidate>,
    preedit: Vec<(Vec<u8>, u32)>,
    commit: Vec<u8>,
    error_detail: Vec<u8>,
    truncated: u32,
    persist_hint: u32,
}

// SAFETY：仅用于成功返回帧，非空 bytes 指向其 len 可读字节；复制发生在下次调用前。
unsafe fn copy_bytes(raw: LxBytes) -> Vec<u8> {
    if raw.len == 0 {
        return Vec::new();
    }
    assert!(!raw.ptr.is_null());
    unsafe { std::slice::from_raw_parts(raw.ptr, raw.len as usize) }.to_vec()
}

impl Snapshot {
    // SAFETY：out 指向存活 host 最新帧；host 在本函数期间不被调用。
    unsafe fn copy(out: *const LxFrame) -> Self {
        let f = unsafe { &*out };
        assert_eq!(f.size as usize, size_of::<LxFrame>());
        assert_eq!(f.version, LX_ABI_VERSION);
        assert_eq!(f.error_code, LxStatus::Ok as u32);
        let mut candidates = Vec::with_capacity(f.candidate_count as usize);
        for i in 0..f.candidate_count as usize {
            let c: LxCandidate = unsafe { *f.candidates_ptr.add(i) };
            candidates.push(OwnedCandidate {
                text: unsafe { copy_bytes(c.text) },
                key_span: c.key_span,
                kind: c.kind,
                source: c.source,
            });
        }
        let mut preedit = Vec::with_capacity(f.preedit_count as usize);
        for i in 0..f.preedit_count as usize {
            let p = unsafe { *f.preedit_ptr.add(i) };
            preedit.push((unsafe { copy_bytes(p.text) }, p.kind));
        }
        Self {
            generation: f.generation,
            session_id: f.session_id,
            window_start: f.window_start,
            highlight: f.highlight,
            has_more: f.has_more,
            candidates,
            preedit,
            commit: unsafe { copy_bytes(f.commit) },
            error_detail: unsafe { copy_bytes(f.error_detail) },
            truncated: f.truncated,
            persist_hint: f.persist_hint,
        }
    }

    fn retained_bytes(&self) -> usize {
        self.candidates.capacity() * size_of::<OwnedCandidate>()
            + self
                .candidates
                .iter()
                .map(|c| c.text.capacity())
                .sum::<usize>()
            + self.preedit.capacity() * size_of::<(Vec<u8>, u32)>()
            + self.preedit.iter().map(|p| p.0.capacity()).sum::<usize>()
            + self.commit.capacity()
            + self.error_detail.capacity()
    }
}

struct Materialized {
    candidates: Vec<OwnedCandidate>,
}

fn fixture(case: &str) -> (String, Option<usize>, &'static str) {
    match case {
        "sample" => (SAMPLE_TSV.to_owned(), None, "hao"),
        "homophones_128" | "homophones_4096" => {
            let n = if case == "homophones_128" { 128 } else { 4096 };
            let tsv = (0..n)
                .map(|i| format!("测{i:04}\tni\t{}\n", n - i))
                .collect();
            (tsv, Some(n), "ni")
        }
        _ => panic!("unknown fixture"),
    }
}

fn temp_dict(tsv: &str) -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("fixture.tsv");
    std::fs::write(&path, tsv).unwrap();
    (dir, path)
}

fn probe_sample_publication() -> Option<Vec<Vec<u8>>> {
    let (_dir, path) = temp_dict(SAMPLE_TSV);
    let mut host = Host::new(&path);
    host.feed("hao");
    let total = host.total();
    Some(
        host.materialize(total)
            .candidates
            .into_iter()
            .map(|c| c.text)
            .collect(),
    )
}

#[test]
fn ffi_probe_copies_real_publication() {
    let texts = probe_sample_publication().expect("missing real-FFI publication probe");
    assert_eq!(texts.first().map(Vec::as_slice), Some("好".as_bytes()));
    assert!(texts.len() >= 2);
}

#[test]
fn copied_frame_survives_reset_and_navigation_has_real_identity() {
    let (_dir, path) = temp_dict(SAMPLE_TSV);
    let mut host = Host::new(&path);
    let first = host.feed("hao");
    assert_eq!(host.1, 3 * LOGICAL_STEP_MS);
    let next = host.page(1);
    assert_eq!(host.1, 4 * LOGICAL_STEP_MS);
    assert_eq!(next.window_start, 1);
    assert_eq!(next.highlight, 1);
    assert_eq!(next.generation, first.generation + 1);
    assert_eq!(next.session_id, first.session_id);
    assert_ne!(next.candidates, first.candidates);
    let reset = host.process(event(LX_EV_RESET, 0, 0));
    assert!(reset.candidates.is_empty());
    assert_eq!(first.candidates[0].text, "好".as_bytes());
    assert!(!first.preedit.is_empty());
    assert_eq!(first.truncated, 0);
    assert_eq!(first.persist_hint, 0);
}

#[test]
fn stress_total_is_observed_not_tsv_entry_count() {
    for case in ["homophones_128", "homophones_4096"] {
        let (tsv, count, keys) = fixture(case);
        let (_dir, path) = temp_dict(&tsv);
        let mut host = Host::new(&path);
        let frame = host.feed(keys);
        let total = host.total();
        assert!(total > 1);
        assert_eq!(frame.candidates[0].text, "测0000".as_bytes());
        assert!(frame.retained_bytes() > 0);
        let start = Instant::now();
        black_box(host.page(1));
        eprintln!(
            "focused fixture_entries={} observed_total={} one_navigation_ns={}",
            count.unwrap(),
            total,
            start.elapsed().as_nanos()
        );
    }
}

fn command(program: &str, args: &[&str]) -> String {
    let result = Command::new(program).args(args).output().unwrap();
    assert!(result.status.success(), "metadata command failed");
    String::from_utf8(result.stdout).unwrap().trim().to_owned()
}

fn sha256(input: &[u8]) -> String {
    let mut child = Command::new("/usr/bin/shasum")
        .args(["-a", "256"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success());
    String::from_utf8(out.stdout)
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .to_owned()
}

fn json_string(value: &str) -> String {
    let mut out = String::from("\"");
    for ch in value.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c < ' ' => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

struct Identity {
    commit: String,
    tree: String,
    metadata: String,
}

impl Identity {
    fn capture() -> Self {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
        let root_arg = root.to_str().unwrap();
        let commit = command("git", &["-C", root_arg, "rev-parse", "HEAD"]);
        let list = command(
            "git",
            &[
                "-C",
                root_arg,
                "ls-files",
                "--",
                "Cargo.toml",
                "Cargo.lock",
                "core",
            ],
        );
        let mut paths: Vec<&str> = list
            .lines()
            .filter(|p| {
                p.ends_with(".rs") || p.ends_with("Cargo.toml") || p.ends_with("Cargo.lock")
            })
            .collect();
        // 新文件在暂存前也纳入身份，不把 report / budget / 词文本纳入源指纹。
        paths.push("core/crates/ffi/tests/navigation_perf.rs");
        paths.sort_unstable();
        paths.dedup();
        let mut input = Vec::new();
        for path in paths {
            let data = std::fs::read(root.join(path)).unwrap();
            input.extend_from_slice(path.as_bytes());
            input.push(0);
            input.extend_from_slice(sha256(&data).as_bytes());
            input.push(b'\n');
        }
        let tree = sha256(&input);
        let metadata = metadata();
        Self {
            commit,
            tree,
            metadata,
        }
    }
}

fn metadata() -> String {
    let values = [
        command("rustc", &["--version"]),
        command("cargo", &["--version"]),
        command("swift", &["--version"]),
        command("/usr/bin/sw_vers", &["-productVersion"]),
        command("/usr/bin/sw_vers", &["-buildVersion"]),
        command("/usr/sbin/sysctl", &["-n", "hw.model"]),
        command("/usr/bin/uname", &["-m"]),
    ]
    .map(|s| json_string(&s));
    format!(
        concat!(
            "{{\"tool_versions\":{{\"rustc\":{},\"cargo\":{},\"swift\":{}}},",
            "\"os\":\"macOS\",\"os_version\":{},\"os_build\":{},\"machine\":{},\"architecture\":{},",
            "\"build\":\"release\",\"scope\":\"existing_host_process_and_owned_frame_copy_no_swift_queue_or_layout\",",
            "\"page_size\":1,\"font\":null,\"font_postscript\":null,\"font_size\":null,\"width\":null,\"scale\":null,",
            "\"logical_100hz_injection\":true,\"event_now_ms\":null,\"budget_cycle_ms\":10,",
            "\"event_timing\":\"burst_microbenchmark_unpaced_now_ms_advances_10_per_event\",",
            "\"allocation_accounting\":\"process_requested_layout_bytes_instrumented_realloc_conservative_overlap\",",
            "\"retained_scope\":\"owned_consumer_snapshot_capacity_excludes_opaque_host_and_stack\",",
            "\"peak_allocation_scope\":\"increment_above_pre_operation_live_including_host_full_materialization_temporaries\",",
            "\"rss_scope\":\"process_cumulative_getrusage_high_water_bytes_not_phys_footprint\"}}"
        ),
        values[0], values[1], values[2], values[3], values[4], values[5], values[6]
    )
}

// Darwin rusage：两个 timeval 与十四个 long；ru_maxrss 在 Darwin 的单位为 bytes。
#[cfg(target_os = "macos")]
#[repr(C)]
struct Rusage {
    timeval: [i64; 4],
    counters: [i64; 14],
}
#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn getrusage(who: i32, usage: *mut Rusage) -> i32;
}

fn peak_rss() -> Option<u64> {
    #[cfg(target_os = "macos")]
    {
        let mut usage = Rusage {
            timeval: [0; 4],
            counters: [0; 14],
        };
        // SAFETY：完整 Darwin rusage 布局的可写存储；RUSAGE_SELF = 0。
        assert_eq!(unsafe { getrusage(0, &mut usage) }, 0);
        Some(u64::try_from(usage.counters[0]).unwrap())
    }
    #[cfg(not(target_os = "macos"))]
    None
}

fn percentiles(mut values: Vec<u64>) -> String {
    assert!(!values.is_empty());
    values.sort_unstable();
    let p = |q: usize| values[(values.len() * q).div_ceil(100) - 1];
    format!("{{\"p50\":{},\"p95\":{},\"p99\":{}}}", p(50), p(95), p(99))
}

fn prepare(host: &mut Host, keys: &str, op: &str) {
    if op == "cold_publish" {
        host.reset_feed(keys);
        host.process(event(LX_EV_BACKSPACE, 0, 0));
    }
}

fn operation(host: &mut Host, keys: &str, op: &str, i: usize, _total: usize) -> usize {
    match op {
        "warm_navigation" => {
            let delta = if i.is_multiple_of(2) { 1 } else { -1 };
            let frame = black_box(host.page(delta));
            assert_eq!(frame.window_start, if delta == 1 { 1 } else { 0 });
            frame.retained_bytes()
        }
        "cold_publish" => {
            let key = u64::from(*keys.as_bytes().last().unwrap());
            let frame = black_box(host.process(event(LX_EV_CHAR, key, 0)));
            frame.retained_bytes()
        }
        "rebuild" => black_box(host.reset_feed(keys)).retained_bytes(),
        // 既有 publish_frame 已完整物化 Engine 全表；allocator 在销毁该全表前记录
        // 临时峰值。仅复制真实发布的一页，不伪称已有全表 FFI query 或 Swift 布局。
        "memory" => black_box(host.page(0)).retained_bytes(),
        _ => panic!("unknown operation"),
    }
}

struct Observation {
    timings: Vec<u64>,
    intervals: Vec<u64>,
    warmups: usize,
    samples: usize,
    peak_allocated: usize,
    allocation_calls: usize,
    allocated_bytes: usize,
    retained: usize,
}

fn observe(host: &mut Host, keys: &str, op: &str, total: usize) -> Observation {
    let mut result = Observation {
        timings: Vec::with_capacity(SAMPLES),
        intervals: Vec::with_capacity(SAMPLES - 1),
        warmups: 0,
        samples: 0,
        peak_allocated: 0,
        allocation_calls: 0,
        allocated_bytes: 0,
        retained: 0,
    };
    for i in 0..WARMUPS {
        prepare(host, keys, op);
        black_box(operation(host, keys, op, i, total));
        result.warmups += 1;
    }
    let mut previous = None;
    for i in 0..SAMPLES {
        prepare(host, keys, op);
        let base = begin_allocations();
        let start = Instant::now();
        let retained = black_box(operation(host, keys, op, i, total));
        let elapsed = start.elapsed().as_nanos() as u64;
        let (peak, calls, bytes) = end_allocations(base);
        if let Some(prev) = previous {
            result
                .intervals
                .push(start.duration_since(prev).as_nanos() as u64);
        }
        previous = Some(start);
        result.timings.push(elapsed);
        result.samples += 1;
        result.peak_allocated = result.peak_allocated.max(peak);
        result.allocation_calls += calls;
        result.allocated_bytes += bytes;
        result.retained = result.retained.max(retained);
    }
    result
}

#[allow(clippy::too_many_arguments)]
fn emit(
    case: &str,
    op: &str,
    round: usize,
    identity: &Identity,
    hash: &str,
    count: Option<usize>,
    total: usize,
    result: Observation,
) {
    let rss = peak_rss().map_or("null".to_owned(), |n| n.to_string());
    let timing = if op == "memory" {
        "null".to_owned()
    } else {
        percentiles(result.timings)
    };
    println!(
        concat!(
            "NAV_PERF {{\"schema_version\":1,\"probe\":\"ffi\",\"case_id\":{},\"category\":\"real-FFI\",",
            "\"operation\":{},\"round\":{},\"warmup_count\":{},\"sample_count\":{},\"fixture_sha256\":{},",
            "\"fixture_entry_count\":{},\"actual_total\":{},\"source_commit\":{},\"source_tree_sha256\":{},",
            "\"metadata\":{},\"timing_ns\":{},\"memory\":{{\"peak_process_rss_bytes\":{},\"retained_bytes\":{},",
            "\"peak_allocated_bytes\":{},\"allocation_calls\":{},\"allocated_bytes\":{}}},",
            "\"observed_intercall_ns\":{}}}"
        ),
        json_string(case),
        json_string(op),
        round,
        result.warmups,
        result.samples,
        json_string(hash),
        count.map_or("null".to_owned(), |n| n.to_string()),
        total,
        json_string(&identity.commit),
        json_string(&identity.tree),
        identity.metadata,
        timing,
        rss,
        result.retained,
        result.peak_allocated,
        result.allocation_calls,
        result.allocated_bytes,
        percentiles(result.intervals)
    );
}

#[test]
#[ignore = "完整 release 实测：每 case/operation 100 warmups + 10000 samples，五轮；由 shared guard 运行"]
#[allow(clippy::assertions_on_constants)]
fn real_ffi_navigation_measurement() {
    assert!(
        !cfg!(debug_assertions),
        "measurement requires release build"
    );
    assert!(
        cfg!(target_os = "macos"),
        "RSS / OS metadata currently macOS-only"
    );
    // --test-threads=1 的 libtest 测试名前缀没有换行；确保首条也是行首 NAV_PERF。
    println!();
    let identity = Identity::capture();
    for round in 0..ROUNDS {
        for case in CASES {
            let (tsv, count, keys) = fixture(case);
            let hash = sha256(tsv.as_bytes());
            let (_dir, dict) = temp_dict(&tsv);
            for op in OPS {
                let mut host = Host::new(&dict);
                host.feed(keys);
                let total = host.total();
                assert!(total > 1, "fixture must navigate at least two candidates");
                let result = observe(&mut host, keys, op, total);
                emit(case, op, round, &identity, &hash, count, total, result);
            }
        }
    }
}
