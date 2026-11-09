//! 五列 `vocab.tsv`：文本、音节名、权重、读音先验、flags。所有导入器写它，count/keys/pack 读它。
use std::io::Write;
use std::path::Path;

use dict::{
    FLAG_AMBIGUOUS, FLAG_BASIC, FLAG_CATEGORY, FLAG_INFERRED, MAX_SYLLABLES, MAX_TEXT_BYTES,
};
use foldhash::HashMap;
use format::SENTENCE_START;
use pinyin::syllable;

#[cfg(test)]
use crate::error::Error;
use crate::error::{Result, parse_error, read_to_string, write_bytes};
use crate::reading::syllable_ids;

pub const HEADER: &str = "# lx-build vocab v1";

/// 层级标记的名字 → 位。`merge-vocab --add-flag` / `import-lexicon --base-flag` 用它，
/// 名字空间只有一个：叫 `basic` 就是基础层的位，叫 `category` 就是类别层的位。
pub fn flag_bit(name: &str) -> Option<u8> {
    match name {
        "basic" => Some(FLAG_BASIC),
        "category" => Some(FLAG_CATEGORY),
        _ => None,
    }
}

/// clap 的 `value_parser`：未知名字直接报错退出，不静默当成 0。
pub fn parse_flag_name(name: &str) -> std::result::Result<u8, String> {
    flag_bit(name)
        .ok_or_else(|| format!("unknown layer flag `{name}` (expected `basic` or `category`)"))
}

#[derive(Clone, Debug, PartialEq)]
pub struct VocabEntry {
    pub text: String,
    pub syllables: Vec<u16>,
    pub weight: u32,
    /// 同一文本各读音的先验，之和为 1。
    pub prior: f32,
    pub flags: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DropReason {
    Empty,
    TooLong,
    ReservedText,
}

impl DropReason {
    fn message(self) -> &'static str {
        match self {
            Self::Empty => "Empty",
            Self::TooLong => "TooLong",
            Self::ReservedText => "reserved text <s>",
        }
    }
}

/// 词库能收的条目：文本非空、不是句首标记且 ≤ 255 字节，音节 1..=8 个。
pub fn check_entry(text: &str, syllables: &[u16]) -> Option<DropReason> {
    if text == SENTENCE_START {
        return Some(DropReason::ReservedText);
    }
    if text.is_empty() || syllables.is_empty() {
        return Some(DropReason::Empty);
    }
    if text.len() > MAX_TEXT_BYTES || syllables.len() > MAX_SYLLABLES {
        return Some(DropReason::TooLong);
    }
    None
}

pub fn syllable_names(ids: &[u16]) -> String {
    ids.iter()
        .map(|&id| syllable(id).unwrap_or("?"))
        .collect::<Vec<_>>()
        .join(" ")
}

/// 没打 `FLAG_INFERRED` 的条目按同文本的权重占比算先验（权重全 0 时均分）；
/// 推音条目的先验由推音过程给定，这里不动。
pub fn assign_priors(entries: &mut [VocabEntry]) {
    let mut totals: HashMap<&str, (u64, u32)> = HashMap::default();
    for entry in entries.iter().filter(|e| e.flags & FLAG_INFERRED == 0) {
        let slot = totals.entry(entry.text.as_str()).or_insert((0, 0));
        slot.0 += u64::from(entry.weight);
        slot.1 += 1;
    }
    let priors: Vec<f32> = entries
        .iter()
        .map(|entry| match totals.get(entry.text.as_str()) {
            _ if entry.flags & FLAG_INFERRED != 0 => entry.prior,
            Some(&(total, _)) if total > 0 => entry.weight as f32 / total as f32,
            Some(&(_, count)) => 1.0 / count as f32,
            None => entry.prior,
        })
        .collect();
    for (entry, prior) in entries.iter_mut().zip(priors) {
        entry.prior = prior;
    }
}

/// 写盘前的不变量检查：每条条目过 `check_entry`，且同一文本各读音的先验之和为 1。
/// 报错的行号按「文件里有表头」的词表算（第 1 行是表头，第 i 条条目在第 i+2 行）。
pub fn check_entries(path: &Path, entries: &[VocabEntry]) -> Result<()> {
    let refs: Vec<&VocabEntry> = entries.iter().collect();
    check_entries_refs(path, &refs)
}

