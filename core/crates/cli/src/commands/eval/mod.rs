//! `lingxi eval`：每句冷启动、逐键喂引擎并计时，末帧首选与参考比对，句末 Space 另计上屏键延迟，
//! 输出 markdown 报告。`--learner` 挂载已有学习目录（从不落盘）；学习相关的接线在 learn.rs。
mod diagnostics;
mod json_report;
mod learn;
mod learner_config;
mod metrics;
mod paths;
mod readings;
mod report;
mod set;
mod teaching;

use std::path::PathBuf;
use std::time::{Duration, Instant};

use clap::Args;
use engine::{
    AuxiliaryConfig, AuxiliaryIndex, AuxiliaryWordRule, Engine, EngineConfig, Frame, InputScheme,
    KeyEvent, Learner,
};

use super::CommandResult;
use crate::tune;
use metrics::Stats;
use report::RunInfo;
use sha2::{Digest, Sha256};

#[derive(Args)]
pub struct Options {
    /// 三或四列 TSV：句子、全拼按键、小鹤按键[、扰动位置（不评分）]；# 行跳过
    #[arg(long)]
    pub set: PathBuf,
    /// 词库 .lx（.tsv 也可，但没有语言模型）
    #[arg(long)]
    pub dict: PathBuf,
    /// 可选扩展词库 .lx；查询、教学与学习后重评使用同一资源
    #[arg(long)]
    pub domain: Option<PathBuf>,
    /// Further extension books merged with `--domain`, as the host merges enabled extensions
    #[arg(long = "extension")]
    pub extensions: Vec<PathBuf>,
    /// 全拼或内建双拼。旧版 TSV 仅支持 quanpin / xiaohe。
    #[arg(long, default_value = "quanpin")]
    pub scheme: String,
    /// 用规范读音标注生成指定方案的按键。
    #[arg(long, requires = "readings", conflicts_with_all = ["raw_keys", "learn", "learner"])]
    pub canonical_keys: bool,
    /// 读取两列或三列 TSV（参考文本、实际拼音按键、可选辅助码）。
    #[arg(long, conflicts_with_all = ["readings", "learn", "learner"])]
    pub raw_keys: bool,
    /// 覆盖引擎常数，如 --tune max_keys=96；可重复
    #[arg(long = "tune")]
    pub tunes: Vec<String>,
    /// 只评前 N 句（开发迭代用）
    #[arg(long)]
    pub limit: Option<usize>,
    /// markdown 报告路径；父目录不存在会创建
    #[arg(long)]
    pub report: Option<PathBuf>,
    /// 学习回归（spec §11.2）：冷评 → 按参考文本教学习层并落盘到此目录 → 挂载只读再评；
    /// 目录须为空或不存在（不存在则创建）
    #[arg(long, conflicts_with = "learner")]
    pub learn: Option<PathBuf>,
    /// 挂载已有学习目录（spec §11.2）：从不落盘
    #[arg(long)]
    pub learner: Option<PathBuf>,
    /// 挂载后的学习开关：off（默认，只读）或 on（每句末 Space 照常回调 on_commit，但不落盘）；
    /// on 必须配 --learner，否则是用法错误
    #[arg(
        long,
        default_value = "off",
        value_parser = ["on", "off"],
        requires_if("on", "learner")
    )]
    pub learning: String,
    /// 版本1完整逐句规范读音标注，教学以 canonical keys 对齐
    #[arg(long)]
    pub readings: Option<PathBuf>,
    /// 评测专用共享 K/μ JSON，仅配 --learn 或 --learner
    #[arg(long)]
    pub learner_config: Option<PathBuf>,
    /// 版本1逐句JSON结果；包含全部错例、配置、教学和每遍指标
    #[arg(long)]
    pub report_json: Option<PathBuf>,
    /// 冷启动重放，报告最终候选池和显式辅助段结果。
    #[arg(long, requires = "report_json", conflicts_with_all = ["learn", "learner"])]
    pub candidate_diagnostics: bool,
    /// 可选辅助码 TSV，用于真实按键试验。
    #[arg(long, requires = "candidate_diagnostics")]
    pub aux_table: Option<PathBuf>,
    /// 辅助词条缺码时使用的派生规则。
    #[arg(long, requires = "aux_table", value_parser = ["none", "first-last", "stroke"])]
    pub aux_word_rule: Option<String>,
}

/// 与学习层无关、各遍评测共用的输入。
struct Setup {
    config: EngineConfig,
    cases: Vec<set::Case>,
    set_sha256: String,
    dict_bytes: u64,
    domain_bytes: Option<u64>,
    learner_config: learning::LearnerConfig,
}

