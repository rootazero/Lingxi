//! 安装词库（真实 `base.lx`）上的 FFI 调用延迟探针。
//!
//! 口径（读数字前先读这里）：
//!
//! - 只测 **Rust FFI 入口的调用耗时**：`lx_host_create` / `lx_host_process`
//!   （char / backspace / move_page）/ `lx_host_query_slice`。
//! - **不含** AppKit 事件分发 → 候选面板可见的完整 IME 路径，不含 Swift 宿主、
//!   输入法进程启动、系统按键事件注入、云网络、本地模型推理。
//! - 不使用用户配置、不启用 learner（`learn_dir` 为空）、不启用 AI / 网络：
//!   探针自建独立 `LxHost`，只读打开词库文件。
//! - 每个样本前先 `LX_EV_RESET` 回到同一初始状态（组成清空、窗口/高亮归零），
//!   使样本之间可比；准备动作（reset + 前缀键入）**不计入**被测区间。
//! - 分位数用 nearest-rank（每个样本都参与排序，不近似、不丢离群点），warmup 与
//!   采样分离。
//!
//! 用法：
//!
//! ```text
//! LINGXI_INSTALLED_DICT=/path/to/base.lx \
//!   cargo run --release -p ffi --example installed_dictionary_latency -- \
//!   [--dict PATH] [--warmup 200] [--samples 2000] [--init-rounds 5] [--page-size 9] \
//!   [--english PATH] [--emoji PATH] [--query-batch 1] [--scheme NAME] [--operation NAME]
//! ```
//!
//! 给出 `--english` / `--emoji` 时额外输出 `INSTDICT_LATENCY_ENHANCED_OP`：同一组按键
//! （`applic`、常见两字母英文前缀、`ok`、中文 emoji 来源词与 `nihao` 对照）分别在
//! `baseline`（不加载英文/emoji 资源）、`toggles_off`（加载但两个开关关闭）、`enhanced`
//! （加载且开启）三种宿主配置下测量，便于直接对比增强带来的增量。仍只测 Rust FFI。
//!
//! 输出为 `INSTDICT_LATENCY_*` 前缀的 JSON 行，可直接重跑对比。任一步失败打印
//! `INSTDICT_LATENCY_ERROR` 并以退出码 1 结束，不输出假数字。

use core::mem::size_of;
use core::ptr;
use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::Instant;

use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_EMOJI, LX_EV_BACKSPACE, LX_EV_CHAR,
    LX_EV_ENTER, LX_EV_MOVE_PAGE, LX_EV_RESET, LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame,
    LxHostConfig, LxSliceRequest, LxSliceResult, LxStatus,
};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_process, lx_host_query_slice};
use pinyin::{BuiltinDoublePinyin, DoublePinyinScheme, InputScheme, syllable};

const WARMUP_DEFAULT: usize = 200;
const SAMPLES_DEFAULT: usize = 2000;
const INIT_ROUNDS_DEFAULT: usize = 5;
const PAGE_SIZE_DEFAULT: u32 = 9;
const QUERY_BATCH_DEFAULT: usize = 1;
const OPERATIONS: [&str; 5] = [
    "key_tail_char",
    "typing_full",
    "key_backspace",
    "l1_first_page_query",
    "l1_next_page_nav",
];

/// 主矩阵的唯一方案清单；FIXTURE 元数据与实际测量用例共用，避免二者漂移。
const SCHEMES: [(&str, u32); 8] = [
    ("quanpin", 0),
    ("xiaohe", 1),
    ("ziranma", 2),
    ("microsoft", 3),
    ("sogou", 4),
    ("abc", 5),
    ("jiajia", 6),
    ("ziguang", 7),
];

/// 被测词条：中文文本 + 音节序列（音节序列用于按方案编码成按键）。
const WORDS: [(&str, &[&str]); 3] = [
    ("你好", &["ni", "hao"]),
    ("飞翔", &["fei", "xiang"]),
    ("组织", &["zu", "zhi"]),
];

/// Production composition cap (`core/crates/engine/src/constants.rs`). The pathological
/// matrix always fills exactly this many accepted raw keys.
const PATHOLOGICAL_CAP: usize = 48;
/// Display-only long key string from the approved spec. It must never be substituted
/// into a candidate path; the display benchmark calls the production projection directly.
const PATHOLOGICAL_DISPLAY_KEYS: usize = 256;

/// 英文 raw-key 用例：`applic` 补全、常见两字母前缀（补全区间最宽）、`ok` 精确词 + emoji。
const ENGLISH_KEYS: [&str; 7] = ["applic", "ap", "co", "th", "re", "in", "ok"];

/// 中文 emoji 来源词（批准覆盖表）与无 emoji 的 `你好` 对照。
const EMOJI_SOURCES: [(&str, &[&str]); 8] = [
    ("哈哈", &["ha", "ha"]),
    ("高兴", &["gao", "xing"]),
    ("可爱", &["ke", "ai"]),
    ("水果", &["shui", "guo"]),
    ("拥抱", &["yong", "bao"]),
    ("信用卡", &["xin", "yong", "ka"]),
    ("牛", &["niu"]),
    ("你好", &["ni", "hao"]),
];

/// 宿主的本地候选增强配置。
#[derive(Clone, Copy)]
enum Mode {
    /// 不加载英文/emoji 资源：与增强前的探针口径一致。
    Baseline,
    /// 加载资源但两个开关都关闭（用户在设置中关掉增强）。
    TogglesOff,
    /// 加载资源且两个开关都开启（产品默认）。
    Enhanced,
}

impl Mode {
    const ALL: [Mode; 3] = [Mode::Baseline, Mode::TogglesOff, Mode::Enhanced];

    fn name(self) -> &'static str {
        match self {
            Mode::Baseline => "baseline",
            Mode::TogglesOff => "toggles_off",
            Mode::Enhanced => "enhanced",
        }
    }
}

fn main() {
    let args = match Args::parse(std::env::args().skip(1)) {
        Ok(args) => args,
        Err(message) => fail(&message),
    };
    let dict_meta = match DictMeta::read(&args.dict) {
        Ok(meta) => meta,
        Err(message) => fail(&message),
    };

    println!(
        "INSTDICT_LATENCY_PROTOCOL {{\"probe\":\"installed_dictionary_latency\",\"version\":3,\
\"abi_version\":{LX_ABI_VERSION},\"host_config_version\":{LX_HOST_CONFIG_VERSION},\
\"quantile\":\"nearest-rank\",\"units\":\"operation_specific\",\"page_size\":{},\"warmup\":{},\
\"samples\":{},\"init_rounds\":{},\"query_batch\":{},\"query_batch_applies_to\":\"l1_first_page_query\",\"mode\":{},\"scheme_filter\":{},\"operation_filter\":{}}}",
        args.page_size,
        args.warmup,
        args.samples,
        args.init_rounds,
        args.query_batch,
        json_string(if args.pathological {
            "pathological"
        } else {
            "ordinary"
        }),
        optional_json_string(args.scheme.as_deref()),
        optional_json_string(args.operation.as_deref())
    );
    println!("INSTDICT_LATENCY_ENV {}", env_json());
    println!(
        "INSTDICT_LATENCY_SCOPE {{\
\"measures\":\"Rust FFI calls on this process's calling thread\",\
\"includes\":[\"lx_host_create\",\"lx_host_process(LX_EV_CHAR|LX_EV_BACKSPACE|LX_EV_MOVE_PAGE)\",\"lx_host_query_slice\"],\
\"excludes\":[\"AppKit/Swift host\",\"IME key event delivery\",\"candidate panel render\",\"IME process launch\",\
\"cloud network\",\"local AI model\",\"end-to-end visible latency\",\"keyboard hardware\"],\
\"state_reset_per_sample\":\"LX_EV_RESET + prefix typing, untimed\",\
\"l2\":\"not measured: no public FFI entry for L2 prepare/install; it needs the AI wire proposal path, which this probe must not enable\",\
\"learner\":\"disabled (learn_dir empty)\",\
\"ai\":\"disabled (no AiHost state touched, no network)\",\
\"config\":\"independent LxHost, no user settings/credentials read\"}}"
    );
    println!(
        "INSTDICT_LATENCY_FIXTURE {{\"dict_path\":{},\"size_bytes\":{},\"sha256\":{},\"mtime_unix\":{},\
\"format\":\"lx container (mmap)\",\"read_only\":true,\"learn_dir\":null,\"jianpin_enabled\":1,\
\"page_size\":{},\"scheme_matrix\":[{}]}}",
        json_string(&dict_meta.path),
        dict_meta.size_bytes,
        json_string(&dict_meta.sha256),
        dict_meta.mtime_unix,
        args.page_size,
        SCHEMES.map(|(name, _)| json_string(name)).join(",")
    );

    measure_cold_init(&args, &dict_meta);

    if args.pathological {
        run_pathological(&args, &dict_meta);
        println!("INSTDICT_LATENCY_DONE {{\"status\":\"ok\"}}");
        return;
    }

    let mut emitted_operations = 0usize;
    let cases = build_cases(args.scheme.as_deref());
    for case in &cases {
        let host = match create_host(&args, case.scheme_code, Mode::Baseline) {
            Ok(host) => host,
            Err(message) => fail(&message),
        };
        let primary = case.scheme_code == 0;
        match run_case(host, &args, case, primary) {
            Ok(count) => emitted_operations += count,
            Err(message) => {
                unsafe { lx_host_destroy(host) };
                fail(&message);
            }
        }
        unsafe { lx_host_destroy(host) };
    }
    if (args.scheme.is_some() || args.operation.is_some()) && emitted_operations == 0 {
        fail("过滤后的主矩阵没有产生任何操作记录");
    }

    if args.english.is_some() || args.emoji.is_some() {
        run_enhanced(&args);
    } else {
        println!(
            "INSTDICT_LATENCY_SKIP {{\"section\":\"enhanced\",\"reason\":\"no --english/--emoji given\"}}"
        );
    }

    println!("INSTDICT_LATENCY_DONE {{\"status\":\"ok\"}}");
}

