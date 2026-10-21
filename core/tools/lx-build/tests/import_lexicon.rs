#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

use std::path::{Path, PathBuf};

use dict::{Dictionary, ScoredEntry, entry::parse_pinyin};

const BASE: &str =
    "# lx-build vocab v1\n中文\tzhong wen\t900\t1.000000\t0\n你好\tni hao\t800\t1.000000\t0\n";
const PRIMARY: &str = "U+4E2D: zhōng  # 中\nU+6587: wén  # 文\n";
const PHRASES: &str = "计算机: jì suàn jī\n";
const WORDS: &str = "计算机\tit,chengyu\n计算机\tit\n中文\tit\n文\tit\nX\tit\n";

struct Paths {
    merged: PathBuf,
    category: PathBuf,
    report: PathBuf,
    samples: PathBuf,
}

struct Inputs {
    vocab: PathBuf,
    words: PathBuf,
    primary: PathBuf,
    phrases: PathBuf,
}

/// 写好全部输入文件。
fn write_inputs(dir: &Path) -> Inputs {
    let inputs = Inputs {
        vocab: dir.join("base.tsv"),
        words: dir.join("words.tsv"),
        primary: dir.join("primary.txt"),
        phrases: dir.join("phrases.txt"),
    };
    std::fs::write(&inputs.vocab, BASE).unwrap();
    std::fs::write(&inputs.words, WORDS).unwrap();
    std::fs::write(&inputs.primary, PRIMARY).unwrap();
    std::fs::write(&inputs.phrases, PHRASES).unwrap();
    inputs
}

/// 写好全部输入并跑一次 `import-lexicon`，返回四个产物路径。
fn run(dir: &Path) -> Paths {
    run_with(dir, &[])
}

/// 同 `run`，但可以附加额外参数（如 `--base-flag basic`）。
fn run_with(dir: &Path, extra: &[&str]) -> Paths {
    let inputs = write_inputs(dir);
    let paths = Paths {
        merged: dir.join("merged.tsv"),
        category: dir.join("category.tsv"),
        report: dir.join("report.md"),
        samples: dir.join("samples.txt"),
    };
    let mut args = vec![
        "import-lexicon",
        "--vocab",
        inputs.vocab.to_str().unwrap(),
        "--words",
        inputs.words.to_str().unwrap(),
        "--primary",
        inputs.primary.to_str().unwrap(),
        "--phrases",
        inputs.phrases.to_str().unwrap(),
        "--out",
        paths.merged.to_str().unwrap(),
        "--out-category",
        paths.category.to_str().unwrap(),
        "--report",
        paths.report.to_str().unwrap(),
        "--samples",
        paths.samples.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let output = lx_build(&args);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    paths
}

/// 跑一次但不检查退出码（用来测参数错误）。
fn run_raw(dir: &Path, extra: &[&str]) -> std::process::Output {
    let inputs = write_inputs(dir);
    let out = dir.join("merged.tsv");
    let mut args = vec![
        "import-lexicon",
        "--vocab",
        inputs.vocab.to_str().unwrap(),
        "--words",
        inputs.words.to_str().unwrap(),
        "--primary",
        inputs.primary.to_str().unwrap(),
        "--phrases",
        inputs.phrases.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    lx_build(&args)
}

/// 词表行：文本、音节名、权重、先验、flags。
fn rows(path: &Path) -> Vec<(String, String, u32, f32, u8)> {
    let text = std::fs::read_to_string(path).unwrap();
    let mut lines = text.lines();
    assert_eq!(lines.next(), Some("# lx-build vocab v1"));
    lines
        .filter(|line| !line.trim().is_empty())
        .map(|line| {
            let mut cols = line.split('\t');
            let text = cols.next().unwrap().to_string();
            let syllables = cols.next().unwrap().to_string();
            let weight: u32 = cols.next().unwrap().parse().unwrap();
            let prior: f32 = cols.next().unwrap().parse().unwrap();
            let flags: u8 = cols.next().unwrap().parse().unwrap();
            assert_eq!(cols.next(), None, "五列格式：{line}");
            (text, syllables, weight, prior, flags)
        })
        .collect()
}

#[test]
fn phrase_hit_and_inferred_entries_get_category_flag() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let rows = rows(&paths.merged);
    // 基础词表原样在前。
    assert_eq!(rows[0].0, "中文");
    assert_eq!(rows[1].0, "你好");
    // 新条目按 UTF-8 字节序：文(E6..) < 计算机(E8..)。
    let new: Vec<&(String, String, u32, f32, u8)> = rows.iter().skip(2).collect();
    assert_eq!(new.len(), 2);
    assert_eq!(new[0].0, "文");
    assert_eq!(new[0].1, "wen");
    assert_eq!(new[0].2, 100);
    assert_eq!(new[0].3, 1.0);
    assert_eq!(new[0].4, 0b101, "类别层 + 逐字推音");
    assert_eq!(new[1].0, "计算机");
    assert_eq!(new[1].1, "ji suan ji");
    assert_eq!(new[1].2, 100);
    assert_eq!(new[1].3, 1.0);
    assert_eq!(new[1].4, 0b100, "类别层，整词短语命中");
}

#[test]
fn base_dictionary_wins_on_content_and_is_tagged_category() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let text = std::fs::read_to_string(&paths.merged).unwrap();
    // 基础词表的读音、权重、先验不动，只多出类别位（4）。
    assert!(
        text.contains("中文\tzhong wen\t900\t1.000000\t4\n"),
        "{text}"
    );
    // 不在类别词表里的基础词完全不动。
    assert!(text.contains("你好\tni hao\t800\t1.000000\t0\n"), "{text}");
    // 类别词表里的同一个词不会再来一遍。
    assert_eq!(text.matches("中文\t").count(), 1, "{text}");
}

