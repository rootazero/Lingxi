#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn sample() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/sample/sample.tsv")
}

fn lingxi(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

#[test]
fn query_xiaohe_prints_haode_first() {
    let dict = sample();
    let output = lingxi(&[
        "query",
        "hcde",
        "--scheme",
        "xiaohe",
        "--dict",
        dict.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    let text = stdout(&output);
    assert!(text.starts_with("preedit: hc de\n"), "{text}");
    assert!(text.contains("1. 好的  [4 keys]\n"), "{text}");
    assert!(text.contains("2. 好得  [4 keys]\n"), "{text}");
}

#[test]
fn pack_then_query_lx() {
    let dir = tempfile::tempdir().unwrap();
    let lx = dir.path().join("sample.lx");
    let dict = sample();
    let packed = lingxi(&[
        "pack",
        "--tsv",
        dict.to_str().unwrap(),
        "--out",
        lx.to_str().unwrap(),
    ]);
    assert!(
        packed.status.success(),
        "{}",
        String::from_utf8_lossy(&packed.stderr)
    );
    assert!(stdout(&packed).contains("wrote 44 entries"));
    let output = lingxi(&["query", "nihao", "--dict", lx.to_str().unwrap()]);
    assert!(output.status.success());
    assert!(stdout(&output).contains("1. 你好  [5 keys]\n"));
}

#[test]
fn limit_truncates_and_marks_more() {
    let dict = sample();
    let output = lingxi(&[
        "query",
        "hc",
        "--scheme",
        "xiaohe",
        "--limit",
        "2",
        "--dict",
        dict.to_str().unwrap(),
    ]);
    let text = stdout(&output);
    assert!(text.contains("2. 号  [2 keys]\n...\n"), "{text}");
    assert!(!text.contains("3. "));
}

#[test]
fn unknown_scheme_and_missing_dict_fail() {
    let dict = sample();
    assert!(
        !lingxi(&[
            "query",
            "a",
            "--scheme",
            "nope",
            "--dict",
            dict.to_str().unwrap()
        ])
        .status
        .success()
    );
    assert!(
        !lingxi(&["query", "a", "--dict", "/nonexistent/d.tsv"])
            .status
            .success()
    );
}

#[test]
fn unreadable_keys_report_no_candidates() {
    let dict = sample();
    let output = lingxi(&["query", "iu", "--dict", dict.to_str().unwrap()]);
    assert!(stdout(&output).contains("(no candidates)\n"));
}

#[test]
fn help_succeeds_and_lists_subcommands() {
    let output = lingxi(&["--help"]);
    assert!(output.status.success());
    let text = stdout(&output);
    assert!(text.contains("query"), "{text}");
    assert!(text.contains("pack"), "{text}");
}