/// 一遍评测的结果。
struct Pass {
    stats: Stats,
    has_lm: bool,
    elapsed: Duration,
    cases: Vec<json_report::CaseResult>,
}

pub fn run(options: &Options) -> CommandResult {
    let setup = prepare(options)?;
    if let Some(dir) = &options.learn {
        return learn::run(options, &setup, dir);
    }
    let mount = options
        .learner
        .as_deref()
        .map(|dir| learn::mount(dir, options.learning == "on", setup.learner_config));
    let mut notes: Vec<String> = mount.iter().map(learn::Mount::note).collect();
    notes.extend(domain_note(options, &setup));
    let pass = evaluate(options, &setup, mount.map(learn::Mount::into_learner))?;
    json_report::write(options, &setup, &[("eval", &pass)], None, &notes)?;
    finish(options, &setup, &pass, &notes, "")
}

fn prepare(options: &Options) -> Result<Setup, Box<dyn std::error::Error>> {
    paths::validate(options)?;
    let scheme = InputScheme::by_name(&options.scheme)
        .filter(|scheme| !matches!(scheme, InputScheme::NineKey))
        .ok_or_else(|| format!("unknown or unsupported eval scheme `{}`", options.scheme))?;
    let src = std::fs::read_to_string(&options.set)?;
    let mut cases = if options.raw_keys {
        set::parse_raw_set(&src, &scheme)?
    } else {
        let columns = if options.canonical_keys {
            "quanpin"
        } else {
            &options.scheme
        };
        set::parse_set(&src, columns)?
    };
    if !options.candidate_diagnostics
        && let Some(case) = cases.iter().find(|case| case.auxiliary_code.is_some())
    {
        return Err(format!(
            "line {}: auxiliary trials require candidate diagnostics",
            case.line
        )
        .into());
    }
    if options.learner_config.is_some() && options.learn.is_none() && options.learner.is_none() {
        return Err("--learner-config requires --learn or --learner".into());
    }
    let learner_config = learner_config::load(options.learner_config.as_deref())?;
    if let Some(path) = &options.readings {
        readings::attach(path, &mut cases)?;
        if options.canonical_keys {
            for case in &mut cases {
                match case
                    .canonical
                    .as_ref()
                    .and_then(|reading| readings::encode_for_layout(&reading.syllables, &scheme))
                {
                    Some(keys) => case.keys = keys,
                    None => {
                        case.keys.clear();
                        case.skip_reason = Some("unrepresentable_layout");
                    }
                }
            }
        }
    }
    let config = tune::apply(EngineConfig::new(scheme), &options.tunes)?;
    let dict_bytes = std::fs::metadata(&options.dict)?.len();
    let domain_bytes = options
        .domain
        .as_ref()
        .map(|path| std::fs::metadata(path).map(|metadata| metadata.len()))
        .transpose()?;
    Ok(Setup {
        config,
        cases,
        set_sha256: format!("{:x}", Sha256::digest(src.as_bytes())),
        dict_bytes,
        domain_bytes,
        learner_config,
    })
}

fn domain_note(options: &Options, setup: &Setup) -> Option<String> {
    options
        .domain
        .as_ref()
        .zip(setup.domain_bytes)
        .map(|(path, bytes)| format!("domain: `{}` ({bytes} bytes)", path.display()))
        .into_iter()
        .chain(
            options
                .extensions
                .iter()
                .map(|path| format!("extension: `{}`", path.display())),
        )
        .reduce(|a, b| format!("{a}; {b}"))
}

/// 按 `--limit` 截取的用例；超过 max_keys 的由调用方跳过（评测计数、教学直接略过）。
fn limited(setup: &Setup, limit: Option<usize>) -> impl Iterator<Item = &set::Case> {
    setup.cases.iter().take(limit.unwrap_or(usize::MAX))
}

