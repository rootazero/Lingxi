#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn sample() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/sample/sample.tsv")
}

fn sample_lm(dir: &std::path::Path) -> String {
    lingxi_engine::testkit::write_sample_lx(dir)
        .to_str()
        .unwrap()
        .to_string()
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
fn query_reads_packed_lx() {
    let dir = tempfile::tempdir().unwrap();
    let lx = dir.path().join("sample.lx");
    let src = std::fs::read_to_string(sample()).unwrap();
    lingxi_dict::Dictionary::parse_tsv(&src)
        .unwrap()
        .save(&lx, 1)
        .unwrap();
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
fn unreadable_keys_offer_raw_candidate() {
    let dict = sample();
    let output = lingxi(&["query", "iu", "--dict", dict.to_str().unwrap()]);
    assert!(stdout(&output).contains("1. iu  [2 keys]\n"));
}

#[test]
fn query_explain_prints_breakdown_and_losers() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let output = lingxi(&[
        "query",
        "woxian",
        "--dict",
        &lx,
        "--explain",
        "--limit",
        "2",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = stdout(&output);
    assert!(text.contains("1. 我线  [6 keys]\n"), "{text}");
    assert!(text.contains("explain:\n"), "{text}");
    assert!(text.contains("  我  [0..2]  unigram "), "{text}");
    assert!(text.contains("  线  [2..6]  unigram "), "{text}");
    assert!(text.contains("losers:\n"), "{text}");
    assert!(text.contains("  我先  "), "{text}");
}

#[test]
fn query_tune_changes_behaviour_and_rejects_bad_values() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    // max_keys=2 让 xian 四键被丢弃：preedit 只剩 wo，证明 --tune 生效
    let output = lingxi(&[
        "query",
        "woxian",
        "--dict",
        &lx,
        "--tune",
        "max_keys=2",
        "--limit",
        "1",
    ]);
    assert!(output.status.success());
    assert!(
        stdout(&output).starts_with("preedit: wo\n"),
        "{}",
        stdout(&output)
    );
    let bad = lingxi(&["query", "wo", "--dict", &lx, "--tune", "beam_width=0"]);
    assert!(!bad.status.success());
    assert!(String::from_utf8_lossy(&bad.stderr).contains("bad value"));
    let unknown = lingxi(&["query", "wo", "--dict", &lx, "--tune", "nope=1"]);
    assert!(!unknown.status.success());
    assert!(String::from_utf8_lossy(&unknown.stderr).contains("valid names"));
    let malformed = lingxi(&["query", "wo", "--dict", &lx, "--tune", "beam_width"]);
    assert!(!malformed.status.success());
    assert!(String::from_utf8_lossy(&malformed.stderr).contains("name=value"));
}

#[test]
fn help_succeeds_and_lists_subcommands() {
    let output = lingxi(&["--help"]);
    assert!(output.status.success());
    let text = stdout(&output);
    assert!(text.contains("query"), "{text}");
    assert!(!text.contains("pack"), "{text}");
}