/// 同 `check_entries`，但条目由调用方以引用给出：合并百万级词表时不必克隆整份词表。
pub fn check_entries_refs(path: &Path, entries: &[&VocabEntry]) -> Result<()> {
    for (index, entry) in entries.iter().enumerate() {
        if let Some(reason) = check_entry(&entry.text, &entry.syllables) {
            return Err(parse_error(path, index + 2, reason.message()));
        }
    }
    let lines: Vec<usize> = (0..entries.len()).map(|index| index + 2).collect();
    check_priors(path, entries, &lines)
}

pub fn write_vocab(path: &Path, entries: &[VocabEntry]) -> Result<()> {
    // 全部预检后才能创建目录或覆盖输出；行号对应将写出的五列词表。
    for (index, entry) in entries.iter().enumerate() {
        if let Some(reason) = check_entry(&entry.text, &entry.syllables) {
            return Err(parse_error(path, index + 2, reason.message()));
        }
    }
    let mut out = String::with_capacity(entries.len() * 24 + HEADER.len() + 1);
    out.push_str(HEADER);
    out.push('\n');
    for entry in entries {
        out.push_str(&format!(
            "{}\t{}\t{}\t{:.6}\t{}\n",
            entry.text,
            syllable_names(&entry.syllables),
            entry.weight,
            entry.prior,
            entry.flags
        ));
    }
    write_bytes(path, out.as_bytes())
}

pub fn read_vocab(path: &Path) -> Result<Vec<VocabEntry>> {
    Ok(read_vocab_rows(path)?
        .into_iter()
        .map(|row| row.entry)
        .collect())
}

/// 词表条目 + 它在文件里的原始行（逐字节，不含行尾换行）。
///
/// 合并词表时要把 base 的行原样搬到输出里（base 赢、行不动），所以得留住「文件里那一行
/// 到底长什么样」：`read_vocab` 只留解析后的字段，重新序列化会改写 prior 的小数位数
/// （`1.0` → `1.000000`），那就不是「逐字节不动」了。
#[derive(Clone, Debug, PartialEq)]
pub struct VocabRow {
    pub entry: VocabEntry,
    pub line: String,
}

/// 读词表，逐条给出条目与它的原始行。解析、报错行号与校验跟 `read_vocab` 完全一致。
///
/// 只接受 LF 换行：`merge-vocab` 的「base 行逐字节不动」以「行文本 == 文件里的那一段字节」
/// 为前提，而 `str::lines()` 会悄悄吃掉行尾的 `\r`，CRLF 文件读进来再写出去就被改写成了
/// LF。所以行内含 `\r` 直接报错，绝不静默改写。
pub fn read_vocab_rows(path: &Path) -> Result<Vec<VocabRow>> {
    let src = read_to_string(path)?;
    if let Some(pos) = src.find('\r') {
        let line = src[..pos].bytes().filter(|&b| b == b'\n').count() + 1;
        return Err(parse_error(
            path,
            line,
            "file has CRLF (or lone CR) line endings; lx-build vocab files must use LF",
        ));
    }
    let mut lines = src.lines().enumerate();
    match lines.next() {
        Some((_, first)) if first == HEADER => {}
        _ => return Err(parse_error(path, 1, format!("expected header `{HEADER}`"))),
    }
    let mut entries = Vec::new();
    let mut raw = Vec::new();
    let mut entry_lines = Vec::new();
    for (index, line) in lines {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        entries.push(parse_row(line, index + 1).map_err(|msg| parse_error(path, index + 1, msg))?);
        raw.push(line.to_string());
        entry_lines.push(index + 1);
    }
    let refs: Vec<&VocabEntry> = entries.iter().collect();
    check_priors(path, &refs, &entry_lines)?;
    Ok(entries
        .into_iter()
        .zip(raw)
        .map(|(entry, line)| VocabRow { entry, line })
        .collect())
}