// ---------------------------------------------------------------- arguments --

struct Args {
    dict: PathBuf,
    warmup: usize,
    samples: usize,
    init_rounds: usize,
    page_size: u32,
    english: Option<PathBuf>,
    emoji: Option<PathBuf>,
    query_batch: usize,
    scheme: Option<String>,
    operation: Option<String>,
    pathological: bool,
}

impl Args {
    fn parse(mut argv: impl Iterator<Item = String>) -> Result<Args, String> {
        let env_dict = std::env::var("LINGXI_INSTALLED_DICT").ok();
        let mut dict = env_dict.map(PathBuf::from);
        let mut warmup = WARMUP_DEFAULT;
        let mut samples = SAMPLES_DEFAULT;
        let mut init_rounds = INIT_ROUNDS_DEFAULT;
        let mut page_size = PAGE_SIZE_DEFAULT;
        let mut english = None;
        let mut emoji = None;
        let mut query_batch = QUERY_BATCH_DEFAULT;
        let mut scheme = None;
        let mut operation = None;
        let mut pathological = false;
        while let Some(flag) = argv.next() {
            let mut value = || argv.next().ok_or_else(|| format!("{flag} 缺少取值"));
            match flag.as_str() {
                "--dict" => dict = Some(PathBuf::from(value()?)),
                "--warmup" => warmup = parse_usize(&value()?, flag.as_str())?,
                "--samples" => samples = parse_usize(&value()?, flag.as_str())?,
                "--init-rounds" => init_rounds = parse_usize(&value()?, flag.as_str())?,
                "--english" => english = Some(PathBuf::from(value()?)),
                "--emoji" => emoji = Some(PathBuf::from(value()?)),
                "--query-batch" => {
                    query_batch = parse_usize(&value()?, flag.as_str())?;
                    if query_batch == 0 {
                        return Err("--query-batch 必须大于 0".to_string());
                    }
                }
                "--scheme" => {
                    let selected = value()?;
                    if !SCHEMES.iter().any(|(name, _)| *name == selected) {
                        return Err(format!("未知方案 {selected}"));
                    }
                    scheme = Some(selected);
                }
                "--operation" => {
                    let selected = value()?;
                    if !OPERATIONS.contains(&selected.as_str()) {
                        return Err(format!("未知算子 {selected}"));
                    }
                    operation = Some(selected);
                }
                "--pathological" => pathological = true,
                "--page-size" => {
                    let raw = parse_usize(&value()?, flag.as_str())?;
                    page_size = u32::try_from(raw)
                        .ok()
                        .filter(|size| (1..=64).contains(size))
                        .ok_or_else(|| "--page-size 必须在 1..=64".to_string())?;
                }
                other => return Err(format!("未知参数 {other}")),
            }
        }
        let dict = dict.ok_or_else(|| {
            "缺少词库路径：用 --dict PATH 或环境变量 LINGXI_INSTALLED_DICT".to_string()
        })?;
        if let (Some(scheme), Some(operation)) = (scheme.as_deref(), operation.as_deref())
            && scheme != "quanpin"
            && !["key_tail_char", "l1_first_page_query"].contains(&operation)
        {
            return Err(format!(
                "过滤组合为空：方案 {scheme} 不支持算子 {operation}（该算子仅属于 quanpin）"
            ));
        }
        if pathological && operation.is_some() {
            return Err("--pathological 自带固定算子，不能与 --operation 同用".to_string());
        }
        if pathological && (english.is_some() || emoji.is_some()) {
            return Err(
                "--pathological 不加载英文/emoji 资源，不能与 --english/--emoji 同用".to_string(),
            );
        }
        Ok(Args {
            dict: absolute(&dict)?,
            warmup,
            samples,
            init_rounds,
            page_size,
            english: english.as_deref().map(absolute).transpose()?,
            emoji: emoji.as_deref().map(absolute).transpose()?,
            query_batch,
            scheme,
            operation,
            pathological,
        })
    }
}

/// `lx_host_create` only accepts absolute paths; resolve relative CLI paths up front.
fn absolute(path: &Path) -> Result<PathBuf, String> {
    std::fs::canonicalize(path).map_err(|error| format!("无法解析路径 {}：{error}", path.display()))
}

fn parse_usize(raw: &str, flag: &str) -> Result<usize, String> {
    raw.parse::<usize>()
        .map_err(|error| format!("{flag} 取值非法（{raw}）：{error}"))
}

// ------------------------------------------------------------------ fixture --

struct DictMeta {
    path: String,
    size_bytes: u64,
    sha256: String,
    mtime_unix: u64,
}

impl DictMeta {
    fn read(path: &Path) -> Result<DictMeta, String> {
        let metadata = std::fs::metadata(path)
            .map_err(|error| format!("读不到词库 {}：{error}", path.display()))?;
        if !metadata.is_file() {
            return Err(format!("词库路径不是普通文件：{}", path.display()));
        }
        let bytes = std::fs::read(path)
            .map_err(|error| format!("读词库失败 {}：{error}", path.display()))?;
        let mtime_unix = metadata
            .modified()
            .ok()
            .and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |delta| delta.as_secs());
        Ok(DictMeta {
            path: path.display().to_string(),
            size_bytes: metadata.len(),
            sha256: sha256_hex(&bytes),
            mtime_unix,
        })
    }
}

/// 冷启动：独立建宿主（打开 + mmap + 解析 + 构造引擎），逐轮列出毫秒，**不做分位数外推**。
fn measure_cold_init(args: &Args, meta: &DictMeta) {
    let mut each_ms = Vec::with_capacity(args.init_rounds);
    for _ in 0..args.init_rounds {
        let started = Instant::now();
        let host = match create_host(args, 0, Mode::Baseline) {
            Ok(host) => host,
            Err(message) => fail(&message),
        };
        let elapsed_ns = dur_ns(started);
        unsafe { lx_host_destroy(host) };
        each_ms.push(round_ms(elapsed_ns));
    }
    println!(
        "INSTDICT_LATENCY_INIT {{\"op\":\"lx_host_create\",\"dict_size_bytes\":{},\"rounds\":{},\
\"each_ms\":{},\"note\":\"cold open+mmap+parse+Engine::new per round; first round may include page-cache misses; not a quantile claim\"}}",
        meta.size_bytes,
        args.init_rounds,
        f64_list(&each_ms)
    );
}

// ------------------------------------------------------------------- cases --

struct Case {
    scheme_code: u32,
    scheme_name: &'static str,
    word: &'static str,
    keys: Vec<u8>,
    encode_note: &'static str,
}

