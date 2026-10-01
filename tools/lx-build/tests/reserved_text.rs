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

#[test]
fn rime_reserved_rows_are_counted_before_reading_inference() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("original.dict.yaml");
    let out = dir.path().join("out.tsv");
    let report = dir.path().join("report.md");
    std::fs::write(
        &input,
        "---\nname: original\n...\n<s>\thao\t100\n<s>\n<s>\tinvalid\t100\n云灯\tyun deng\t100\n",
    )
    .unwrap();
    let output = run(&[
        "import-rime",
        "--dict",
        path(&input),
        "--out",
        path(&out),
        "--report",
        path(&report),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let md = std::fs::read_to_string(report).unwrap();
    let table: Vec<Vec<_>> = md
        .lines()
        .filter(|l| l.starts_with('|'))
        .map(|l| l.split('|').map(str::trim).collect())
        .collect();
    let headers = &table[0];
    let reserved = headers
        .iter()
        .position(|&c| c == "reserved_text")
        .expect("reserved_text column");
    assert!(table.iter().all(|r| r.len() == headers.len()));
    for row in &table[2..] {
        assert_eq!(row[reserved], "3");
        for (col, value) in [
            ("rows", "4"),
            ("kept", "1"),
            ("no_code_dropped", "0"),
            ("unmappable", "0"),
            ("duplicates", "0"),
        ] {
            let i = headers.iter().position(|&c| c == col).unwrap();
            assert_eq!(row[i], value, "{col}");
        }
    }
    let vocab = std::fs::read_to_string(out).unwrap();
    assert!(!vocab.contains("<s>"));
    assert!(vocab.contains("云灯\tyun deng"));
}

#[test]
fn seed_reserved_phrases_are_counted_before_length_checks() {
    let dir = tempfile::tempdir().unwrap();
    let chars = dir.path().join("chars.txt");
    let primary = dir.path().join("primary.txt");
    let phrases = dir.path().join("phrases.txt");
    let out = dir.path().join("out.tsv");
    std::fs::write(&chars, "U+4E91: yun\n").unwrap();
    std::fs::write(&primary, "U+4E91: yun\n").unwrap();
    std::fs::write(&phrases, "<s>: hao\n<s>: invalid\n云灯: yun deng\n").unwrap();
    let output = run(&[
        "import-seed",
        "--tghz",
        path(&chars),
        "--primary",
        path(&primary),
        "--phrases",
        path(&phrases),
        "--out",
        path(&out),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = String::from_utf8_lossy(&output.stdout);
    for expected in ["reserved_text: 2", "unmappable: 0", "mismatch: 0"] {
        assert!(text.contains(expected), "{text}");
    }
    assert!(!std::fs::read_to_string(out).unwrap().contains("<s>"));
}
