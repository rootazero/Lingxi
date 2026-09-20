//! lx-build：数据生产命令行。子命令随任务逐个加入。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod commands;
mod counts;
mod error;
mod infer;
mod lm_build;
mod reading;
mod report;
mod rime;
mod score;
mod seed;
mod segment;
mod vocab;

use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(name = "lx-build", about = "灵犀数据生产：导入、统计、打包", version)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// 计划 1 的三列 TSV（文本、注音、权重）→ vocab.tsv
    ImportTsv {
        #[arg(long)]
        input: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
    /// Rime dict.yaml（含 import_tables）→ vocab.tsv；`--dict 路径[:段名]` 可重复，先到先得
    ImportRime {
        #[arg(long = "dict", required = true)]
        dicts: Vec<String>,
        #[arg(long)]
        out: PathBuf,
        #[arg(long)]
        report: Option<PathBuf>,
        /// 建字表用的 Rime 字表（单字词条），给无注音词推音
        #[arg(long)]
        char_table: Option<PathBuf>,
        /// 补字表用的 pinyin-data 格式文件，只补字表里没有的字
        #[arg(long)]
        char_fallback: Option<PathBuf>,
        /// phrase-pinyin-data 格式的短语表，推音时优先于按字笛卡尔积
        #[arg(long)]
        phrases: Option<PathBuf>,
    },
    /// pinyin-data 字表 + phrase-pinyin-data 短语 → vocab-seed.tsv
    ImportSeed {
        #[arg(long)]
        tghz: PathBuf,
        #[arg(long)]
        primary: PathBuf,
        #[arg(long)]
        phrases: PathBuf,
        #[arg(long)]
        out: PathBuf,
        #[arg(long, default_value_t = 0.8)]
        primary_prior: f32,
    },
    /// 语料统计：两遍一元最大概率切词 → unigram.tsv / bigram.tsv
    Count {
        #[arg(long)]
        vocab: PathBuf,
        #[arg(long = "corpus", required = true)]
        corpora: Vec<PathBuf>,
        #[arg(long)]
        out: PathBuf,
        #[arg(long, default_value_t = 2)]
        passes: usize,
        #[arg(long, default_value_t = 1.0)]
        kappa: f32,
        #[arg(long, default_value_t = 3)]
        min_bigram: u32,
        #[arg(long, default_value_t = 200_000)]
        chunk_lines: usize,
    },
    /// 留出集加两列：全拼按键、小鹤按键
    Keys {
        #[arg(long)]
        vocab: PathBuf,
        #[arg(long)]
        unigram: Option<PathBuf>,
        #[arg(long, default_value_t = 1.0)]
        kappa: f32,
        #[arg(long)]
        input: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::ImportTsv { input, out } => commands::import_tsv::run(&input, &out),
        Command::ImportRime {
            dicts,
            out,
            report,
            char_table,
            char_fallback,
            phrases,
        } => commands::import_rime::run(&commands::import_rime::Options {
            dicts: dicts
                .iter()
                .map(|d| commands::import_rime::DictSpec::parse(d))
                .collect(),
            out,
            report,
            char_table,
            char_fallback,
            phrases,
        }),
        Command::ImportSeed {
            tghz,
            primary,
            phrases,
            out,
            primary_prior,
        } => commands::import_seed::run(&tghz, &primary, &phrases, &out, primary_prior),
        Command::Count {
            vocab,
            corpora,
            out,
            passes,
            kappa,
            min_bigram,
            chunk_lines,
        } => commands::count::run(&commands::count::Options {
            vocab,
            corpora,
            out,
            passes,
            kappa,
            min_bigram,
            chunk_lines,
        }),
        Command::Keys {
            vocab,
            unigram,
            kappa,
            input,
            out,
        } => commands::keys::run(&commands::keys::Options {
            vocab,
            unigram,
            kappa,
            input,
            out,
        }),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