fn build_cases(scheme_filter: Option<&str>) -> Vec<Case> {
    let mut cases = Vec::new();
    for (scheme_name, scheme_code) in SCHEMES {
        if scheme_filter.is_some_and(|selected| selected != scheme_name) {
            continue;
        }
        for (word, syllables) in WORDS {
            let keys = match encode_keys(scheme_name, syllables) {
                Ok(keys) => keys,
                Err(message) => fail(&message),
            };
            cases.push(Case {
                scheme_code,
                scheme_name,
                word,
                keys,
                encode_note: if scheme_code == 0 {
                    "full-pinyin letters"
                } else {
                    "shuangpin two-key encoding from pinyin tables"
                },
            });
        }
    }
    cases
}

/// 按方案把音节序列编码成按键串：全拼直接拼音节，双拼按引擎同一张键位表编码。
fn encode_keys(scheme_name: &str, syllables: &[&str]) -> Result<Vec<u8>, String> {
    if scheme_name == "quanpin" {
        let mut keys = String::new();
        for syllable_text in syllables {
            keys.push_str(syllable_text);
        }
        return Ok(keys.into_bytes());
    }
    let which = BuiltinDoublePinyin::from_name(scheme_name)
        .ok_or_else(|| format!("未知双拼方案 {scheme_name}"))?;
    let table = DoublePinyinScheme::builtin(which)
        .ok_or_else(|| format!("方案 {scheme_name} 没有内建键位表"))?;
    let mut keys = Vec::with_capacity(syllables.len() * 2);
    for syllable_text in syllables {
        let id = syllable::syllable_id(syllable_text)
            .ok_or_else(|| format!("音节 {syllable_text} 不在音节表内"))?;
        let pair = table
            .encode(id)
            .ok_or_else(|| format!("方案 {scheme_name} 编码不出音节 {syllable_text}"))?;
        keys.extend_from_slice(&pair);
    }
    Ok(keys)
}

// --------------------------------------------------------- pathological --

/// One pathological identity. `case` is stable output vocabulary; `detail` explains
/// how the 48 bytes were built without changing the measured candidate path.
struct PathologicalCase {
    scheme_code: u32,
    scheme_name: &'static str,
    case: &'static str,
    keys: Vec<u8>,
    detail: String,
}

fn build_pathological_cases(scheme_filter: Option<&str>) -> Result<Vec<PathologicalCase>, String> {
    let mut cases = Vec::new();
    for (scheme_name, scheme_code) in SCHEMES {
        // Quanpin is not a shuangpin scheme; the pathological matrix is the approved
        // seven-scheme double-pinyin matrix only.
        if scheme_code == 0 || scheme_filter.is_some_and(|selected| selected != scheme_name) {
            continue;
        }
        let valid_pair = encode_keys(scheme_name, &["ma"])?;
        if valid_pair.len() != 2 {
            return Err(format!(
                "方案 {scheme_name} 的有效双拼对不是 2 键：{valid_pair:?}"
            ));
        }

        let mut repeated = Vec::with_capacity(PATHOLOGICAL_CAP);
        while repeated.len() < PATHOLOGICAL_CAP {
            repeated.extend_from_slice(&valid_pair);
        }
        repeated.truncate(PATHOLOGICAL_CAP);
        cases.push(PathologicalCase {
            scheme_code,
            scheme_name,
            case: "valid_repeated_syllables",
            keys: repeated,
            detail: format!(
                "\"ma\" 双拼对 {} 重复 {} 次，截到 48 键",
                key_text(&valid_pair),
                PATHOLOGICAL_CAP / valid_pair.len()
            ),
        });

        let invalid_pair = invalid_exact_pair(scheme_name)?;
        let mut invalid = Vec::with_capacity(PATHOLOGICAL_CAP);
        while invalid.len() < PATHOLOGICAL_CAP {
            invalid.extend_from_slice(&invalid_pair);
        }
        invalid.truncate(PATHOLOGICAL_CAP);
        cases.push(PathologicalCase {
            scheme_code,
            scheme_name,
            case: "invalid_exact_pair",
            keys: invalid,
            detail: format!(
                "{} 在本方案 decode_pair 无 Exact 边，重复 {} 次",
                key_text(&invalid_pair),
                PATHOLOGICAL_CAP / invalid_pair.len()
            ),
        });

        // Interior repeated-separator run between valid pairs, ending on the second key of
        // a complete pair. 10 pairs + 8 separators + 10 pairs = exactly 48 keys.
        let mut separators = Vec::with_capacity(PATHOLOGICAL_CAP);
        for _ in 0..10 {
            separators.extend_from_slice(&valid_pair);
        }
        separators.extend(std::iter::repeat_n(b'\'', 8));
        for _ in 0..10 {
            separators.extend_from_slice(&valid_pair);
        }
        if separators.len() != PATHOLOGICAL_CAP {
            return Err(format!(
                "方案 {scheme_name} 分隔符用例长度为 {}，应为 48",
                separators.len()
            ));
        }
        cases.push(PathologicalCase {
            scheme_code,
            scheme_name,
            case: "repeated_separators",
            keys: separators,
            detail: format!(
                "{} 重复 10 次 + 8 个内部分隔符 + {} 重复 10 次；末键为完整双拼对的第二键",
                key_text(&valid_pair),
                key_text(&valid_pair)
            ),
        });
    }
    if cases.is_empty() {
        return Err("病理矩阵过滤后没有用例".to_string());
    }
    Ok(cases)
}

/// Derive an Exact-invalid 2-byte pair from the same table the engine uses.
/// Iteration is deterministic (`aa`, `ab`, ...) so captured identities are stable.
fn invalid_exact_pair(scheme_name: &str) -> Result<[u8; 2], String> {
    let which = BuiltinDoublePinyin::from_name(scheme_name)
        .ok_or_else(|| format!("未知双拼方案 {scheme_name}"))?;
    let table = which.table();
    for first in b'a'..=b'z' {
        for second in b'a'..=b'z' {
            if table.decode_pair(first, second).is_none() {
                return Ok([first, second]);
            }
        }
    }
    Err(format!("方案 {scheme_name} 找不到非法的双拼对"))
}

/// One display identity from the approved §8 matrix: short valid, long valid 256,
/// invalid pair, and separator coverage. Built from the same production table lookup
/// as the candidate matrix, but timed through the pinyin projection directly (no host).
struct DisplayCase {
    scheme_code: u32,
    scheme_name: &'static str,
    case: &'static str,
    keys: Vec<u8>,
    detail: String,
}

fn build_display_cases(scheme_filter: Option<&str>) -> Result<Vec<DisplayCase>, String> {
    let mut cases = Vec::new();
    for (scheme_name, scheme_code) in SCHEMES {
        if scheme_code == 0 || scheme_filter.is_some_and(|selected| selected != scheme_name) {
            continue;
        }
        let valid_pair = encode_keys(scheme_name, &["ma"])?;
        if valid_pair.len() != 2 {
            return Err(format!(
                "方案 {scheme_name} 的有效双拼对不是 2 键：{valid_pair:?}"
            ));
        }

        cases.push(DisplayCase {
            scheme_code,
            scheme_name,
            case: "short_valid",
            keys: valid_pair.clone(),
            detail: format!("\"ma\" 双拼对 {}（2 键）", key_text(&valid_pair)),
        });

        let mut long = Vec::with_capacity(PATHOLOGICAL_DISPLAY_KEYS);
        while long.len() < PATHOLOGICAL_DISPLAY_KEYS {
            long.extend_from_slice(&valid_pair);
        }
        long.truncate(PATHOLOGICAL_DISPLAY_KEYS);
        cases.push(DisplayCase {
            scheme_code,
            scheme_name,
            case: "long_valid_256",
            keys: long,
            detail: format!(
                "\"ma\" 双拼对重复到 256 键（{} 个完整 pair）",
                PATHOLOGICAL_DISPLAY_KEYS / valid_pair.len()
            ),
        });

        let invalid_pair = invalid_exact_pair(scheme_name)?;
        cases.push(DisplayCase {
            scheme_code,
            scheme_name,
            case: "invalid_pair",
            keys: invalid_pair.to_vec(),
            detail: format!(
                "{} 在本方案 decode_pair 无 Exact 边",
                key_text(&invalid_pair)
            ),
        });

        // Leading separator, pair'pair, consecutive interior separators, and an
        // absorbed trailing separator: the approved display separator coverage.
        let mut separators = vec![b'\''];
        separators.extend_from_slice(&valid_pair);
        separators.push(b'\'');
        separators.extend_from_slice(&valid_pair);
        separators.extend_from_slice(b"''");
        separators.extend_from_slice(&valid_pair);
        separators.push(b'\'');
        cases.push(DisplayCase {
            scheme_code,
            scheme_name,
            case: "separators",
            keys: separators,
            detail: format!(
                "开头分隔符 + {}'{} + 连续 '' + {} + 尾分隔符",
                key_text(&valid_pair),
                key_text(&valid_pair),
                key_text(&valid_pair)
            ),
        });
    }
    if cases.is_empty() {
        return Err("display matrix 过滤后没有用例".to_string());
    }
    Ok(cases)
}

