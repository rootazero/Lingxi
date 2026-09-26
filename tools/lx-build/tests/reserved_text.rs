//! 原创输入验证句首保留文本不能混入静态词库。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;
use std::process::{Command, Output};

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(args)
        .output()
        .unwrap()
}

fn path(p: &Path) -> &str {
    p.to_str().unwrap()
}

#[test]
fn import_tsv_reserved_text_keeps_output() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("input.tsv");
    std::fs::write(&input, "好\thao\t100\n<s>\thao\t100\n").unwrap();
    let existing = dir.path().join("out.tsv");
    std::fs::write(&existing, b"sentinel").unwrap();
    let missing = dir.path().join("missing/out.tsv");
    for out in [&existing, &missing] {
        let output = run(&["import-tsv", "--input", path(&input), "--out", path(out)]);
        assert!(!output.status.success());
        assert!(String::from_utf8_lossy(&output.stderr).contains("reserved"));
        assert_eq!(std::fs::read(&existing).unwrap(), b"sentinel");
        assert!(!missing.parent().unwrap().exists());
    }
}

#[test]
fn pack_cannot_bypass_reserved_vocab_check() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = dir.path().join("vocab.tsv");
    std::fs::write(&vocab, "# lx-build vocab v1\n<s>\thao\t100\t1.000000\t0\n").unwrap();
    let counts = dir.path().join("counts");
    std::fs::create_dir(&counts).unwrap();
    std::fs::write(counts.join("unigram.tsv"), "<s>\t10\n").unwrap();
    std::fs::write(counts.join("bigram.tsv"), "<s>\t<s>\t3\n").unwrap();
    let out = dir.path().join("out.lx");
    let report = dir.path().join("report.md");
    let notice = dir.path().join("NOTICE");
    for p in [&out, &report, &notice] {
        std::fs::write(p, b"sentinel").unwrap();
    }
    let output = run(&[
        "pack",
        "--vocab",
        path(&vocab),
        "--counts",
        path(&counts),
        "--out",
        path(&out),
        "--report",
        path(&report),
        "--notice",
        path(&notice),
        "--name",
        "original-test",
        "--license",
        "MIT",
    ]);
    assert!(!output.status.success());
    let error = String::from_utf8_lossy(&output.stderr);
    assert!(
        error.contains("vocab.tsv:2:") && error.contains("reserved"),
        "{error}"
    );
    for p in [&out, &report, &notice] {
        assert_eq!(std::fs::read(p).unwrap(), b"sentinel");
    }
}