/// 按已有的原始行写出词表（表头 + 行文本）。行文本逐字节保留，所以 base 的行搬过去就是
/// 原来的样子。调用方负责先跑 `check_entries`（与 `write_vocab` 同款校验）。
pub fn write_vocab_rows(path: &Path, rows: &[&VocabRow]) -> Result<()> {
    let out = encode_vocab_rows(rows);
    write_bytes(path, out.as_bytes())
}

/// Atomically replace a vocabulary output without following a destination link.
///
/// The temporary file is created in the destination directory and then renamed into
/// place. A pre-existing symlink or hard link is replaced at its path, leaving the
/// linked target untouched even if the destination changed after alias validation.
pub fn write_vocab_rows_atomic(path: &Path, rows: &[&VocabRow]) -> Result<()> {
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent).map_err(|source| crate::error::io_error(parent, source))?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)
        .map_err(|source| crate::error::io_error(parent, source))?;
    let out = encode_vocab_rows(rows);
    temporary
        .write_all(out.as_bytes())
        .map_err(|source| crate::error::io_error(path, source))?;
    temporary
        .as_file()
        .sync_all()
        .map_err(|source| crate::error::io_error(path, source))?;
    temporary
        .persist(path)
        .map_err(|error| crate::error::io_error(path, error.error))?;
    Ok(())
}

fn encode_vocab_rows(rows: &[&VocabRow]) -> String {
    let mut out = String::with_capacity(rows.len() * 24 + HEADER.len() + 1);
    out.push_str(HEADER);
    out.push('\n');
    for row in rows {
        out.push_str(&row.line);
        out.push('\n');
    }
    out
}

/// 词库文件的不变量：每个文本的读音先验都落在 `[0, 1]`，且同一文本各读音的先验之和为
/// 1（±1e-3，浮点累加误差的容差）。是导入器（`assign_priors`）写下的约定，不是运行时才
/// 产生的条件，所以这里检查得越早越好——否则后面的分数/切词计算会悄悄拿着错的先验跑。
fn check_priors(path: &Path, entries: &[&VocabEntry], lines: &[usize]) -> Result<()> {
    let mut order: Vec<&str> = Vec::new();
    let mut sums: HashMap<&str, (f64, usize)> = HashMap::default();
    for (entry, &line) in entries.iter().zip(lines) {
        if !(0.0..=1.0).contains(&entry.prior) {
            return Err(parse_error(
                path,
                line,
                format!(
                    "prior {} for `{}` is out of [0, 1]",
                    entry.prior, entry.text
                ),
            ));
        }
        let slot = sums.entry(entry.text.as_str()).or_insert_with(|| {
            order.push(entry.text.as_str());
            (0.0, line)
        });
        slot.0 += f64::from(entry.prior);
    }
    for text in order {
        let &(sum, line) = &sums[text];
        if (sum - 1.0).abs() > 1e-3 {
            return Err(parse_error(
                path,
                line,
                format!("priors for `{text}` sum to {sum:.6}, expected 1"),
            ));
        }
    }
    Ok(())
}