fn run_display_benchmark(args: &Args) {
    let cases = match build_display_cases(args.scheme.as_deref()) {
        Ok(cases) => cases,
        Err(message) => fail(&message),
    };
    println!(
        "INSTDICT_LATENCY_DISPLAY_SCOPE {{\"display_protocol_version\":1,\"measurement\":\"pinyin::InputScheme::display_pinyin only; no FFI host or composition state\",\
\"source\":\"same built-in table lookup as the candidate matrix\",\"metrics\":[\"display_projection\"],\
\"units\":\"ns_per_call\",\"candidate_cap_independent\":true,\"page_size_independent\":true,\
\"state_reset_per_sample\":\"none (pure projection; scheme handle built once)\",\
\"timing\":\"single display_pinyin call with black_box input/output\",\"comparison\":\"compare input identities and percentiles; display text may change intentionally and is reported by sha256 only\",\
\"warmup\":{},\"samples\":{},\"identity_count\":{},\"cases\":[\"short_valid\",\"long_valid_256\",\"invalid_pair\",\"separators\"]}}",
        args.warmup,
        cases.len() / 4,
        cases.len()
    );

    for case in &cases {
        let scheme = match InputScheme::by_name(case.scheme_name) {
            Some(scheme) => scheme,
            None => fail(&format!("未知双拼方案 {}", case.scheme_name)),
        };
        let (mut ns, display) = measure_display(&scheme, &case.keys, args);
        ns.sort_unstable();
        println!(
            "INSTDICT_LATENCY_DISPLAY_OP {{\"metric\":\"display_projection\",\"scheme\":\"{}\",\"scheme_code\":{},\"case\":{},\"detail\":{},\"keys\":{},\"key_count\":{},\"keys_sha256\":{},\"warmup\":{},\"samples\":{},\"quantile\":\"nearest-rank\",\"units\":\"ns_per_call\",\"candidate_cap_independent\":true,\
\"display_len\":{},\"display_sha256\":{}{}}}",
            case.scheme_name,
            case.scheme_code,
            json_string(case.case),
            json_string(&case.detail),
            json_string(&key_text(&case.keys)),
            case.keys.len(),
            json_string(&sha256_hex(&case.keys)),
            args.warmup,
            args.samples,
            display.len(),
            json_string(&sha256_hex(display.as_bytes())),
            percentile_json(&ns)
        );
    }
}

/// Warmup is separate from sampling; the returned string is the final observed display.
fn measure_display(scheme: &InputScheme, keys: &[u8], args: &Args) -> (Vec<u64>, String) {
    let mut ns = Vec::with_capacity(args.samples);
    let mut last = String::new();
    for index in 0..args.warmup + args.samples {
        let started = Instant::now();
        let text = black_box(scheme.display_pinyin(black_box(keys)));
        let elapsed = dur_ns(started);
        black_box(&text);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        last = text;
    }
    (ns, last)
}

fn run_pathological(args: &Args, dict_meta: &DictMeta) {
    let cases = match build_pathological_cases(args.scheme.as_deref()) {
        Ok(cases) => cases,
        Err(message) => fail(&message),
    };
    let scheme_names: Vec<&str> = cases.iter().map(|case| case.scheme_name).collect();
    let case_names: Vec<&str> = cases.iter().map(|case| case.case).collect();
    println!(
        "INSTDICT_LATENCY_PATHOLOGICAL_SCOPE {{\"dict_sha256\":{},\"dict_size_bytes\":{},\
\"production_candidate_cap\":{},\"identity_count\":{},\"cases\":{},\"case_names\":[{}],\"schemes\":[{}],\
\"metrics\":[\"key48_candidate_generation\",\"l1_first_page_query\"],\
\"pathological_protocol_version\":2,\
\"measurement\":\"Rust FFI calls only; acceptance checks are untimed and happen before timing\",\
\"key48_state_reset_per_sample\":\"LX_EV_RESET + 47-key prefix typing, untimed\",\
\"key48_timing\":\"final (48th) key only\",\
\"query_state_reset_per_sample\":\"LX_EV_RESET + full 48-key typing, untimed\",\
\"query_timing\":\"lx_host_query_slice(start=0, limit=page_size) only; typing excluded\",\
\"zero_candidate_policy\":\"both metrics are measured even when total_candidates=0; ordinary mode guards are unchanged\",\
\"learner\":\"disabled (learn_dir empty)\",\"acceptance_check\":\"reset, type 48 keys, read raw preedit, append 49th key, verify raw unchanged, then raw Enter readback\",\
\"candidate_query\":\"lx_host_query_slice(start=0, limit=page_size) on the existing composition; distinct from 48th-key candidate generation\",\
\"query_batch\":{},\"query_batch_applies_to\":\"l1_first_page_query\"}}",
        json_string(&dict_meta.sha256),
        dict_meta.size_bytes,
        PATHOLOGICAL_CAP,
        cases.len(),
        cases.len(),
        case_names
            .iter()
            .map(|name| json_string(name))
            .collect::<Vec<_>>()
            .join(","),
        scheme_names
            .iter()
            .map(|name| json_string(name))
            .collect::<Vec<_>>()
            .join(","),
        args.query_batch
    );
    run_display_benchmark(args);

    let mut measured = 0usize;
    for case in &cases {
        let host = match create_host(args, case.scheme_code, Mode::Baseline) {
            Ok(host) => host,
            Err(message) => fail(&message),
        };
        let result = run_pathological_case(host, args, case);
        unsafe { lx_host_destroy(host) };
        match result {
            Ok(count) => measured += count,
            Err(message) => fail(&message),
        }
    }
    if measured == 0 {
        fail("病理矩阵没有产生任何操作记录");
    }
    run_zero_candidate_proof(args);
}

/// Actual zero-candidate proof. No non-empty composition can reach `total_candidates == 0`
/// in baseline mode because the raw-text fallback is always present, so the empty
/// composition is the one production state that truly produces zero candidates. Both
/// pathological metrics are still measured: an empty generation frame (reset) and the
/// existing first-page query. The `PATHOLOGICAL_SKIP` line is informational only.
fn run_zero_candidate_proof(args: &Args) {
    let (scheme_name, scheme_code) = SCHEMES
        .iter()
        .copied()
        .find(|(name, code)| {
            *code != 0
                && args
                    .scheme
                    .as_deref()
                    .is_none_or(|selected| selected == *name)
        })
        .unwrap_or(("xiaohe", 1));
    let host = match create_host(args, scheme_code, Mode::Baseline) {
        Ok(host) => host,
        Err(message) => fail(&message),
    };
    let frame = match process(host, &event(LX_EV_RESET, 0, 0)) {
        Ok(frame) => frame,
        Err(message) => fail(&message),
    };
    let generation = read_frame(frame).generation;
    let slice = match query_slice(host, generation, 0, args.page_size) {
        Ok(slice) => slice,
        Err(message) => fail(&message),
    };
    if slice.total != 0 || slice.count != 0 {
        fail(&format!(
            "空组成应产生零候选，实际 total={} page={}",
            slice.total, slice.count
        ));
    }
    let acceptance = Acceptance {
        accepted_keys: 0,
        raw_readback: true,
        rejected_49th: false,
        enter_readback: false,
        total_candidates: slice.total,
        page_candidates: slice.count,
        has_more: slice.has_more,
    };
    let case = PathologicalCase {
        scheme_code,
        scheme_name,
        case: "empty_composition",
        keys: Vec::new(),
        detail: "空组成是基线模式下唯一真实的零候选状态；raw fallback 使任何非空组成至少 1 个候选"
            .to_string(),
    };
    println!(
        "INSTDICT_LATENCY_PATHOLOGICAL_ZERO_PROOF {{\"scheme\":\"{}\",\"scheme_code\":{},\"total_candidates\":{},\"page_candidates\":{},\"nonempty_zero_candidates_possible\":false,\"reason\":\"raw_text_fallback_always_present\"}}",
        scheme_name, scheme_code, slice.total, slice.count
    );
    println!(
        "INSTDICT_LATENCY_PATHOLOGICAL_SKIP {{\"scheme\":\"{}\",\"scheme_code\":{},\"case\":\"empty_composition\",\"reason\":\"zero_candidates_empty_composition\",\"candidates\":0,\"measured\":true}}",
        scheme_name, scheme_code
    );
    let generation_measured = match measure_reset_generation(host, args) {
        Ok(measured) => measured,
        Err(message) => fail(&message),
    };
    print_pathological_metric(
        &case,
        "key48_candidate_generation",
        args,
        "null",
        &generation_measured,
        &acceptance,
    );
    let query = match measure_first_page_query_empty(host, args) {
        Ok(measured) => measured,
        Err(message) => fail(&message),
    };
    print_pathological_metric(
        &case,
        "l1_first_page_query",
        args,
        &args.query_batch.to_string(),
        &query,
        &acceptance,
    );
    unsafe { lx_host_destroy(host) };
}