#[test]
fn base_flag_tags_every_base_row() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run_with(dir.path(), &["--base-flag", "basic"]);
    let text = std::fs::read_to_string(&paths.merged).unwrap();
    // 基础词表两行都带 FLAG_BASIC（8）；「中文」同时在类别词表里，再加 4。
    assert!(
        text.contains("中文\tzhong wen\t900\t1.000000\t12\n"),
        "{text}"
    );
    assert!(text.contains("你好\tni hao\t800\t1.000000\t8\n"), "{text}");
    // 新增条目不带基础位。
    assert!(
        text.contains("计算机\tji suan ji\t100\t1.000000\t4\n"),
        "{text}"
    );
}

#[test]
fn unknown_flag_name_is_rejected() {
    let dir = tempfile::tempdir().unwrap();
    let outputs = run_raw(dir.path(), &["--base-flag", "bogus"]);
    assert!(!outputs.status.success());
    let stderr = String::from_utf8_lossy(&outputs.stderr);
    assert!(
        stderr.contains("basic") && stderr.contains("category"),
        "{stderr}"
    );
    assert!(!dir.path().join("merged.tsv").exists());
}

#[test]
fn category_file_holds_only_new_entries() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let text = std::fs::read_to_string(&paths.category).unwrap();
    assert!(text.starts_with("# lx-build vocab v1\n"), "{text}");
    assert!(
        text.contains("计算机\tji suan ji\t100\t1.000000\t4\n"),
        "{text}"
    );
    assert!(text.contains("文\twen\t100\t1.000000\t5\n"), "{text}");
    assert!(!text.contains("中文"), "{text}");
    assert!(!text.contains("你好"), "{text}");
}

#[test]
fn unresolved_words_go_to_samples_only() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let samples = std::fs::read_to_string(&paths.samples).unwrap();
    assert_eq!(samples, "X\n");
    // 没读音的词不进词表。
    let text = std::fs::read_to_string(&paths.merged).unwrap();
    assert!(!text.lines().any(|line| line.starts_with("X\t")), "{text}");
}

/// 类别词表有一行格式不对就整次失败、不产出任何词表：不允许部分导入（少了整批类别词
/// 比失败更糟，而且没人会发现）。
#[test]
fn malformed_words_abort_without_writing_output() {
    for (bad, line, fields) in [
        ("计算机\tit\n缺列\n", 2, 1),
        ("计算机\tit\n多\t列\t多余\n", 2, 3),
        ("计算机\tit\n\tit\n", 2, 2),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let inputs = write_inputs(dir.path());
        std::fs::write(&inputs.words, bad).unwrap();
        let merged = dir.path().join("merged.tsv");
        let output = lx_build(&[
            "import-lexicon",
            "--vocab",
            inputs.vocab.to_str().unwrap(),
            "--words",
            inputs.words.to_str().unwrap(),
            "--primary",
            inputs.primary.to_str().unwrap(),
            "--phrases",
            inputs.phrases.to_str().unwrap(),
            "--out",
            merged.to_str().unwrap(),
        ]);
        assert!(!output.status.success(), "{bad:?} should fail");
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(stderr.contains(&format!(":{line}:")), "{stderr}");
        assert!(
            stderr.contains(&format!("{fields} tab-separated fields")),
            "{stderr}"
        );
        assert!(!merged.exists(), "no partial import for {bad:?}");
    }
}

