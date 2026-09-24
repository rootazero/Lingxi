//! `lingxi eval`：每句冷启动、逐键喂引擎并计时，末帧首选与参考比对，输出 markdown 报告。
mod metrics;
mod report;
mod set;

use std::path::PathBuf;
use std::time::Instant;

use clap::Args;
use lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};

use super::CommandResult;
use crate::tune;
use metrics::Stats;
use report::RunInfo;

#[derive(Args)]
pub struct Options {
    /// 三或四列 TSV：句子、全拼按键、小鹤按键[、扰动位置（不评分）]；# 行跳过
    #[arg(long)]
    pub set: PathBuf,
    /// 词库 .lx（.tsv 也可，但没有语言模型）
    #[arg(long)]
    pub dict: PathBuf,
    /// quanpin 或 xiaohe，决定取第 2 还是第 3 列
    #[arg(long, default_value = "quanpin")]
    pub scheme: String,
    /// 覆盖引擎常数，如 --tune max_keys=96；可重复
    #[arg(long = "tune")]
    pub tunes: Vec<String>,
    /// 只评前 N 句（开发迭代用）
    #[arg(long)]
    pub limit: Option<usize>,
    /// markdown 报告路径；父目录不存在会创建
    #[arg(long)]
    pub report: Option<PathBuf>,
}

pub fn run(options: &Options) -> CommandResult {
    let scheme = InputScheme::by_name(&options.scheme)
        .ok_or_else(|| format!("unknown scheme `{}`; use quanpin or xiaohe", options.scheme))?;
    let config = tune::apply(EngineConfig::new(scheme), &options.tunes)?;
    let src = std::fs::read_to_string(&options.set)?;
    let cases = set::parse_set(&src, &options.scheme)?;
    let dict_bytes = std::fs::metadata(&options.dict)?.len();
    let base = Base::open(&options.dict)?;
    let has_lm = base.lm.is_some();
    let mut engine = Engine::new(base, config);
    let mut stats = Stats::default();
    let started = Instant::now();
    for case in cases.iter().take(options.limit.unwrap_or(usize::MAX)) {
        if case.keys.len() > config.max_keys {
            stats.skipped += 1;
            continue;
        }
        let hypothesis = convert(&mut engine, &case.keys, &mut stats);
        stats.record(case.line, &case.sentence, &hypothesis);
    }
    let elapsed = started.elapsed();
    let info = RunInfo {
        set: &options.set,
        lines: cases.len(),
        dict: &options.dict,
        dict_bytes,
        scheme: &options.scheme,
        tunes: &options.tunes,
        config: &config,
        has_lm,
        elapsed,
    };
    if let Some(path) = &options.report {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(path, report::render(&info, &stats))?;
    }
    println!("{}", report::summary(&stats, config.max_keys, elapsed));
    Ok(())
}

/// 冷启动后逐键喂入并记录每键延迟；末帧覆盖全部键的首选文本为假设，没有则空串。之后另发一个
/// `Space` 并单独计时（上屏键，spec §11.2）：挂了学习层且学习开启时它照常回调 `on_commit`。
fn convert(engine: &mut Engine, keys: &str, stats: &mut Stats) -> String {
    engine.reset();
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        stats.latencies_us.push(micros(t0));
    }
    stats.keys += keys.len();
    let hypothesis = frame
        .candidates
        .first()
        .filter(|c| usize::from(c.key_span) == keys.len())
        .map(|c| engine.resolve(&c.text).to_string())
        .unwrap_or_default();
    let t0 = Instant::now();
    engine.handle(KeyEvent::Space);
    stats.commit_latencies_us.push(micros(t0));
    hypothesis
}

fn micros(t0: Instant) -> u32 {
    t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32
}
