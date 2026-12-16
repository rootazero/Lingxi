//! 灵犀核心引擎命令行：查询、评测与合成学习表。基准在计划 5，打包见 tools/lx-build。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod commands;
mod tune;

use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(name = "lingxi", about = "灵犀核心引擎命令行", version)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    Wubi {
        #[command(subcommand)]
        command: WubiCommand,
    },
    /// 查询按键序列的候选
    Query {
        /// 按键序列，如 hcde 或 nihao
        keys: String,
        /// 词库：.tsv 解析进内存，其他扩展名按 .lx 映射
        #[arg(long, default_value = "assets/sample/sample.tsv")]
        dict: PathBuf,
        /// 可选扩展词库 .lx，与基础词库一起参与候选查询
        #[arg(long)]
        domain: Option<PathBuf>,
        /// 可选英文资源 english-words.tsv（同目录 levels-en.tsv 一并加载），与宿主同一入口
        #[arg(long)]
        english: Option<PathBuf>,
        /// quanpin 或 xiaohe
        #[arg(long, default_value = "quanpin")]
        scheme: String,
        /// 最多打印几条候选
        #[arg(long, default_value_t = 10)]
        limit: usize,
        /// 覆盖引擎常数，如 --tune beam_width=4；可重复
        #[arg(long = "tune")]
        tunes: Vec<String>,
        /// 打印中选路径的分数拆解与落选整句
        #[arg(long)]
        explain: bool,
    },
    /// 在评测集上逐键跑引擎，报告整句首选率、字准确率与每键延迟
    Eval(Box<commands::eval::Options>),
    /// 分段上屏评测：比较有已上屏前文与冷启动时每段的首选率
    ContextEval(commands::context_eval::Options),
    /// 生成满容量合成学习表（words.tsv / counts.tsv / ngram.tsv），供学习层的延迟评测
    SynthLearning(commands::synth::Options),
    /// 用真实引擎测学习层满容量建词和长期无维护运行
    BenchLearning(commands::bench_learning::Options),
    /// 使用引擎加载器验证打包词库，不启动输入会话
    ValidateResources {
        #[arg(long)]
        base: PathBuf,
        #[arg(long)]
        domain: PathBuf,
        #[arg(long)]
        english: PathBuf,
        #[arg(long)]
        emoji: PathBuf,
        #[arg(long)]
        emoji_search: Option<PathBuf>,
        #[arg(long)]
        levels: Option<PathBuf>,
    },
}

#[derive(Subcommand)]
enum WubiCommand {
    Build {
        #[arg(long)]
        input: PathBuf,
        #[arg(long)]
        output: PathBuf,
        #[arg(long)]
        build_id: u64,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::Wubi {
            command:
                WubiCommand::Build {
                    input,
                    output,
                    build_id,
                },
        } => commands::wubi::build(&input, &output, build_id),
        Command::Query {
            keys,
            dict,
            domain,
            english,
            scheme,
            limit,
            tunes,
            explain,
        } => commands::query::run(
            &keys,
            commands::query::Resources {
                dict: &dict,
                domain: domain.as_deref(),
                english: english.as_deref(),
            },
            &scheme,
            limit,
            &tunes,
            explain,
        ),
        Command::Eval(options) => commands::eval::run(&options),
        Command::ContextEval(options) => commands::context_eval::run(&options),
        Command::SynthLearning(options) => commands::synth::run(&options),
        Command::BenchLearning(options) => commands::bench_learning::run(&options),
        Command::ValidateResources {
            base,
            domain,
            english,
            emoji,
            emoji_search,
            levels,
        } => commands::base::validate_resources(
            &base,
            &domain,
            &english,
            &emoji,
            emoji_search.as_deref(),
            levels.as_deref(),
        ),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
