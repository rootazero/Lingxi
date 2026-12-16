//! `count --bigram-corpus`: extra corpora sharpen word transitions without moving unigram rows.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;
use std::process::Command;

const VOCAB: &str = "# lx-build vocab v1
不\tbu\t1000\t1.0\t0
付\tfu\t800\t1.0\t0
服\tfu\t800\t1.0\t0
费\tfei\t800\t1.0\t0
不付\tbu fu\t1000\t1.0\t0
不服\tbu fu\t1000\t1.0\t0
";

fn count(dir: &Path, out: &str, extra: &[&str]) -> (String, String) {
    let mut command = Command::new(env!("CARGO_BIN_EXE_lx-build"));
    command
        .arg("count")
        .arg("--vocab")
        .arg(dir.join("vocab.tsv"))
        .arg("--corpus")
        .arg(dir.join("main.txt"))
        .arg("--min-bigram")
        .arg("1")
        .arg("--out")
        .arg(dir.join(out));
    for flag in extra {
        command.arg(flag);
    }
    let output = command.output().expect("run lx-build count");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let read = |name: &str| std::fs::read_to_string(dir.join(out).join(name)).unwrap();
    (read("unigram.tsv"), read("bigram.tsv"))
}

#[test]
fn bigram_corpus_adds_transitions_but_keeps_unigrams_from_main_corpora() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("vocab.tsv"), VOCAB).unwrap();
    std::fs::write(dir.path().join("main.txt"), "不服\n不服\n不付\n").unwrap();
    std::fs::write(dir.path().join("web.txt"), "不付费\n不付费\n不付费\n").unwrap();

    let (plain_unigram, plain_bigram) = count(dir.path(), "plain", &[]);
    let web = dir.path().join("web.txt");
    let (unigram, bigram) = count(
        dir.path(),
        "hybrid",
        &["--bigram-corpus", web.to_str().unwrap()],
    );

    assert_eq!(
        unigram, plain_unigram,
        "unigram rows must ignore --bigram-corpus"
    );
    assert!(!plain_bigram.contains("不付\t费"));
    assert!(
        bigram.lines().any(|line| line.starts_with("不付\t费\t3")),
        "web transitions must be counted:\n{bigram}"
    );
}
