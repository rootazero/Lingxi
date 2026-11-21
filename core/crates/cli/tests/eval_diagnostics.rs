#![allow(clippy::unwrap_used, clippy::expect_used)]
use pinyin::BuiltinDoublePinyin;
use serde_json::Value;
use std::path::Path;
use std::process::{Command, Output};

fn evaluate(dir: &Path, set: &str, report: &Path, extra: &[&str]) -> Output {
    let dict = dir.join("dict.tsv");
    let input = dir.join("set.tsv");
    std::fs::write(
        &dict,
        "星\txing\t100\n醒\txing\t50\n型\txing\t20\n行\txing\t10\n",
    )
    .unwrap();
    std::fs::write(&input, set).unwrap();
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .arg("eval")
        .arg("--dict")
        .arg(dict)
        .arg("--set")
        .arg(input)
        .arg("--report-json")
        .arg(report)
        .arg("--raw-keys")
        .arg("--candidate-diagnostics")
        .args(extra)
        .output()
        .unwrap()
}

fn pass(dir: &Path, set: &str, extra: &[&str]) -> Value {
    let report = dir.join("report.json");
    let output = evaluate(dir, set, &report, extra);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let result: Value = serde_json::from_slice(&std::fs::read(report).unwrap()).unwrap();
    result["passes"][0].clone()
}

#[test]
fn all_candidates_keep_top_one_and_expose_ranks_beyond_page() {
    let dir = tempfile::tempdir().unwrap();
    let result = pass(dir.path(), "行\txing\n", &["--tune", "max_candidates=1"]);
    assert_eq!(result["cases"][0]["hypothesis"], "星");
    assert_eq!(result["cases"][0]["diagnostics"]["target_rank"], 4);
    assert_eq!(result["candidate_diagnostics"]["top_3"]["hits"], 0);
    assert_eq!(result["candidate_diagnostics"]["top_5"]["hits"], 1);
    assert_eq!(result["candidate_diagnostics"]["top_10"]["evaluated"], 1);
}

#[test]
fn aux_selectability_uses_real_frames_on_every_semicolon_layout() {
    let dir = tempfile::tempdir().unwrap();
    let table = dir.path().join("aux.tsv");
    std::fs::write(&table, "星\tns\n醒\tss\n醒\tqn\n").unwrap();
    let id = pinyin::syllable_id("xing").unwrap();
    for layout in BuiltinDoublePinyin::ALL
        .into_iter()
        .filter(|layout| layout.table().uses_semicolon())
    {
        let keys = String::from_utf8(layout.table().encode(id).unwrap().to_vec()).unwrap();
        assert!(keys.contains(';'));
        let set = format!("醒\t{keys}\tq\n醒\t{keys}\tz\n");
        let result = pass(
            dir.path(),
            &set,
            &[
                "--scheme",
                layout.canonical_name(),
                "--aux-table",
                table.to_str().unwrap(),
            ],
        );
        let diagnostics = &result["cases"][0]["diagnostics"];
        assert_eq!(diagnostics["target_rank"], 2);
        assert_eq!(diagnostics["auxiliary"]["status"], "filtered");
        assert_eq!(diagnostics["auxiliary"]["target_rank"], 1);
        assert_eq!(
            result["cases"][1]["diagnostics"]["auxiliary"]["status"],
            "zero_results"
        );
        assert_eq!(
            result["candidate_diagnostics"]["latency"]["auxiliary"]["samples"],
            4
        );
    }
}

#[test]
fn missing_aux_resource_does_not_count_as_a_filter_miss() {
    let dir = tempfile::tempdir().unwrap();
    let result = pass(dir.path(), "醒\txing\ts\n", &[]);
    assert_eq!(
        result["cases"][0]["diagnostics"]["auxiliary"]["status"],
        "missing_resource"
    );
    assert_eq!(result["candidate_diagnostics"]["auxiliary"]["evaluated"], 0);
    assert_eq!(
        result["candidate_diagnostics"]["latency"]["commit"]["samples"],
        0
    );
}

#[cfg(unix)]
#[test]
fn report_cannot_replace_aux_table_via_symlink() {
    let dir = tempfile::tempdir().unwrap();
    let table = dir.path().join("aux.tsv");
    let report = dir.path().join("symlink.json");
    std::fs::write(&table, "醒\tss\n").unwrap();
    std::os::unix::fs::symlink(&table, &report).unwrap();
    let output = evaluate(
        dir.path(),
        "醒\txing\ts\n",
        &report,
        &["--aux-table", table.to_str().unwrap()],
    );
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("report path conflicts"));
    assert_eq!(std::fs::read_to_string(table).unwrap(), "醒\tss\n");
}