/// 解析一行五列词表。列数必须**恰好** 5 列：多出来的列若被放过，`merge_vocab::with_flag`
/// 就会用 `rfind('\t')` 把 flags 写到第 6 列、并丢掉真正的 flags 列（原 flags 变成孤儿
/// 列留在行中间），产物被静默写坏。`line_no` 只用进错误信息。
fn parse_row(line: &str, line_no: usize) -> std::result::Result<VocabEntry, String> {
    let mut cols = line.split('\t');
    let text = cols.next().ok_or("missing text")?.to_string();
    let syllables = syllable_ids(cols.next().ok_or("missing syllables")?)
        .map_err(|s| format!("unknown syllable `{s}`"))?;
    let weight = cols
        .next()
        .ok_or("missing weight")?
        .parse()
        .map_err(|_| "bad weight".to_string())?;
    let prior = cols
        .next()
        .ok_or("missing prior")?
        .parse()
        .map_err(|_| "bad prior".to_string())?;
    let flags: u8 = cols
        .next()
        .ok_or("missing flags")?
        .parse()
        .map_err(|_| "bad flags".to_string())?;
    if let Some(extra) = cols.next() {
        let count = 5 + 1 + cols.count();
        return Err(format!(
            "第 {line_no} 行字段数为 {count}，期望 5 列（text/音节/weight/prior/flags），第 6 列起为 `{}`",
            extra
        ));
    }
    if flags & !(FLAG_INFERRED | FLAG_AMBIGUOUS | FLAG_CATEGORY | FLAG_BASIC) != 0 {
        return Err(format!("unknown flag bits in {flags}"));
    }
    if let Some(reason) = check_entry(&text, &syllables) {
        return Err(reason.message().into());
    }
    Ok(VocabEntry {
        text,
        syllables,
        weight,
        prior,
        flags,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(text: &str, pinyin: &str, weight: u32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior: 0.0,
            flags: 0,
        }
    }

    #[test]
    fn reserved_vocab_is_rejected_before_output_changes() {
        let dir = tempfile::tempdir().unwrap();
        let out = dir.path().join("out.tsv");
        std::fs::write(&out, b"sentinel").unwrap();
        let reserved = entry("<s>", "hao", 100);
        assert_eq!(
            check_entry(&reserved.text, &reserved.syllables),
            Some(DropReason::ReservedText)
        );
        assert_eq!(check_entry("<s>", &[]), Some(DropReason::ReservedText));
        assert_eq!(check_entry("x<s>", &reserved.syllables), None);
        let entries = [entry("好", "hao", 100), reserved];
        assert!(
            write_vocab(&out, &entries)
                .unwrap_err()
                .to_string()
                .contains("reserved text <s>")
        );
        assert_eq!(std::fs::read(&out).unwrap(), b"sentinel");
        let missing = dir.path().join("missing/out.tsv");
        assert!(write_vocab(&missing, &entries).is_err());
        assert!(!missing.parent().unwrap().exists());
        let input = dir.path().join("input.tsv");
        std::fs::write(&input, "# lx-build vocab v1\n<s>\thao\t100\t1.000000\t0\n").unwrap();
        let err = read_vocab(&input).unwrap_err();
        assert!(matches!(err, Error::Parse { line: 2, .. }));
        assert!(err.to_string().contains("reserved text <s>"));
    }

    #[test]
    fn priors_are_weight_shares_per_text() {
        let mut entries = vec![
            entry("的", "de", 9900),
            entry("的", "di", 100),
            entry("好", "hao", 5),
            VocabEntry {
                prior: 0.25,
                flags: FLAG_INFERRED,
                ..entry("推", "tui", 100)
            },
        ];
        assign_priors(&mut entries);
        assert!((entries[0].prior - 0.99).abs() < 1e-6);
        assert!((entries[1].prior - 0.01).abs() < 1e-6);
        assert!((entries[2].prior - 1.0).abs() < 1e-6);
        assert!((entries[3].prior - 0.25).abs() < 1e-6); // 推音条目保留自己的先验
    }

    #[test]
    fn zero_weights_share_evenly() {
        let mut entries = vec![entry("长", "chang", 0), entry("长", "zhang", 0)];
        assign_priors(&mut entries);
        assert!((entries[0].prior - 0.5).abs() < 1e-6);
    }

    #[test]
    fn tsv_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("v.tsv");
        let mut entries = vec![entry("好的", "hao de", 9000), entry("的", "di", 100)];
        entries[1].flags = FLAG_AMBIGUOUS;
        assign_priors(&mut entries);
        write_vocab(&path, &entries).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("# lx-build vocab v1\n"), "{text}");
        assert!(text.contains("好的\thao de\t9000\t1.000000\t0\n"), "{text}");
        assert!(text.contains("的\tdi\t100\t1.000000\t2\n"), "{text}");
        assert_eq!(read_vocab(&path).unwrap(), entries);
    }

    #[test]
    fn atomic_rows_replace_destination_without_mutating_hard_link_target() {
        let dir = tempfile::tempdir().unwrap();
        let output = dir.path().join("output.tsv");
        let victim = dir.path().join("victim.tsv");
        std::fs::write(&victim, b"victim").unwrap();
        std::fs::hard_link(&victim, &output).unwrap();
        let row = VocabRow {
            entry: entry("好", "hao", 100),
            line: "好\thao\t100\t1.000000\t0".into(),
        };

        write_vocab_rows_atomic(&output, &[&row]).unwrap();

        assert_eq!(std::fs::read(&victim).unwrap(), b"victim");
        assert_eq!(
            std::fs::read_to_string(&output).unwrap(),
            "# lx-build vocab v1\n好\thao\t100\t1.000000\t0\n"
        );
    }

    #[test]
    fn read_rejects_bad_rows() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bad.tsv");
        std::fs::write(&path, "# lx-build vocab v1\n好\thao\tx\t1\t0\n").unwrap();
        assert!(matches!(
            read_vocab(&path),
            Err(Error::Parse { line: 2, .. })
        ));
        std::fs::write(&path, "好\thao\t1\t1\t0\n").unwrap();
        assert!(matches!(
            read_vocab(&path),
            Err(Error::Parse { line: 1, .. })
        ));
    }

    /// 多出来的列必须硬报错：否则 `merge-vocab` 的 flags 会被写进第 6 列，真 flags 丢失。
    #[test]
    fn extra_columns_are_rejected_with_line_and_count() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("extra.tsv");
        std::fs::write(
            &path,
            "# lx-build vocab v1\n好\thao\t900\t1.000000\t0\textra\n",
        )
        .unwrap();
        let err = read_vocab(&path).unwrap_err();
        assert!(matches!(err, Error::Parse { line: 2, .. }), "{err}");
        let msg = err.to_string();
        assert!(msg.contains("第 2 行字段数为 6"), "{msg}");
        assert!(msg.contains("期望 5 列"), "{msg}");
        // 缺列同样报错（不会把缺失的列当成合法行）。
        std::fs::write(&path, "# lx-build vocab v1\n好\thao\t900\t1.000000\n").unwrap();
        assert!(read_vocab(&path).is_err());
    }

    /// CRLF 必须硬报错：`str::lines()` 会吃掉 `\r`，静默把文件改写成 LF 就不是「逐字节不动」了。
    #[test]
    fn crlf_vocab_is_rejected() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("crlf.tsv");
        std::fs::write(
            &path,
            "# lx-build vocab v1\r\n好\thao\t900\t1.000000\t0\r\n",
        )
        .unwrap();
        let err = read_vocab(&path).unwrap_err();
        assert!(matches!(err, Error::Parse { line: 1, .. }), "{err}");
        assert!(err.to_string().contains("must use LF"), "{err}");
    }

    #[test]
    fn read_rejects_priors_that_dont_sum_to_one() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bad-priors.tsv");
        // 「长」的两个读音先验 0.8 + 0.7 = 1.5，不满足 assign_priors 的不变量。
        std::fs::write(
            &path,
            "# lx-build vocab v1\n长\tchang\t100\t0.800000\t0\n长\tzhang\t100\t0.700000\t0\n",
        )
        .unwrap();
        let err = read_vocab(&path).unwrap_err();
        // 报的是「长」第一次出现的行号（2），不是凑出超额和的那一行。
        assert!(matches!(err, Error::Parse { line: 2, .. }), "{err}");
        assert!(err.to_string().contains("sum to 1.5"), "{err}");
    }

    #[test]
    fn read_rejects_prior_out_of_range() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bad-prior-range.tsv");
        std::fs::write(&path, "# lx-build vocab v1\n好\thao\t100\t1.500000\t0\n").unwrap();
        let err = read_vocab(&path).unwrap_err();
        assert!(matches!(err, Error::Parse { line: 2, .. }), "{err}");
    }

    #[test]
    fn check_entry_flags_long_and_empty() {
        assert_eq!(check_entry("好", &[119]), None);
        assert_eq!(check_entry("", &[119]), Some(DropReason::Empty));
        assert_eq!(check_entry("好", &[]), Some(DropReason::Empty));
        assert_eq!(check_entry("好", &[1; 9]), Some(DropReason::TooLong));
        assert_eq!(
            check_entry(&"好".repeat(90), &[1; 8]),
            Some(DropReason::TooLong)
        );
    }
}
