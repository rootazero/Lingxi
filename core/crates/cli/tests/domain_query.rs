#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;
use std::process::{Command, Output};

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .output()
        .unwrap()
}

fn dictionary(path: &Path, source: &str) {
    dict::Dictionary::parse_tsv(source)
        .unwrap()
        .save(path, 1)
        .unwrap();
}

#[test]
fn query_loads_domain_only_phrase() {
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().join("base.lx");
    let domain = dir.path().join("domain.lx");
    dictionary(&base, "你\tni\t100\n");
    dictionary(&domain, "豪豪\thao hao\t100\n");
    let result = run(&[
        "query",
        "haohao",
        "--dict",
        base.to_str().unwrap(),
        "--domain",
        domain.to_str().unwrap(),
    ]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let text = String::from_utf8(result.stdout).unwrap();
    assert!(text.contains("1. 豪豪  [6 keys]"), "{text}");
}

#[test]
fn eval_and_teaching_share_domain() {
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().join("base.lx");
    let domain = dir.path().join("domain.lx");
    let set = dir.path().join("set.tsv");
    let report = dir.path().join("report.json");
    let learn = dir.path().join("learn");
    dictionary(&base, "你\tni\t100\n");
    dictionary(&domain, "豪豪\thao hao\t100\n");
    std::fs::write(&set, "豪豪\thaohao\thchc\n").unwrap();
    let result = run(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        base.to_str().unwrap(),
        "--domain",
        domain.to_str().unwrap(),
        "--learn",
        learn.to_str().unwrap(),
        "--report-json",
        report.to_str().unwrap(),
        "--tune",
        "whole_word_bonus=0.5",
    ]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let data: serde_json::Value = serde_json::from_slice(&std::fs::read(&report).unwrap()).unwrap();
    assert_eq!(data["engine_config"]["whole_word_bonus"], 0.5);
    assert_eq!(data["domain"], domain.to_str().unwrap());
    assert_eq!(
        data["domain_bytes"],
        std::fs::metadata(&domain).unwrap().len()
    );
    assert_eq!(data["teaching_summary"]["aligned"], 1);
    for pass in data["passes"].as_array().unwrap() {
        assert_eq!(pass["cases"][0]["hypothesis"], "豪豪");
        assert_eq!(pass["cases"][0]["teaching"]["category"], "aligned");
        assert_eq!(
            pass["cases"][0]["teaching"]["segments"][0]["syllables"],
            serde_json::json!(["hao", "hao"])
        );
    }
    let counts = std::fs::read_to_string(learn.join("counts.tsv")).unwrap();
    assert!(
        counts.lines().any(|line| line.starts_with("豪豪\t")),
        "{counts}"
    );
}

#[test]
fn missing_domain_is_error() {
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().join("base.lx");
    dictionary(&base, "你\tni\t100\n");
    let result = run(&[
        "query",
        "ni",
        "--dict",
        base.to_str().unwrap(),
        "--domain",
        dir.path().join("absent.lx").to_str().unwrap(),
    ]);
    assert!(!result.status.success());
    assert!(!String::from_utf8_lossy(&result.stderr).contains("unexpected argument"));
}

#[test]
fn domain_report_alias_is_rejected_before_teaching() {
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().join("base.lx");
    let domain = dir.path().join("domain.lx");
    let set = dir.path().join("set.tsv");
    let learn = dir.path().join("learn");
    dictionary(&base, "你\tni\t100\n");
    dictionary(&domain, "豪豪\thao hao\t100\n");
    std::fs::write(&set, "豪豪\thaohao\thchc\n").unwrap();
    let before = std::fs::read(&domain).unwrap();
    let result = run(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        base.to_str().unwrap(),
        "--domain",
        domain.to_str().unwrap(),
        "--learn",
        learn.to_str().unwrap(),
        "--report-json",
        domain.to_str().unwrap(),
    ]);
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("conflicts"));
    assert_eq!(std::fs::read(domain).unwrap(), before);
    assert!(!learn.exists());
}