#[test]
fn report_has_statistics_and_new_words_only() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let report = std::fs::read_to_string(&paths.report).unwrap();
    for expected in [
        "| input word lines | 5 |",
        "| unique words | 4 |",
        "| present in base dictionary (tagged as category) | 1 |",
        "| added from phrase file | 1 |",
        "| added char-by-char (inferred) | 1 |",
        "| skipped without reading | 1 |",
        "| new entries written | 2 |",
    ] {
        assert!(report.contains(expected), "缺统计 {expected}\n{report}");
    }
    // 新词可以写进报告。
    assert!(report.contains("- 计算机\n"), "{report}");
    assert!(report.contains("- 文\n"), "{report}");
    // 基础词表的词不能进报告（GPL 红线）。
    assert!(!report.contains("你好"), "{report}");
    assert!(!report.contains("中文"), "{report}");
    assert!(!report.contains("zhong wen"), "{report}");
    assert!(!report.contains("900"), "{report}");
}

#[test]
fn output_format_and_priors_are_valid() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let text = std::fs::read_to_string(&paths.merged).unwrap();
    assert!(text.starts_with("# lx-build vocab v1\n"), "{text}");
    for line in text.lines().skip(1) {
        assert_eq!(line.split('\t').count(), 5, "五列：{line}");
        let cols: Vec<&str> = line.split('\t').collect();
        let prior: f32 = cols[3].parse().unwrap();
        assert!((0.0..=1.0).contains(&prior), "先验越界：{line}");
        assert_eq!(
            cols[3].split('.').nth(1).unwrap().len(),
            6,
            "六位小数：{line}"
        );
    }
    // 同一文本的先验之和为 1。
    let mut sums: std::collections::HashMap<String, f32> = std::collections::HashMap::new();
    for (text, _, _, prior, _) in rows(&paths.merged) {
        *sums.entry(text).or_insert(0.0) += prior;
    }
    for (text, sum) in sums {
        assert!((sum - 1.0).abs() < 1e-3, "{text} 先验和 {sum}");
    }
}

#[test]
fn category_flag_survives_vocab_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    // 再读一遍：vocab 解析必须接受 0b100 这一位（否则 read_vocab 报未知 flag 位）。
    let input = dir.path().join("input.txt");
    std::fs::write(&input, "计算机\n").unwrap();
    let keys = dir.path().join("keys.tsv");
    let output = lx_build(&[
        "keys",
        "--vocab",
        paths.merged.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        keys.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    // 写出来的 flags 位还在（4 = FLAG_CATEGORY，5 = FLAG_CATEGORY|FLAG_INFERRED）。
    let flags: Vec<u8> = rows(&paths.merged).iter().map(|row| row.4).collect();
    assert_eq!(flags, vec![0b100, 0, 0b101, 0b100]);
}

#[test]
fn category_flag_survives_packing() {
    let dir = tempfile::tempdir().unwrap();
    let paths = run(dir.path());
    let entries: Vec<ScoredEntry> = rows(&paths.merged)
        .iter()
        .map(|row| ScoredEntry {
            syllables: parse_pinyin(&row.1).unwrap(),
            text: row.0.clone(),
            logp: -1.0,
            flags: row.4,
        })
        .collect();
    let dict = Dictionary::from_scored(entries).unwrap();
    let index = (0..dict.len() as u32)
        .find(|i| dict.text(*i) == Some("计算机"))
        .expect("类别词条目在词库里");
    assert_eq!(dict.flags(index), Some(0b100));
    let index = (0..dict.len() as u32)
        .find(|i| dict.text(*i) == Some("文"))
        .expect("推音类别条目在词库里");
    assert_eq!(dict.flags(index), Some(0b101));
}

#[test]
fn stdout_prints_a_short_summary() {
    let dir = tempfile::tempdir().unwrap();
    let inputs = write_inputs(dir.path());
    let out = dir.path().join("out2.tsv");
    let output = lx_build(&[
        "import-lexicon",
        "--vocab",
        inputs.vocab.to_str().unwrap(),
        "--words",
        inputs.words.to_str().unwrap(),
        "--primary",
        inputs.primary.to_str().unwrap(),
        "--phrases",
        inputs.phrases.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = stdout(&output);
    assert!(text.contains("new 2"), "{text}");
    assert!(text.contains("from phrases"), "{text}");
    // 不给 --out-category 时不写类别层词表。
    assert!(!dir.path().join("category.tsv").exists());
}

#[test]
fn missing_category_flag_is_optional() {
    let dir = tempfile::tempdir().unwrap();
    let inputs = write_inputs(dir.path());
    let out = dir.path().join("out3.tsv");
    let output = lx_build(&[
        "import-lexicon",
        "--vocab",
        inputs.vocab.to_str().unwrap(),
        "--words",
        inputs.words.to_str().unwrap(),
        "--primary",
        inputs.primary.to_str().unwrap(),
        "--phrases",
        inputs.phrases.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(
        text.contains("计算机\tji suan ji\t100\t1.000000\t4\n"),
        "{text}"
    );
}