fn run_pathological_case(
    host: *mut LxHost,
    args: &Args,
    case: &PathologicalCase,
) -> Result<usize, String> {
    let keys_text = key_text(&case.keys);
    let acceptance = verify_acceptance(host, args.page_size, &case.keys)?;
    println!(
        "INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE {{\"scheme\":\"{}\",\"scheme_code\":{},\"case\":{},\
\"detail\":{},\"keys\":{},\"cap\":{},\"accepted_keys\":{},\"raw_readback\":{},\
\"rejected_49th\":{},\"enter_readback\":{},\"total_candidates\":{},\"page_candidates\":{},\"has_more\":{}}}",
        case.scheme_name,
        case.scheme_code,
        json_string(case.case),
        json_string(&case.detail),
        json_string(&keys_text),
        PATHOLOGICAL_CAP,
        acceptance.accepted_keys,
        acceptance.raw_readback,
        acceptance.rejected_49th,
        acceptance.enter_readback,
        acceptance.total_candidates,
        acceptance.page_candidates,
        acceptance.has_more
    );
    if acceptance.total_candidates == 0 {
        println!(
            "INSTDICT_LATENCY_PATHOLOGICAL_SKIP {{\"scheme\":\"{}\",\"scheme_code\":{},\"case\":{},\
\"reason\":\"zero_candidates_at_full_key\",\"candidates\":0,\"measured\":true}}",
            case.scheme_name,
            case.scheme_code,
            json_string(case.case)
        );
    }

    // 48th-key candidate generation: 47-key prefix untimed, only the final key timed.
    let generation = measure_key_tail(host, &case.keys, args)?;
    print_pathological_metric(
        case,
        "key48_candidate_generation",
        args,
        "null",
        &generation,
        &acceptance,
    );

    // Existing FFI first-page query, measured separately from generation.
    let query = measure_first_page_query(host, &case.keys, args)?;
    print_pathological_metric(
        case,
        "l1_first_page_query",
        args,
        &args.query_batch.to_string(),
        &query,
        &acceptance,
    );
    Ok(2)
}

fn print_pathological_metric(
    case: &PathologicalCase,
    metric: &str,
    args: &Args,
    query_batch: &str,
    measured: &Measured,
    acceptance: &Acceptance,
) {
    println!(
        "INSTDICT_LATENCY_PATHOLOGICAL_OP {{\"metric\":{},\"scheme\":\"{}\",\"scheme_code\":{},\
\"case\":{},\"keys\":{},\"warmup\":{},\"samples\":{},\"quantile\":\"nearest-rank\",\
\"units\":\"ns_per_call\",\"query_batch\":{},\"cap\":{},\"accepted_keys\":{},\
\"total_candidates\":{},\"page_candidates\":{},\"has_more\":{}{}}}",
        json_string(metric),
        case.scheme_name,
        case.scheme_code,
        json_string(case.case),
        json_string(&key_text(&case.keys)),
        args.warmup,
        args.samples,
        query_batch,
        PATHOLOGICAL_CAP,
        acceptance.accepted_keys,
        acceptance.total_candidates,
        measured.page_candidates,
        measured.has_more,
        measured.quantile_json()
    );
}

struct Acceptance {
    accepted_keys: u64,
    raw_readback: bool,
    rejected_49th: bool,
    enter_readback: bool,
    total_candidates: u32,
    page_candidates: u32,
    has_more: u32,
}

/// Acceptance evidence is collected before any timed sample. Raw Enter is used so the
/// check cannot select a candidate or mutate a measured candidate path.
fn verify_acceptance(
    host: *mut LxHost,
    page_size: u32,
    expected: &[u8],
) -> Result<Acceptance, String> {
    reset(host)?;
    let frame = type_keys(host, expected)?;
    let raw = read_preedit_bytes(frame);
    let generation = read_frame(frame).generation;
    let slice = query_slice(host, generation, 0, page_size)?;

    let after_49th = process(host, &char_event(b'z'))?;
    let raw_after_49th = read_preedit_bytes(after_49th);
    let enter = process(host, &event(LX_EV_ENTER, 0, 0))?;
    let commit = read_commit_bytes(enter);

    if raw != expected {
        return Err(format!(
            "接受键回读不符：expected {} bytes {:?}, got {} bytes {:?}",
            expected.len(),
            key_text(expected),
            raw.len(),
            key_text(&raw)
        ));
    }
    if raw_after_49th != raw {
        return Err(format!(
            "第 49 键被接受：48 键后 {:?}，追加后 {:?}",
            key_text(&raw),
            key_text(&raw_after_49th)
        ));
    }
    if commit != expected {
        return Err(format!(
            "Enter 原样回读不符：expected {:?}, got {:?}",
            key_text(expected),
            key_text(&commit)
        ));
    }
    Ok(Acceptance {
        accepted_keys: u64::try_from(raw.len()).unwrap_or(u64::MAX),
        raw_readback: true,
        rejected_49th: true,
        enter_readback: true,
        total_candidates: slice.total,
        page_candidates: slice.count,
        has_more: slice.has_more,
    })
}

fn read_preedit_bytes(frame: *const LxFrame) -> Vec<u8> {
    let frame = unsafe { &*frame };
    if frame.preedit_count == 0 {
        return Vec::new();
    }
    let items =
        unsafe { core::slice::from_raw_parts(frame.preedit_ptr, frame.preedit_count as usize) };
    let mut bytes = Vec::new();
    for item in items {
        if item.text.len == 0 {
            continue;
        }
        let text = unsafe { core::slice::from_raw_parts(item.text.ptr, item.text.len as usize) };
        bytes.extend_from_slice(text);
    }
    bytes
}

fn read_commit_bytes(frame: *const LxFrame) -> Vec<u8> {
    let frame = unsafe { &*frame };
    if frame.commit.len == 0 {
        return Vec::new();
    }
    let bytes = unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    bytes.to_vec()
}

// --------------------------------------------------------------------- run --

