//! 参数矩阵打包冒烟测试：验证合成小词表可打包且目标词条全部保留。
//! 不测量输入法候选排名、真实语料准确率或最优参数。
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

const HIGH_FREQ_WORDS: &[&str] = &[
    "的", "一", "是", "在", "不", "了", "有", "和", "人", "这", "中", "大", "为", "上", "个", "国",
    "我", "以", "要", "他", "时", "来", "用", "们", "生", "到", "作", "地", "于", "出", "就", "分",
    "对", "成", "会", "可", "主", "发", "年", "动",
];
const KAPPAS: &[f32] = &[0.8, 1.0, 1.2, 1.5];
const AMBIGUOUS_MIN_COUNTS: &[u64] = &[5, 10, 20];

#[derive(Debug)]
struct ParamSet {
    kappa: f32,
    ambiguous_min_count: u64,
}

struct PackSmokeResult {
    path: PathBuf,
    retained_words: usize,
    build_time_ms: u128,
    file_size_bytes: u64,
}

fn build_high_freq_corpus(dir: &Path) -> String {
    let mut corpus = String::new();
    for word in HIGH_FREQ_WORDS {
        for _ in 0..50 {
            corpus.push_str(word);
            corpus.push('\n');
        }
    }
    let path = dir.join("high_freq_corpus.txt");
    fs::write(&path, corpus).unwrap();
    path.to_str().unwrap().to_string()
}

fn build_test_vocab(dir: &Path) -> String {
    let mut lines = vec!["# lx-build vocab v1".to_string()];
    for word in HIGH_FREQ_WORDS {
        // 合成读音仅用于打包；不是可用于拼音候选准确率评测的真实读音。
        let pinyin = match *word {
            "中" => "zhong",
            "地" => "di",
            _ => "a",
        };
        lines.push(format!("{word}\t{pinyin}\t100\t1.000000\t0"));
    }
    for i in 0..20 {
        // flags=0：这些干扰项不覆盖 FLAG_AMBIGUOUS 过滤分支。
        lines.push(format!("ganrao{i}\ta\t100\t1.000000\t0"));
    }
    let input = dir.join("test_vocab.tsv");
    fs::write(&input, lines.join("\n")).unwrap();
    let vocab = dir.join("vocab.tsv");
    let output = lx_build(&[
        "import-tsv",
        "--input",
        input.to_str().unwrap(),
        "--out",
        vocab.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    vocab.to_str().unwrap().to_string()
}

fn build_counts(dir: &Path, vocab: &str, corpus: &str) -> String {
    let counts = dir.join("counts");
    let output = lx_build(&[
        "count",
        "--vocab",
        vocab,
        "--corpus",
        corpus,
        "--out",
        counts.to_str().unwrap(),
        "--min-bigram",
        "1",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    counts.to_str().unwrap().to_string()
}

/// 遍历整个打包词库，不把词条存储顺序当作候选排名。
fn analyze_pack_result(lx_path: &Path, expected_words: &[&str]) -> usize {
    let container = Arc::new(format::Container::open(lx_path).expect("open packed dictionary"));
    let dict = dict::Dictionary::from_container(container).expect("read packed dictionary");
    let retained: HashSet<String> = dict.entries().map(|entry| entry.text.to_string()).collect();
    expected_words
        .iter()
        .filter(|word| retained.contains(**word))
        .count()
}

fn run_single_smoke(dir: &Path, vocab: &str, counts: &str, params: &ParamSet) -> PackSmokeResult {
    let path = dir.join(format!(
        "smoke_k{}_a{}.lx",
        (params.kappa * 100.0) as u32,
        params.ambiguous_min_count
    ));
    let start = Instant::now();
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab,
        "--counts",
        counts,
        "--out",
        path.to_str().unwrap(),
        "--name",
        "parameter-smoke",
        "--license",
        "MIT",
        "--kappa",
        &params.kappa.to_string(),
        "--ambiguous-min-count",
        &params.ambiguous_min_count.to_string(),
    ]);
    let build_time_ms = start.elapsed().as_millis();
    assert!(
        output.status.success(),
        "{params:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    PackSmokeResult {
        retained_words: analyze_pack_result(&path, HIGH_FREQ_WORDS),
        file_size_bytes: fs::metadata(&path).unwrap().len(),
        path,
        build_time_ms,
    }
}

#[test]
#[ignore = "manual synthetic parameter matrix; not a ranking or performance benchmark"]
fn parameter_matrix_pack_smoke() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = build_test_vocab(dir.path());
    let corpus = build_high_freq_corpus(dir.path());
    let counts = build_counts(dir.path(), &vocab, &corpus);

    println!("Synthetic retention only; no ranking, best-parameter or percentile claim.");
    println!("kappa | ambiguous_min_count | retained | pack process (ms) | bytes");
    for &kappa in KAPPAS {
        for &ambiguous_min_count in AMBIGUOUS_MIN_COUNTS {
            let params = ParamSet {
                kappa,
                ambiguous_min_count,
            };
            let result = run_single_smoke(dir.path(), &vocab, &counts, &params);
            assert_eq!(result.retained_words, HIGH_FREQ_WORDS.len(), "{params:?}");
            println!(
                "{kappa:.2} | {ambiguous_min_count} | {}/{} | {} | {}",
                result.retained_words,
                HIGH_FREQ_WORDS.len(),
                result.build_time_ms,
                result.file_size_bytes
            );
        }
    }
}

#[test]
fn coverage_includes_entries_after_the_first_hundred() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = build_test_vocab(dir.path());
    let mut contents = fs::read_to_string(&vocab).unwrap();
    for i in 0..120 {
        contents.push_str(&format!("\nfixture{i:03}\ta\t100\t1.000000\t0"));
    }
    fs::write(&vocab, contents).unwrap();
    let corpus = build_high_freq_corpus(dir.path());
    let counts = build_counts(dir.path(), &vocab, &corpus);
    let params = ParamSet {
        kappa: 1.0,
        ambiguous_min_count: 10,
    };
    let result = run_single_smoke(dir.path(), &vocab, &counts, &params);
    let container = Arc::new(format::Container::open(&result.path).unwrap());
    let dict = dict::Dictionary::from_container(container).unwrap();
    assert_eq!(dict.entries().count(), 180);
    let last_word = dict.entries().last().unwrap().text.to_string();
    assert_eq!(analyze_pack_result(&result.path, &[&last_word]), 1);
    assert_eq!(analyze_pack_result(&result.path, &["not-in-fixture"]), 0);
}

#[test]
#[should_panic(expected = "open packed dictionary")]
fn coverage_rejects_invalid_dictionary() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("invalid.lx");
    fs::write(&path, b"not an lx dictionary").unwrap();
    analyze_pack_result(&path, &["的"]);
}
