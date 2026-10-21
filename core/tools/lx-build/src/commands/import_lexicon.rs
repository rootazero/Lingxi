//! `import-lexicon`：基础词表 + 类别词表（文本、类别）→ 合并词表 + 独立的类别层词表。
//!
//! 基础词表已有的词不新增条目（基础词表优先，内容不动），只补 `FLAG_CATEGORY`；其余词按
//! 短语表整词命中、逐字主读音的顺序补读音，都补不到就丢弃并记进 `--samples`。
//! `--base-flag` 给基础词表的每一行打层级位（基础词库当 base 时传 `basic`）。
use std::path::PathBuf;

use clap::Args;

use crate::error::{Result, read_to_string, write_bytes};
use crate::infer::PhraseTable;
use crate::lexicon::{self, LexiconStats};
use crate::primary::Primaries;
use crate::report::render_lexicon_report;
use crate::vocab::{check_entries, parse_flag_name, read_vocab, write_vocab};

#[derive(Args)]
pub struct Options {
    /// 基础词表（vocab.tsv，五列）
    #[arg(long)]
    pub vocab: PathBuf,
    /// 类别词表：`文本<TAB>类别`（类别是逗号分隔的类别 id，本工具忽略但要求存在）
    #[arg(long)]
    pub words: PathBuf,
    /// kMandarin_8105 格式的主读音表，逐字推音用
    #[arg(long)]
    pub primary: PathBuf,
    /// phrase-pinyin-data 格式的短语表，整词命中优先
    #[arg(long)]
    pub phrases: PathBuf,
    /// 合并后的词表：基础条目原样在前，新增条目按 UTF-8 字节序在后
    #[arg(long)]
    pub out: PathBuf,
    /// 类别层词表：只含新增条目
    #[arg(long)]
    pub out_category: Option<PathBuf>,
    /// 统计报告：只含统计数字与新增词，不含基础词表的任何内容
    #[arg(long)]
    pub report: Option<PathBuf>,
    /// 找不到读音的新词落盘到这个路径（每行一个词）
    #[arg(long)]
    pub samples: Option<PathBuf>,
    /// 给基础词表的每一行打层级位：`basic` 或 `category`
    #[arg(long, value_parser = parse_flag_name)]
    pub base_flag: Option<u8>,
}

pub fn run(options: &Options) -> Result<()> {
    let mut base = read_vocab(&options.vocab)?;
    let mut stats = LexiconStats::default();
    let src = read_to_string(&options.words)?;
    let words = lexicon::parse_words(&options.words, &src, &mut stats)?;
    let phrases = PhraseTable::load(&options.phrases)?;
    let (primaries, unmappable) = Primaries::load(&options.primary)?;
    let result = lexicon::merge(
        &mut base,
        &words,
        &phrases,
        &primaries,
        options.base_flag.unwrap_or(0),
        &mut stats,
    );

    let mut merged = base;
    merged.extend(result.entries.iter().cloned());
    check_entries(&options.out, &merged)?;
    write_vocab(&options.out, &merged)?;
    if let Some(path) = &options.out_category {
        check_entries(path, &result.entries)?;
        write_vocab(path, &result.entries)?;
    }

    let new_words: Vec<String> = result.entries.iter().map(|e| e.text.clone()).collect();
    let md = render_lexicon_report(&stats, &new_words);
    if let Some(path) = &options.report {
        write_bytes(path, md.as_bytes())?;
        println!("report: {}", path.display());
    }
    if let Some(path) = &options.samples {
        write_bytes(path, render_samples(&result.unresolved).as_bytes())?;
        println!("samples: {} without reading", result.unresolved.len());
    }

    println!(
        "wrote {} entries to {} (base {}, new {})",
        merged.len(),
        options.out.display(),
        merged.len() - result.entries.len(),
        result.entries.len()
    );
    if let Some(path) = &options.out_category {
        println!(
            "wrote {} entries to {}",
            result.entries.len(),
            path.display()
        );
    }
    println!(
        "words: {} lines, {} unique, {} tagged in base, {} from phrases, {} inferred, {} without reading",
        stats.input_lines,
        stats.unique_words,
        stats.tagged_in_base,
        stats.from_phrases,
        stats.inferred,
        stats.no_reading
    );
    println!(
        "primary table: {} chars ({unmappable} unmappable)",
        primaries.len()
    );
    Ok(())
}

/// `--samples` 的内容：只有找不到读音的新词，每行一个。
fn render_samples(unresolved: &[String]) -> String {
    let mut out = String::new();
    for word in unresolved {
        out.push_str(word);
        out.push('\n');
    }
    out
}
