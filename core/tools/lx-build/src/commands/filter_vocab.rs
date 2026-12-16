//! `filter-vocab`：按文本的 Unicode 字符数筛词表，留下的行逐字节原样搬运。
//!
//! 用途：从大而全词表（`vocab-base.tsv`）里筛出「长词条」组成独立的领域词表
//! （`vocab-domain.tsv`），再打成不带语言模型的 `domain.lx`。默认按字符数筛选；
//! 显式传入基础库实际保留词表和语料计数时，可额外收录有计数依据的三字缺词。
//!
//! 语义：
//! - 输入的 5 列词表（表头 + text/音节/weight/prior/flags）由 `vocab::read_vocab_rows`
//!   解析与校验（表头、列数、先验和、CRLF、保留文本都在这里报错）；
//! - 逐行按 `text.chars().count() >= min_chars` 判定——**Unicode 标量值**计数，不是字节数，
//!   所以 `3D打印`（4 字）留下、`打印机`（3 字，但 9 字节）不留；
//! - 留下的行**逐字节原样**写回。常规条目保持原序，实验短词按原始计数降序、文本升序追加；
//! - 同一个 text 的各读音字符数必然相同，所以要么整组留下、要么整组丢掉，先验和仍是 1。
//! - `--exclude-vocab` 再按文本整组剔除另一份词表已有的词：扩展词库只收基础词库没有的词，
//!   同样整组进出，先验和不变。
use std::path::{Path, PathBuf};

use clap::Args;
use foldhash::{HashMap, HashSet};

use crate::counts::read_unigram;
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
    /// 实验模式：`pack --retained-vocab-out` 导出的基础库成员（要求 --min-chars=4）
    #[arg(long, requires = "short_coverage_unigram")]
    pub short_coverage_base: Option<PathBuf>,
    /// 实验模式：与基础库打包使用的同一份 unigram.tsv
    #[arg(long, requires = "short_coverage_base")]
    pub short_coverage_unigram: Option<PathBuf>,
    /// 剔除文本出现在这份词表里的条目（扩展词库只收基础词表没有的词）
    #[arg(long, conflicts_with = "short_coverage_base")]
    pub exclude_vocab: Option<PathBuf>,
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
    let excluded_rows = match &options.exclude_vocab {
        Some(path) => read_vocab_rows(path)?,
        None => Vec::new(),
    };
    let excluded: HashSet<&str> = excluded_rows
        .iter()
        .map(|row| row.entry.text.as_str())
        .collect();
    let mut kept: Vec<&VocabRow> = rows
        .iter()
        .filter(|row| row.entry.text.chars().count() >= options.min_chars)
        .filter(|row| !excluded.contains(row.entry.text.as_str()))
        .collect();
    let mut short_coverage_entries = 0;
    if let (Some(base), Some(unigram)) = (
        &options.short_coverage_base,
        &options.short_coverage_unigram,
    ) {
        if options.min_chars != 4 {
            return Err(Error::Invalid(
                "short coverage requires --min-chars 4".to_string(),
            ));
        }
        let supplemental = select_short_coverage(&rows, base, unigram)?;
        short_coverage_entries = supplemental.len();
        kept.extend(supplemental);
    }
    // 空产物不是「筛得干净」，是门槛写错了：下游会拿到一本没有任何词的领域词典。
    if kept.is_empty() {
        return Err(Error::Invalid(format!(
            "no eligible entry in {} (min chars: {}, excluded texts: {})",
            options.vocab.display(),
            options.min_chars,
            excluded.len()
        )));
    }

    write_filtered(options, &rows, &kept, short_coverage_entries)
}

fn write_filtered(
    options: &Options,
    rows: &[VocabRow],
    kept: &[&VocabRow],
    short_coverage_entries: usize,
) -> Result<()> {
    let kept_texts = unique_texts(kept.iter().map(|row| row.entry.text.as_str()));
    let input_texts = unique_texts(rows.iter().map(|row| row.entry.text.as_str()));
    let stats = FilterStats {
        min_chars: options.min_chars,
        input_entries: rows.len(),
        input_texts,
        kept_entries: kept.len(),
        short_coverage_entries,
        kept_texts,
        dropped_entries: rows.len() - kept.len(),
        dropped_texts: input_texts - kept_texts,
    };

    // 常规长度筛选保留整个文本的所有读音。额外纳入的三字词只允许有一条显式读音。
    // 复用常规校验，确保写出前每个文本的读音先验和仍为 1。
    let entries: Vec<&VocabEntry> = kept.iter().map(|row| &row.entry).collect();
    check_entries_refs(&options.out, &entries)?;
    write_vocab_rows(&options.out, kept)?;

    if let Some(path) = &options.report {
        write_bytes(path, render_filter_report(&stats).as_bytes())?;
        println!("report: {}", path.display());
    }
    println!(
        "filtered: {} -> {} entries (>= {} chars)",
        stats.input_entries, stats.kept_entries, stats.min_chars
    );
    if options.short_coverage_base.is_some() {
        println!("short coverage entries: {short_coverage_entries}");
    }
    Ok(())
}

const MIN_SHORT_COVERAGE_COUNT: u64 = 20;
const MAX_SHORT_COVERAGE_ENTRIES: usize = 65_536;

fn select_short_coverage<'a>(
    rows: &'a [VocabRow],
    retained_path: &Path,
    unigram_path: &Path,
) -> Result<Vec<&'a VocabRow>> {
    let retained_rows = read_vocab_rows(retained_path)?;
    let retained_texts: HashSet<&str> = retained_rows
        .iter()
        .map(|row| row.entry.text.as_str())
        .filter(|text| text.chars().count() == 3)
        .collect();
    let counts = read_unigram(unigram_path)?;
    let mut reading_counts = HashMap::<&str, usize>::default();
    for row in rows
        .iter()
        .filter(|row| row.entry.text.chars().count() == 3)
    {
        *reading_counts.entry(&row.entry.text).or_default() += 1;
    }
    let mut ranked: Vec<_> = rows
        .iter()
        .filter_map(|row| {
            let text = row.entry.text.as_str();
            // v1 flags 为 0 的行来自显式上游读音，且未被归入基础或类别保留层。
            if row.entry.flags != 0
                || reading_counts.get(text) != Some(&1)
                || retained_texts.contains(text)
            {
                return None;
            }
            let count = counts.get(text).copied().unwrap_or(0);
            (count >= MIN_SHORT_COVERAGE_COUNT).then_some((count, row))
        })
        .collect();
    ranked.sort_unstable_by(|(left_count, left), (right_count, right)| {
        right_count
            .cmp(left_count)
            .then_with(|| left.entry.text.cmp(&right.entry.text))
    });
    ranked.truncate(MAX_SHORT_COVERAGE_ENTRIES);
    Ok(ranked.into_iter().map(|(_, row)| row).collect())
}

/// 不同文本数。行已经按输入顺序排好，`Vec` + `contains` 在百万级词表上是 O(n²)，
/// 所以走一次 `HashSet`。
fn unique_texts<'a>(texts: impl Iterator<Item = &'a str>) -> usize {
    texts.collect::<HashSet<&str>>().len()
}
