//! `filter-vocab`：按文本的 Unicode 字符数筛词表，留下的行逐字节原样搬运。
//!
//! 用途：从大而全词表（`vocab-base.tsv`）里筛出「长词条」组成独立的领域词表
//! （`vocab-domain.tsv`），再打成不带语言模型的 `domain.lx`。领域层只收 ≥4 字的词，
//! 因为 1–3 字词已经由 base 词库覆盖，领域层的价值在专名、成语与长术语。
//!
//! 语义：
//! - 输入的 5 列词表（表头 + text/音节/weight/prior/flags）由 `vocab::read_vocab_rows`
//!   解析与校验（表头、列数、先验和、CRLF、保留文本都在这里报错）；
//! - 逐行按 `text.chars().count() >= min_chars` 判定——**Unicode 标量值**计数，不是字节数，
//!   所以 `3D打印`（4 字）留下、`打印机`（3 字，但 9 字节）不留；
//! - 留下的行**逐字节原样**写回（不重新序列化 prior / flags），行序与输入一致；
//! - 同一个 text 的各读音字符数必然相同，所以要么整组留下、要么整组丢掉，先验和仍是 1。
use std::path::PathBuf;

use clap::Args;

use crate::error::{Error, Result, write_bytes};
use crate::report::{FilterStats, render_filter_report};
use crate::vocab::{VocabEntry, VocabRow, check_entries_refs, read_vocab_rows, write_vocab_rows};

#[derive(Args)]
pub struct Options {
    /// 输入词表（五列，`# lx-build vocab v1` 表头）
    #[arg(long)]
    pub vocab: PathBuf,
    /// 输出词表（同格式，只保留文本字符数 ≥ `--min-chars` 的条目）
    #[arg(long)]
    pub out: PathBuf,
    /// 保留文本 Unicode 字符数 ≥ 该值的条目；必须 ≥ 1（0 等于不筛）
    #[arg(long, default_value_t = 4)]
    pub min_chars: usize,
    /// 统计报告：只有数字，不含任何词条正文
    #[arg(long)]
    pub report: Option<PathBuf>,
}

pub fn run(options: &Options) -> Result<()> {
    // 0 等于「所有条目都过门槛」，那就是一条都没筛掉——静默产出全量词表只会让下游
    // 以为领域层生效了，所以直接报错。
    if options.min_chars == 0 {
        return Err(Error::Invalid(
            "--min-chars must be at least 1 (0 would keep every entry)".to_string(),
        ));
    }

    let rows = read_vocab_rows(&options.vocab)?;
    let kept: Vec<&VocabRow> = rows
        .iter()
        .filter(|row| row.entry.text.chars().count() >= options.min_chars)
        .collect();
    // 空产物不是「筛得干净」，是门槛写错了：下游会拿到一本没有任何词的领域词典。
    if kept.is_empty() {
        return Err(Error::Invalid(format!(
            "no entry in {} has {}+ characters",
            options.vocab.display(),
            options.min_chars
        )));
    }

    let stats = FilterStats {
        min_chars: options.min_chars,
        input_entries: rows.len(),
        input_texts: unique_texts(rows.iter().map(|row| row.entry.text.as_str())),
        kept_entries: kept.len(),
        kept_texts: unique_texts(kept.iter().map(|row| row.entry.text.as_str())),
        dropped_entries: rows.len() - kept.len(),
        dropped_texts: unique_texts(
            rows.iter()
                .filter(|row| row.entry.text.chars().count() < options.min_chars)
                .map(|row| row.entry.text.as_str()),
        ),
    };

    // 写出前的校验跟 `write_vocab` 同款：条目本身合法，且同一文本各读音的先验和为 1。
    // 字符数是文本的属性，筛完不会拆散任何一组读音，所以先验和仍然成立——这里不假设，
    // 而是照旧校验一遍。
    let entries: Vec<&VocabEntry> = kept.iter().map(|row| &row.entry).collect();
    check_entries_refs(&options.out, &entries)?;
    write_vocab_rows(&options.out, &kept)?;

    if let Some(path) = &options.report {
        write_bytes(path, render_filter_report(&stats).as_bytes())?;
        println!("report: {}", path.display());
    }
    println!(
        "filtered: {} -> {} entries (>= {} chars)",
        stats.input_entries, stats.kept_entries, stats.min_chars
    );
    Ok(())
}

/// 不同文本数。行已经按输入顺序排好，`Vec` + `contains` 在百万级词表上是 O(n²)，
/// 所以走一次 `HashSet`。
fn unique_texts<'a>(texts: impl Iterator<Item = &'a str>) -> usize {
    texts.collect::<foldhash::HashSet<&str>>().len()
}
