//! lx-build：数据生产命令行。子命令随任务逐个加入。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod character;
mod commands;
mod counts;
mod error;
mod hash;
mod infer;
mod lexicon;
mod lm_build;
mod primary;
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
    /// 类别词表（文本、类别）合并进基础词表，产出合并词表与类别层词表
    ImportLexicon(commands::import_lexicon::Options),
    /// Rime dict.yaml（含 import_tables）→ vocab.tsv；`--dict 路径[:段名]` 可重复，先到先得
    ImportRime(commands::import_rime::Options),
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
    Count(commands::count::Options),
    /// 留出集加两列：全拼按键、小鹤按键
    Keys(commands::keys::Options),
    /// 导出运行时音节及内置双拼编码（TSV），默认小鹤供历史键对恢复使用
    SyllableTable {
        #[arg(long, default_value = "xiaohe")]
        scheme: String,
    },
    /// vocab.tsv + counts/ → .lx（META、词库、语言模型）与报告
    Pack(Box<commands::pack::Options>),
    /// 两份 vocab 合成一份：base 赢（行逐字节不动），add 里独有的 text 追加在后
    MergeVocab(commands::merge_vocab::Options),
    /// 按文本的 Unicode 字符数筛 vocab：留下的行逐字节原样写出
    FilterVocab(commands::filter_vocab::Options),
    /// 读回一个 .lx 打印 META、分节与某词的后继
    Report {
        path: PathBuf,
        #[arg(long)]
        word: Option<String>,
        #[arg(long, default_value_t = 10)]
        top: usize,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::ImportTsv { input, out } => commands::import_tsv::run(&input, &out),
        Command::ImportLexicon(options) => commands::import_lexicon::run(&options),
        Command::ImportRime(options) => commands::import_rime::run(&options),
        Command::ImportSeed {
            tghz,
            primary,
            phrases,
            out,
            primary_prior,
        } => commands::import_seed::run(&tghz, &primary, &phrases, &out, primary_prior),
        Command::Count(options) => commands::count::run(&options),
        Command::MergeVocab(options) => commands::merge_vocab::run(&options),
        Command::FilterVocab(options) => commands::filter_vocab::run(&options),
        Command::Keys(options) => commands::keys::run(&options),
        Command::SyllableTable { scheme } => commands::syllable_table::run(&scheme),
        Command::Pack(options) => commands::pack::run(&options),
        Command::Report { path, word, top } => commands::report::run(&path, word.as_deref(), top),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