/// 一个用例：先探命中（候选总数），再无命中则跳过；命中则跑该用例的算子。
/// 返回实际输出的操作记录数，调用方据此拒绝看似成功的空过滤结果。
fn run_case(host: *mut LxHost, args: &Args, case: &Case, primary: bool) -> Result<usize, String> {
    let probe = probe_case(host, args.page_size, &case.keys)?;
    if probe.total == 0 {
        println!(
            "INSTDICT_LATENCY_SKIP {{\"scheme\":\"{}\",\"scheme_code\":{},\"word\":{},\"keys\":{},\
\"reason\":\"zero_candidates_at_full_key\",\"candidates\":0}}",
            case.scheme_name,
            case.scheme_code,
            json_string(case.word),
            json_string(&key_text(&case.keys))
        );
        return Ok(0);
    }
    let keys_text = key_text(&case.keys);
    let mut emitted_operations = 0usize;

    let ops: &[&str] = if primary {
        &[
            "key_tail_char",
            "typing_full",
            "key_backspace",
            "l1_first_page_query",
            "l1_next_page_nav",
        ]
    } else {
        &["key_tail_char", "l1_first_page_query"]
    };

    for op in ops {
        if args
            .operation
            .as_deref()
            .is_some_and(|selected| selected != *op)
        {
            continue;
        }
        let outcome = match *op {
            "key_tail_char" => measure_key_tail(host, &case.keys, args),
            "typing_full" => measure_typing_full(host, &case.keys, args),
            "key_backspace" => measure_backspace(host, &case.keys, args),
            "l1_first_page_query" => measure_first_page_query(host, &case.keys, args),
            "l1_next_page_nav" => measure_next_page_nav(host, &case.keys, args),
            other => Err(format!("未实现的算子 {other}")),
        }?;
        let (units, query_batch) = operation_metadata(op, args.query_batch);
        println!(
            "INSTDICT_LATENCY_OP {{\"op\":{},\"scheme\":\"{}\",\"scheme_code\":{},\"word\":{},\
\"keys\":{},\"encode\":{},\"warmup\":{},\"samples\":{},\"quantile\":\"nearest-rank\",\
\"units\":{},\"query_batch\":{},\"total_candidates\":{},\"page_candidates\":{},\"has_more\":{}{}}}",
            json_string(op),
            case.scheme_name,
            case.scheme_code,
            json_string(case.word),
            json_string(&keys_text),
            json_string(case.encode_note),
            args.warmup,
            args.samples,
            json_string(units),
            query_batch,
            probe.total,
            outcome.page_candidates,
            outcome.has_more,
            outcome.quantile_json()
        );
        emitted_operations += 1;
    }
    Ok(emitted_operations)
}

/// 英文/emoji 增强用例：同一按键在三种 [`Mode`] 下逐一测量，输出可直接对比的增量。
fn run_enhanced(args: &Args) {
    println!(
        "INSTDICT_LATENCY_ENHANCED_SCOPE {{\"measures\":\"Rust FFI only (same calling-thread scope as INSTDICT_LATENCY_SCOPE)\",\
\"not_measured\":\"AppKit-visible latency: Swift decode, candidate panel render and IME event delivery are excluded\",\
\"english_path\":{},\"emoji_path\":{},\"modes\":[\"baseline\",\"toggles_off\",\"enhanced\"],\
\"baseline\":\"no English/emoji resource\",\"toggles_off\":\"resources loaded, both toggles 0\",\
\"enhanced\":\"resources loaded, both toggles 1\"}}",
        json_string(
            &args
                .english
                .as_ref()
                .map_or(String::new(), |p| p.display().to_string())
        ),
        json_string(
            &args
                .emoji
                .as_ref()
                .map_or(String::new(), |p| p.display().to_string())
        )
    );
    let mut cases = Vec::new();
    for (scheme_name, scheme_code) in [("quanpin", 0), ("xiaohe", 1)] {
        for keys in ENGLISH_KEYS {
            cases.push((
                scheme_name,
                scheme_code,
                keys.to_string(),
                keys.as_bytes().to_vec(),
            ));
        }
        for (word, syllables) in EMOJI_SOURCES {
            let keys = encode_keys(scheme_name, syllables).unwrap_or_else(|message| fail(&message));
            cases.push((scheme_name, scheme_code, word.to_string(), keys));
        }
    }
    for mode in Mode::ALL {
        for (scheme_name, scheme_code, label, keys) in &cases {
            let host =
                create_host(args, *scheme_code, mode).unwrap_or_else(|message| fail(&message));
            let outcome = run_enhanced_case(host, args, mode, scheme_name, label, keys);
            unsafe { lx_host_destroy(host) };
            if let Err(message) = outcome {
                fail(&message);
            }
        }
    }
}

fn run_enhanced_case(
    host: *mut LxHost,
    args: &Args,
    mode: Mode,
    scheme_name: &str,
    label: &str,
    keys: &[u8],
) -> Result<(), String> {
    reset(host)?;
    let mix = first_page_mix(type_keys(host, keys)?);
    for op in ["key_tail_char", "typing_full", "l1_first_page_query"] {
        let outcome = match op {
            "key_tail_char" => measure_key_tail(host, keys, args),
            "typing_full" => measure_typing_full(host, keys, args),
            _ => measure_first_page_query(host, keys, args),
        }?;
        let (units, query_batch) = operation_metadata(op, args.query_batch);
        println!(
            "INSTDICT_LATENCY_ENHANCED_OP {{\"mode\":\"{}\",\"op\":\"{op}\",\"scheme\":\"{scheme_name}\",\
\"case\":{},\"keys\":{},\"warmup\":{},\"samples\":{},\"quantile\":\"nearest-rank\",\
\"units\":{},\"query_batch\":{},\"page_candidates\":{},\"page_english\":{},\"page_emoji\":{}{}}}",
            mode.name(),
            json_string(label),
            json_string(&key_text(keys)),
            args.warmup,
            args.samples,
            json_string(units),
            query_batch,
            mix.0,
            mix.1,
            mix.2,
            outcome.quantile_json()
        );
    }
    Ok(())
}

/// `typing_full` 测量完整多键序列；只有首页查询使用重复调用批并除以批大小。
fn operation_metadata(op: &str, query_batch: usize) -> (&'static str, String) {
    let units = if op == "typing_full" {
        "ns_per_sequence"
    } else {
        "ns_per_call"
    };
    let query_batch = if op == "l1_first_page_query" {
        query_batch.to_string()
    } else {
        "null".to_string()
    };
    (units, query_batch)
}

/// First-page `(candidates, English-flagged, emoji)` counts, proving which mode is active.
fn first_page_mix(frame: *const LxFrame) -> (u32, usize, usize) {
    let frame = unsafe { &*frame };
    if frame.candidate_count == 0 {
        return (0, 0, 0);
    }
    let items = unsafe {
        core::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize)
    };
    (
        frame.candidate_count,
        items
            .iter()
            .filter(|c| c.flags & LX_CAND_FLAG_ENGLISH != 0)
            .count(),
        items
            .iter()
            .filter(|c| c.kind == LX_CAND_KIND_EMOJI)
            .count(),
    )
}

struct Measured {
    ns: Vec<u64>,
    page_candidates: u32,
    has_more: u32,
}

impl Measured {
    /// nearest-rank 分位数 + 极值 + 均值，拼成 JSON 片段（不含外层花括号）。
    fn quantile_json(&self) -> String {
        let mut sorted = self.ns.clone();
        sorted.sort_unstable();
        percentile_json(&sorted)
    }
}

fn percentile_json(sorted: &[u64]) -> String {
    if sorted.is_empty() {
        return ",\"p50_ns\":null".to_string();
    }
    let sum: u128 = sorted.iter().map(|ns| u128::from(*ns)).sum();
    let count = u128::try_from(sorted.len()).unwrap_or(1);
    let mean = sum / count;
    format!(
        ",\"p50_ns\":{},\"p95_ns\":{},\"p99_ns\":{},\"min_ns\":{},\"max_ns\":{},\"mean_ns\":{}",
        nearest_rank(sorted, 50),
        nearest_rank(sorted, 95),
        nearest_rank(sorted, 99),
        sorted.first().copied().unwrap_or(0),
        sorted.last().copied().unwrap_or(0),
        mean
    )
}

fn nearest_rank(sorted: &[u64], percentile: u64) -> u64 {
    let count = u64::try_from(sorted.len()).unwrap_or(0);
    if count == 0 {
        return 0;
    }
    // ceil(percentile / 100 * count)，至少 1，1-based rank。
    let rank = (percentile * count).div_ceil(100).max(1);
    let index = usize::try_from(rank - 1).unwrap_or(0).min(sorted.len() - 1);
    sorted[index]
}

// -------------------------------------------------------------- operations --

/// Empty-composition generation: `LX_EV_RESET` is the production call that produces the
/// zero-candidate frame. Timing stays one host call per sample with black-boxed frames.
fn measure_reset_generation(host: *mut LxHost, args: &Args) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    for index in 0..args.warmup + args.samples {
        let started = Instant::now();
        let frame = process(host, &event(LX_EV_RESET, 0, 0))?;
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = Some(frame);
    }
    let frame = observed.ok_or_else(|| "没有采样".to_string())?;
    let frame = read_frame(frame);
    Ok(Measured {
        ns,
        page_candidates: frame.candidate_count,
        has_more: frame.has_more,
    })
}

