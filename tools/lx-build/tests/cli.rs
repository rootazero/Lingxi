#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn lx_build(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

#[test]
fn import_tsv_writes_vocab_with_priors() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let sample = root().join("assets/sample/sample.tsv");
    let output = lx_build(&[
        "import-tsv",
        "--input",
        sample.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        stdout(&output).contains("44 entries"),
        "{}",
        stdout(&output)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("好的\thao de\t9000\t1.000000\t0\n"), "{text}");
}

#[test]
fn import_tsv_rejects_bad_input() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("bad.tsv");
    std::fs::write(&input, "你\tzzz\n").unwrap();
    let output = lx_build(&[
        "import-tsv",
        "--input",
        input.to_str().unwrap(),
        "--out",
        dir.path().join("v.tsv").to_str().unwrap(),
    ]);
    assert!(!output.status.success());
}
