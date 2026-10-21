//! `merge-vocab`：两份 vocab 合成一份，base 赢。
//!
//! 词库分层的前提是「所有其它词库都是基础词库的扩充」：大而全词库（当前由 rime-wanxiang
//! 词表派生）必须把基础词库（seed.lx 派生）里上游词表没有的那批词也收进去。这个命令就是
//! 那一步。
//!
//! 语义：
//! - 输出 = base 的全部词条，顺序与 base 完全一致，行逐字节原样搬运；
//! - 接着追加 add 里 text 在 base 中不存在的词条，add 的顺序原样；同一 text 的多条读音
//!   整组追加，不拆散；
//! - text 在 base 与 add 里都有的：add 的那几行**整组丢弃**（base 赢）。不合并读音、不改
//!   base 的 flags / weight / prior；
//! - base 与 add 各自内部同 text 的多条读音是一个整体：要么整组保留，要么整组丢弃。
//!
//! 「逐字节不动」的**前提**：输入是 LF 换行、每行恰好 5 列（text/音节/weight/prior/flags）、
//! 没有注释行之外的任何多余字节。逐字节搬运靠的是「行文本 == 文件里的那段字节」，而
//! `str::lines()` 会吃掉行尾的 `\r`，所以 CRLF 文件会被静默改写成 LF；因此
//! `vocab::read_vocab_rows` 一发现行内含 `\r` 就硬报错。列数不是 5 也同理（多出的列会让
//! `with_flag` 改错列），`parse_row` 直接报错。
//!
//! `--add-flag <basic|category>` 额外给「这批词的来源层」打位：base 里 text 也出现在 add
//! 的那些行、以及从 add 追加的行，都置上该位。只改最后一列（flags），前行逐字节不动。
use std::borrow::Cow;
use std::path::PathBuf;

use clap::Args;
use foldhash::HashSet;

use crate::error::{Result, write_bytes};
use crate::report::{MergeStats, render_merge_report};
use crate::vocab::{
    VocabEntry, VocabRow, check_entries_refs, parse_flag_name, read_vocab_rows, write_vocab_rows,
};

#[derive(Args)]
pub struct Options {
    /// 基础词表（vocab.tsv，五列）：它的行原样保留在输出前面
    #[arg(long)]
    pub base: PathBuf,
    /// 并进来的词表：只有 text 在 base 里不存在的词条会被追加
    #[arg(long)]
    pub add: PathBuf,
    /// 合并后的词表
    #[arg(long)]
    pub out: PathBuf,
    /// 统计报告：只有数字，不含任何词条正文
    #[arg(long)]
    pub report: Option<PathBuf>,
    /// 给这批词的来源层打标记位：`basic` 或 `category`
    #[arg(long, value_parser = parse_flag_name)]
    pub add_flag: Option<u8>,
}

/// 只改 flags 列，其余列逐字节保留：`1.0` 不会被重新序列化成 `1.000000`。
///
/// `flags` 是解析好的那一行原有的位（读入时已校验过），所以这里不必再解析文本。
fn with_flag(line: &str, flags: u8, flag: u8) -> String {
    match line.rfind('\t') {
        // 行里有制表符是 `read_vocab_rows` 的既有前提（五列），走到这里必然成立。
        Some(split) => format!("{}{}", &line[..=split], flags | flag),
        None => line.to_string(),
    }
}

pub fn run(options: &Options) -> Result<()> {
    // 读的时候就校验：A/B 里有非法行（空文本、音节数不对、先验越界、同 text 的先验和
    // 不为 1）直接报错退出，不产出输出文件。
    let base = read_vocab_rows(&options.base)?;
    let add = read_vocab_rows(&options.add)?;

    let base_texts: HashSet<&str> = base.iter().map(|row| row.entry.text.as_str()).collect();
    let add_texts: HashSet<&str> = add.iter().map(|row| row.entry.text.as_str()).collect();

    let mut added: Vec<&VocabRow> = Vec::new();
    let mut added_texts: HashSet<&str> = HashSet::default();
    let mut skipped_texts: HashSet<&str> = HashSet::default();
    let mut skipped_entries = 0usize;
    for row in &add {
        if base_texts.contains(row.entry.text.as_str()) {
            // base 赢：add 的整个 text 组（这个 text 的所有读音）一起丢。
            skipped_entries += 1;
            skipped_texts.insert(row.entry.text.as_str());
        } else {
            added.push(row);
            added_texts.insert(row.entry.text.as_str());
        }
    }

    // base 的行默认原样借用；只有 --add-flag 且 text 出现在 add 里的行才复制一份改 flags。
    let mut rows: Vec<Cow<'_, VocabRow>> = Vec::with_capacity(base.len() + added.len());
    for row in &base {
        match options.add_flag {
            Some(flag) if add_texts.contains(row.entry.text.as_str()) => {
                rows.push(Cow::Owned(VocabRow {
                    entry: VocabEntry {
                        flags: row.entry.flags | flag,
                        ..row.entry.clone()
                    },
                    line: with_flag(&row.line, row.entry.flags, flag),
                }));
            }
            _ => rows.push(Cow::Borrowed(row)),
        }
    }
    for row in &added {
        match options.add_flag {
            Some(flag) => rows.push(Cow::Owned(VocabRow {
                entry: VocabEntry {
                    flags: row.entry.flags | flag,
                    ..row.entry.clone()
                },
                line: with_flag(&row.line, row.entry.flags, flag),
            })),
            None => rows.push(Cow::Borrowed(row)),
        }
    }

    let stats = MergeStats {
        base_entries: base.len(),
        base_texts: base_texts.len(),
        add_entries: add.len(),
        add_texts: add_texts.len(),
        added_entries: added.len(),
        added_texts: added_texts.len(),
        skipped_entries,
        skipped_texts: skipped_texts.len(),
        out_entries: rows.len(),
        out_texts: base_texts.len() + added_texts.len(),
        texts_before_dedup: base_texts.union(&add_texts).count(),
    };

    // 写出前的校验跟 `write_vocab` 同款：条目本身合法（文本非空且 ≤ 255 字节、音节 1..8），
    // 且同一文本各读音的先验和为 1。重复的 text 是整组丢弃的，所以合并后每个文本的先验和
    // 仍然是 1（base 的组完整，add 的组要么整组保留要么整组丢掉）。
    let refs: Vec<&VocabRow> = rows.iter().map(Cow::as_ref).collect();
    let entries: Vec<&VocabEntry> = refs.iter().map(|row| &row.entry).collect();
    check_entries_refs(&options.out, &entries)?;
    write_vocab_rows(&options.out, &refs)?;

    if let Some(path) = &options.report {
        write_bytes(path, render_merge_report(&stats).as_bytes())?;
        println!("report: {}", path.display());
    }
    println!(
        "merged: base {} + added {} -> out {}",
        stats.base_entries, stats.added_entries, stats.out_entries
    );
    Ok(())
}