fn measure_key_tail(host: *mut LxHost, keys: &[u8], args: &Args) -> Result<Measured, String> {
    let (prefix, tail) = keys.split_at(keys.len().saturating_sub(1));
    let tail = *tail.first().ok_or_else(|| "按键串为空".to_string())?;
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    for index in 0..args.warmup + args.samples {
        reset(host)?;
        type_keys(host, prefix)?;
        let started = Instant::now();
        let frame = process(host, &char_event(tail))?;
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = Some(read_frame(frame));
    }
    let frame = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: frame.candidate_count,
        has_more: frame.has_more,
    })
}

fn measure_typing_full(host: *mut LxHost, keys: &[u8], args: &Args) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    for index in 0..args.warmup + args.samples {
        reset(host)?;
        let started = Instant::now();
        let frame = type_keys(host, keys)?;
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = Some(read_frame(frame));
    }
    let frame = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: frame.candidate_count,
        has_more: frame.has_more,
    })
}

fn measure_backspace(host: *mut LxHost, keys: &[u8], args: &Args) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    for index in 0..args.warmup + args.samples {
        reset(host)?;
        type_keys(host, keys)?;
        let started = Instant::now();
        let frame = process(host, &event(LX_EV_BACKSPACE, 0, 0))?;
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = Some(read_frame(frame));
    }
    let frame = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: frame.candidate_count,
        has_more: frame.has_more,
    })
}

/// Empty-composition first-page query: reset supplies the generation without typing a key.
fn measure_first_page_query_empty(host: *mut LxHost, args: &Args) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    let batch =
        u64::try_from(args.query_batch).map_err(|_| "query_batch 超出 u64 范围".to_string())?;
    for index in 0..args.warmup + args.samples {
        let frame = process(host, &event(LX_EV_RESET, 0, 0))?;
        let generation = read_frame(frame).generation;
        let started = Instant::now();
        let mut slice = None;
        for _ in 0..args.query_batch {
            slice = Some(query_slice(host, generation, 0, args.page_size)?);
        }
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed / batch);
        }
        observed = slice;
    }
    let slice = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: slice.count,
        has_more: slice.has_more,
    })
}

/// 首页切片查询：宿主取当前组成的第一页候选（`start=0`，`limit=page_size`）。
/// 每批用同一 generation 重复查询并除以批大小，降低亚微秒调用的计时器量化影响。
fn measure_first_page_query(
    host: *mut LxHost,
    keys: &[u8],
    args: &Args,
) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    let batch =
        u64::try_from(args.query_batch).map_err(|_| "query_batch 超出 u64 范围".to_string())?;
    for index in 0..args.warmup + args.samples {
        reset(host)?;
        let frame = read_frame(type_keys(host, keys)?);
        let started = Instant::now();
        let mut slice = None;
        for _ in 0..args.query_batch {
            slice = Some(query_slice(host, frame.generation, 0, args.page_size)?);
        }
        let elapsed = dur_ns(started) / batch;
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = slice;
    }
    let slice = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: slice.count,
        has_more: slice.has_more,
    })
}

/// 翻页：缓存候选表上的窗口位移（验证分页是否仍走全量重算）。
fn measure_next_page_nav(host: *mut LxHost, keys: &[u8], args: &Args) -> Result<Measured, String> {
    let mut ns = Vec::with_capacity(args.samples);
    let mut observed = None;
    for index in 0..args.warmup + args.samples {
        reset(host)?;
        type_keys(host, keys)?;
        let started = Instant::now();
        let frame = process(host, &event(LX_EV_MOVE_PAGE, 0, 1))?;
        let elapsed = dur_ns(started);
        if index >= args.warmup {
            ns.push(elapsed);
        }
        observed = Some(read_frame(frame));
    }
    let frame = observed.ok_or_else(|| "没有采样".to_string())?;
    Ok(Measured {
        ns,
        page_candidates: frame.candidate_count,
        has_more: frame.has_more,
    })
}

// ----------------------------------------------------------------- plumbing --

fn create_host(args: &Args, scheme_code: u32, mode: Mode) -> Result<*mut LxHost, String> {
    let dict = args
        .dict
        .to_str()
        .ok_or_else(|| "词库路径不是合法 UTF-8".to_string())?;
    let english = resource_path(mode, args.english.as_deref())?;
    let emoji = resource_path(mode, args.emoji.as_deref())?;
    let enabled = u32::from(!matches!(mode, Mode::TogglesOff));
    let config = LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict),
        learn_dir: empty_bytes(),
        page_size: args.page_size,
        scheme: scheme_code,
        jianpin_enabled: 1,
        max_candidates: ffi::abi::LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: lx_bytes(english),
        emoji_path: lx_bytes(emoji),
        english_candidates_enabled: enabled,
        emoji_candidates_enabled: enabled,
    };
    let mut host: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create(&config, &mut host) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_create 失败：{status:?}"));
    }
    if host.is_null() {
        return Err("lx_host_create 返回 Ok 但没有句柄".to_string());
    }
    Ok(host)
}

/// Baseline never passes resources; other modes pass the given path (or none).
fn resource_path(mode: Mode, path: Option<&Path>) -> Result<&str, String> {
    match (mode, path) {
        (Mode::Baseline, _) | (_, None) => Ok(""),
        (_, Some(path)) => path
            .to_str()
            .ok_or_else(|| format!("资源路径不是合法 UTF-8：{}", path.display())),
    }
}

fn reset(host: *mut LxHost) -> Result<(), String> {
    process(host, &event(LX_EV_RESET, 0, 0)).map(|_| ())
}

fn type_keys(host: *mut LxHost, keys: &[u8]) -> Result<*const LxFrame, String> {
    let mut last: *const LxFrame = ptr::null();
    for byte in keys {
        last = process(host, &char_event(*byte))?;
    }
    if last.is_null() {
        return Err("键入后没有帧".to_string());
    }
    Ok(last)
}

fn probe_case(host: *mut LxHost, page_size: u32, keys: &[u8]) -> Result<SliceObs, String> {
    reset(host)?;
    let frame = read_frame(type_keys(host, keys)?);
    query_slice(host, frame.generation, 0, page_size)
}

fn process(host: *mut LxHost, event: &LxEvent) -> Result<*const LxFrame, String> {
    let mut frame: *const LxFrame = ptr::null();
    let status = unsafe { lx_host_process(host, event, &mut frame) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_process({}) 失败：{status:?}", event.kind));
    }
    if frame.is_null() {
        return Err("lx_host_process 返回 Ok 但没有帧".to_string());
    }
    Ok(frame)
}

fn query_slice(
    host: *mut LxHost,
    generation: u64,
    start: u32,
    limit: u32,
) -> Result<SliceObs, String> {
    let request = LxSliceRequest {
        size: size_of::<LxSliceRequest>() as u32,
        version: LX_ABI_VERSION,
        expected_generation: generation,
        start,
        limit,
        flags: 0,
        reserved0: 0,
    };
    let mut result: *const LxSliceResult = ptr::null();
    let status = unsafe { lx_host_query_slice(host, &request, &mut result) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_query_slice 失败：{status:?}"));
    }
    if result.is_null() {
        return Err("lx_host_query_slice 返回 Ok 但没有结果".to_string());
    }
    let result = unsafe { &*result };
    Ok(SliceObs {
        total: result.total,
        count: result.count,
        has_more: result.has_more,
    })
}

struct SliceObs {
    total: u32,
    count: u32,
    has_more: u32,
}

struct FrameObs {
    generation: u64,
    candidate_count: u32,
    has_more: u32,
}

