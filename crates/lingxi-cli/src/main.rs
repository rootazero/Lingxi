//! 灵犀核心引擎命令行：查询、打包。评测与基准在计划 3。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod commands;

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
    /// 查询按键序列的候选
    Query {
        /// 按键序列，如 hcde 或 nihao
        keys: String,
        /// 词库：.tsv 解析进内存，其他扩展名按 .lx 映射
        #[arg(long, default_value = "assets/sample/sample.tsv")]
        dict: PathBuf,
        /// quanpin 或 xiaohe
        #[arg(long, default_value = "quanpin")]
        scheme: String,
        /// 最多打印几条候选
        #[arg(long, default_value_t = 10)]
        limit: usize,
    },
    /// 把 TSV 词库打包成 .lx
    Pack {
        #[arg(long)]
        tsv: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::Query {
            keys,
            dict,
            scheme,
            limit,
        } => commands::query::run(&keys, &dict, &scheme, limit),
        Command::Pack { tsv, out } => commands::pack::run(&tsv, &out),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