/// 一遍评测；`learner` 为 (学习层, 学习开关)。
fn evaluate(
    options: &Options,
    setup: &Setup,
    learner: Option<(Box<dyn Learner>, bool)>,
) -> Result<Pass, Box<dyn std::error::Error>> {
    let base = super::base::open_with_extensions(
        &options.dict,
        options.domain.as_deref(),
        &options.extensions,
    )?;
    let has_lm = base.lm.is_some();
    let mut engine = Engine::new(base, setup.config.clone());
    configure_auxiliary(&mut engine, options)?;
    if let Some((learner, learning)) = learner {
        engine = engine.with_learner(learner);
        engine.set_learning(learning);
    }
    let mut stats = Stats::default();
    let mut cases = Vec::new();
    let started = Instant::now();
    for case in limited(setup, options.limit) {
        if let Some(reason) = case
            .skip_reason
            .or_else(|| (case.keys.len() > setup.config.max_keys).then_some("max_keys"))
        {
            stats.skipped += 1;
            if options.report_json.is_some() {
                cases.push(json_report::CaseResult::new(case, Err(reason)));
            }
            continue;
        }
        let hypothesis = convert(&mut engine, case, &mut stats);
        stats.record(case.line, &case.sentence, &hypothesis);
        if options.report_json.is_some() {
            cases.push(json_report::CaseResult::new(case, Ok(hypothesis)));
        }
    }
    let elapsed = started.elapsed();
    if options.candidate_diagnostics {
        let base = super::base::open_with_extensions(
            &options.dict,
            options.domain.as_deref(),
            &options.extensions,
        )?;
        let mut replay = Engine::new(base, setup.config.clone());
        configure_auxiliary(&mut replay, options)?;
        for (input, result) in limited(setup, options.limit).zip(&mut cases) {
            if let Some(hypothesis) = &result.hypothesis {
                result.diagnostics = Some(diagnostics::replay(&mut replay, input, hypothesis)?);
            }
        }
    }
    Ok(Pass {
        stats,
        has_lm,
        elapsed,
        cases,
    })
}

fn configure_auxiliary(
    engine: &mut Engine,
    options: &Options,
) -> Result<(), Box<dyn std::error::Error>> {
    if let Some(path) = &options.aux_table {
        let rule = match options.aux_word_rule.as_deref() {
            Some("first-last") => AuxiliaryWordRule::FirstLast,
            Some("stroke") => AuxiliaryWordRule::Stroke,
            _ => AuxiliaryWordRule::None,
        };
        let index = AuxiliaryIndex::parse(&std::fs::read_to_string(path)?, rule)
            .map_err(|error| format!("{}: {error:?}", path.display()))?;
        engine.set_auxiliary_index(Some(index));
        engine
            .configure_auxiliary(AuxiliaryConfig {
                enabled: true,
                ..AuxiliaryConfig::default()
            })
            .map_err(|error| format!("auxiliary configuration: {error:?}"))?;
    }
    Ok(())
}

/// 写报告（`section` 追加在末尾）并打印摘要。
fn finish(
    options: &Options,
    setup: &Setup,
    pass: &Pass,
    notes: &[String],
    section: &str,
) -> CommandResult {
    let info = RunInfo {
        set: &options.set,
        lines: setup.cases.len(),
        dict: &options.dict,
        dict_bytes: setup.dict_bytes,
        scheme: &options.scheme,
        tunes: &options.tunes,
        config: &setup.config,
        has_lm: pass.has_lm,
        elapsed: pass.elapsed,
        notes,
    };
    if let Some(path) = &options.report {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)?;
        }
        use std::io::Write;
        let parent = path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(std::path::Path::new("."));
        let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
        temporary.write_all((report::render(&info, &pass.stats) + section).as_bytes())?;
        temporary.persist(path)?;
    }
    println!(
        "{}",
        report::summary(&pass.stats, setup.config.max_keys, pass.elapsed)
    );
    Ok(())
}

/// 冷启动后逐键喂入并记录每键延迟；末帧覆盖全部键的首选文本为假设，没有则空串。之后另发一个
/// `Space` 并单独计时（上屏键，spec §11.2）：挂了学习层且学习开启时它照常回调 `on_commit`。
fn convert(engine: &mut Engine, case: &set::Case, stats: &mut Stats) -> String {
    engine.reset();
    let keys = &case.keys;
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        stats.latencies_us.push(micros(t0));
    }
    stats.keys += keys.len();
    let hypothesis = first_full_span(engine, &frame, keys.len()).to_owned();
    if let Some(code) = &case.auxiliary_code {
        let (_, filtered) = diagnostics::apply_auxiliary(engine, code, |engine, event, _| {
            let t0 = Instant::now();
            let frame = engine.handle(event);
            stats.auxiliary_latencies_us.push(micros(t0));
            frame
        });
        if filtered.is_none() {
            return hypothesis;
        }
    }
    let t0 = Instant::now();
    engine.handle(KeyEvent::Space);
    stats.commit_latencies_us.push(micros(t0));
    hypothesis
}

fn first_full_span<'a>(engine: &'a Engine, frame: &'a Frame, keys: usize) -> &'a str {
    frame
        .candidates
        .first()
        .filter(|candidate| usize::from(candidate.key_span) == keys)
        .map(|candidate| engine.resolve(&candidate.text))
        .unwrap_or_default()
}

fn micros(t0: Instant) -> u32 {
    t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32
}