fn read_frame(frame: *const LxFrame) -> FrameObs {
    // 帧借用在下一次同 handle 调用前有效；这里立刻把字段复制出来。
    let frame = unsafe { &*frame };
    FrameObs {
        generation: frame.generation,
        candidate_count: frame.candidate_count,
        has_more: frame.has_more,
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

fn char_event(byte: u8) -> LxEvent {
    event(LX_EV_CHAR, u64::from(byte), 0)
}

fn lx_bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}

fn key_text(keys: &[u8]) -> String {
    String::from_utf8_lossy(keys).into_owned()
}

fn dur_ns(started: Instant) -> u64 {
    u64::try_from(started.elapsed().as_nanos()).unwrap_or(u64::MAX)
}

fn round_ms(ns: u64) -> f64 {
    (ns as f64 / 1_000_000.0 * 1000.0).round() / 1000.0
}

fn f64_list(values: &[f64]) -> String {
    let mut out = String::from("[");
    for (index, value) in values.iter().enumerate() {
        if index > 0 {
            out.push(',');
        }
        out.push_str(&format!("{value}"));
    }
    out.push(']');
    out
}

fn env_json() -> String {
    let os = std::env::consts::OS;
    let arch = std::env::consts::ARCH;
    let cpus = std::thread::available_parallelism().map_or(0, |count| count.get());
    format!(
        "{{\"os\":{},\"arch\":{},\"macos_version\":{},\"macos_build\":{},\"hw_model\":{},\
\"cpu_brand\":{},\"logical_cpus\":{},\"rustc\":{},\"profile\":{},\"debug_assertions\":{}}}",
        json_string(os),
        json_string(arch),
        json_string(&command_output("sw_vers", &["-productVersion"])),
        json_string(&command_output("sw_vers", &["-buildVersion"])),
        json_string(&command_output("sysctl", &["-n", "hw.model"])),
        json_string(&command_output(
            "sysctl",
            &["-n", "machdep.cpu.brand_string"]
        )),
        cpus,
        json_string(&command_output("rustc", &["--version"])),
        json_string(if cfg!(debug_assertions) {
            "debug"
        } else {
            "release"
        }),
        cfg!(debug_assertions)
    )
}

fn command_output(binary: &str, args: &[&str]) -> String {
    std::process::Command::new(binary)
        .args(args)
        .output()
        .ok()
        .filter(|output| output.status.success())
        .map(|output| String::from_utf8_lossy(&output.stdout).trim().to_string())
        .unwrap_or_else(|| "unknown".to_string())
}

// ------------------------------------------------------------------- JSON --

fn fail(message: &str) -> ! {
    println!(
        "INSTDICT_LATENCY_ERROR {{\"message\":{}}}",
        json_string(message)
    );
    std::process::exit(1);
}

fn optional_json_string(text: Option<&str>) -> String {
    text.map_or_else(|| "null".to_string(), json_string)
}

fn json_string(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            ch if (ch as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", ch as u32)),
            ch => out.push(ch),
        }
    }
    out.push('"');
    out
}

// ------------------------------------------------------------- SHA-256 --

/// 词库文件指纹（只输出元数据，不输出内容）。内联实现避免为探针新增依赖。
fn sha256_hex(input: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];
    let mut state: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];

    let mut message = input.to_vec();
    let bit_len = (input.len() as u64).wrapping_mul(8);
    message.push(0x80);
    while message.len() % 64 != 56 {
        message.push(0);
    }
    message.extend_from_slice(&bit_len.to_be_bytes());

    let (chunks, _) = message.as_chunks::<64>();
    for chunk in chunks {
        let mut schedule = [0u32; 64];
        let (words, _) = chunk.as_chunks::<4>();
        for (index, word) in words.iter().enumerate() {
            schedule[index] = u32::from_be_bytes([word[0], word[1], word[2], word[3]]);
        }
        for index in 16..64 {
            let s0 = schedule[index - 15].rotate_right(7)
                ^ schedule[index - 15].rotate_right(18)
                ^ (schedule[index - 15] >> 3);
            let s1 = schedule[index - 2].rotate_right(17)
                ^ schedule[index - 2].rotate_right(19)
                ^ (schedule[index - 2] >> 10);
            schedule[index] = schedule[index - 16]
                .wrapping_add(s0)
                .wrapping_add(schedule[index - 7])
                .wrapping_add(s1);
        }
        let mut working = state;
        for index in 0..64 {
            let s1 = working[4].rotate_right(6)
                ^ working[4].rotate_right(11)
                ^ working[4].rotate_right(25);
            let ch = (working[4] & working[5]) ^ (!working[4] & working[6]);
            let temp1 = working[7]
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[index])
                .wrapping_add(schedule[index]);
            let s0 = working[0].rotate_right(2)
                ^ working[0].rotate_right(13)
                ^ working[0].rotate_right(22);
            let maj =
                (working[0] & working[1]) ^ (working[0] & working[2]) ^ (working[1] & working[2]);
            let temp2 = s0.wrapping_add(maj);
            working[7] = working[6];
            working[6] = working[5];
            working[5] = working[4];
            working[4] = working[3].wrapping_add(temp1);
            working[3] = working[2];
            working[2] = working[1];
            working[1] = working[0];
            working[0] = temp1.wrapping_add(temp2);
        }
        for index in 0..8 {
            state[index] = state[index].wrapping_add(working[index]);
        }
    }

    let mut hex = String::with_capacity(64);
    for word in state {
        hex.push_str(&format!("{word:08x}"));
    }
    hex
}

#[cfg(test)]
mod tests {
    use super::*;

    fn case<'a>(cases: &'a [PathologicalCase], label: &str) -> &'a PathologicalCase {
        cases
            .iter()
            .find(|case| case.case == label)
            .unwrap_or_else(|| panic!("missing case {label}"))
    }

    #[test]
    fn repeated_separators_have_an_interior_run_and_end_with_a_complete_pair() {
        let cases = build_pathological_cases(Some("xiaohe")).expect("cases");
        let separators = case(&cases, "repeated_separators");
        assert_eq!(separators.keys.len(), PATHOLOGICAL_CAP);
        let table = BuiltinDoublePinyin::from_name("xiaohe")
            .expect("xiaohe")
            .table();
        assert!(
            table
                .decode_pair(
                    separators.keys[PATHOLOGICAL_CAP - 2],
                    separators.keys[PATHOLOGICAL_CAP - 1]
                )
                .is_some(),
            "final key must complete a valid pair: {:?}",
            key_text(&separators.keys)
        );
        let run_start = separators
            .keys
            .windows(2)
            .position(|window| window == b"''")
            .expect("interior repeated-separator run");
        assert!(run_start >= 2, "run must follow at least one valid pair");
        assert!(
            table
                .decode_pair(
                    separators.keys[run_start - 2],
                    separators.keys[run_start - 1]
                )
                .is_some(),
            "a valid pair must precede the interior run"
        );
        let run_end = separators.keys[run_start..]
            .iter()
            .position(|byte| *byte != b'\'')
            .map(|offset| run_start + offset)
            .expect("run must be followed by more keys");
        assert!(
            table
                .decode_pair(separators.keys[run_end], separators.keys[run_end + 1])
                .is_some(),
            "a valid pair must follow the interior run"
        );
    }

    #[test]
    fn display_cases_cover_short_long_invalid_and_separator_identities() {
        let cases = build_display_cases(None).expect("display cases");
        assert_eq!(cases.len(), 7 * 4);
        for scheme_name in [
            "xiaohe",
            "ziranma",
            "microsoft",
            "sogou",
            "abc",
            "jiajia",
            "ziguang",
        ] {
            let table = BuiltinDoublePinyin::from_name(scheme_name)
                .expect("scheme")
                .table();
            let find = |label: &str| {
                cases
                    .iter()
                    .find(|case| case.scheme_name == scheme_name && case.case == label)
                    .unwrap_or_else(|| panic!("missing {scheme_name}/{label}"))
            };
            let short = find("short_valid");
            assert_eq!(short.keys.len(), 2, "{scheme_name}");
            assert!(table.decode_pair(short.keys[0], short.keys[1]).is_some());
            let long = find("long_valid_256");
            assert_eq!(long.keys.len(), 256, "{scheme_name}");
            assert!(
                long.keys
                    .chunks_exact(2)
                    .all(|pair| table.decode_pair(pair[0], pair[1]).is_some()),
                "{scheme_name} long display input must be all valid pairs"
            );
            let invalid = find("invalid_pair");
            assert_eq!(invalid.keys.len(), 2, "{scheme_name}");
            assert!(
                table
                    .decode_pair(invalid.keys[0], invalid.keys[1])
                    .is_none()
            );
            let separators = find("separators");
            assert_eq!(separators.keys.first(), Some(&b'\''), "{scheme_name}");
            assert_eq!(separators.keys.last(), Some(&b'\''), "{scheme_name}");
            assert!(
                separators.keys.windows(2).any(|window| window == b"''"),
                "{scheme_name} must contain consecutive separators"
            );
            assert!(
                separators
                    .keys
                    .windows(2)
                    .any(|pair| table.decode_pair(pair[0], pair[1]).is_some()),
                "{scheme_name} must contain a complete pair"
            );
        }
    }
}
