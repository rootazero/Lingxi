#![allow(clippy::unwrap_used, clippy::expect_used)]
use serde_json::Value;
use std::path::Path;
use std::process::Command;

fn evaluate(dir: &Path, set: &str, extra: &[&str]) -> Value {
    let dict = dir.join("dict.tsv");
    let input = dir.join("set.tsv");
    let json = dir.join("report.json");
    let markdown = dir.join("report.md");
    std::fs::write(&dict, "好的\thao de\t100\n").unwrap();
    std::fs::write(&input, set).unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "eval",
            "--dict",
            dict.to_str().unwrap(),
            "--set",
            input.to_str().unwrap(),
            "--report-json",
            json.to_str().unwrap(),
            "--report",
            markdown.to_str().unwrap(),
        ])
        .args(extra)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    serde_json::from_str(&std::fs::read_to_string(json).unwrap()).unwrap()
}

#[test]
fn json_matches_markdown_integer_totals_and_all_errors() {
    let dir = tempfile::tempdir().unwrap();
    let result = evaluate(dir.path(), &"好啊\thaode\thcde\n".repeat(25), &[]);
    let pass = &result["passes"][0];
    assert_eq!(result["schema_version"], 1);
    assert_eq!(pass["cases"].as_array().unwrap().len(), 25);
    assert_eq!(pass["totals"]["matched"], 25);
    assert_eq!(pass["totals"]["ref_chars"], 50);
    assert_eq!(pass["totals"]["exact"], 0);
    let md = std::fs::read_to_string(dir.path().join("report.md")).unwrap();
    assert!(md.contains("50.00% (25/50)"), "{md}");
    assert_eq!(pass["cases"][24]["hypothesis"], "好的");
    assert!(pass["cases"][0]["teaching"].is_null());
}

#[test]
fn json_keeps_both_learning_passes_and_teaching_details() {
    let dir = tempfile::tempdir().unwrap();
    let learn = dir.path().join("learn");
    let config = dir.path().join("config.json");
    std::fs::write(
        &config,
        r#"{"schema_version":1,"personal_k":512,"personal_mu_cap":0.2}"#,
    )
    .unwrap();
    let result = evaluate(
        dir.path(),
        "好的\thaode\thcde\n",
        &[
            "--learn",
            learn.to_str().unwrap(),
            "--learner-config",
            config.to_str().unwrap(),
        ],
    );
    assert_eq!(result["passes"].as_array().unwrap().len(), 2);
    assert_eq!(result["passes"][0]["kind"], "cold");
    assert_eq!(result["passes"][1]["kind"], "learned");
    assert_eq!(result["learner_config"]["personal_k"].as_f64(), Some(512.0));
    assert_eq!(result["teaching_summary"]["aligned"], 1);
    assert_eq!(
        result["passes"][1]["cases"][0]["teaching"]["category"],
        "aligned"
    );
    assert_eq!(
        result["passes"][1]["cases"][0]["teaching"]["segments"][0]["syllables"],
        serde_json::json!(["hao", "de"])
    );
}

#[test]
fn comments_do_not_change_data_row_identity() {
    let dir = tempfile::tempdir().unwrap();
    let plain = evaluate(dir.path(), "好的\thaode\thcde\n", &[]);
    let comments = evaluate(
        dir.path(),
        "# comment\n\n  # another\n好的\thaode\thcde\n",
        &[],
    );
    assert_eq!(plain["passes"][0]["cases"][0]["data_row"], 1);
    assert_eq!(comments["passes"][0]["cases"][0]["data_row"], 1);
    assert_eq!(comments["passes"][0]["cases"][0]["physical_line"], 4);
    assert_eq!(
        plain["passes"][0]["totals"]["matched"],
        comments["passes"][0]["totals"]["matched"]
    );
}

#[test]
fn empty_or_all_skipped_reports_have_null_rates() {
    let dir = tempfile::tempdir().unwrap();
    let empty = evaluate(dir.path(), "# empty\n", &[]);
    assert!(empty["passes"][0]["totals"]["char_accuracy"].is_null());
    let input = format!("好的\t{}\thcde\n", "a".repeat(49));
    let skipped = evaluate(dir.path(), &input, &[]);
    assert_eq!(skipped["passes"][0]["totals"]["skipped"], 1);
    assert!(skipped["passes"][0]["totals"]["char_accuracy"].is_null());
    assert_eq!(skipped["passes"][0]["cases"][0]["reason"], "max_keys");
    assert_eq!(skipped["passes"][0]["cases"][0]["ref_chars"], 2);
    assert!(skipped["passes"][0]["cases"][0]["matched"].is_null());
    let diagnostic = evaluate(dir.path(), &input, &["--tune", "max_keys=96"]);
    assert_eq!(diagnostic["passes"][0]["totals"]["evaluated"], 1);
}

#[test]
fn report_paths_cannot_overwrite_inputs_or_learning_tables() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("set.tsv");
    let dict = dir.path().join("dict.tsv");
    std::fs::write(&input, "好的\thaode\thcde\n").unwrap();
    std::fs::write(&dict, "好的\thao de\t100\n").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "eval",
            "--dict",
            dict.to_str().unwrap(),
            "--set",
            input.to_str().unwrap(),
            "--report-json",
            input.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert_eq!(
        std::fs::read_to_string(&input).unwrap(),
        "好的\thaode\thcde\n"
    );
    let learner = dir.path().join("learn");
    let target = learner.join("words.tsv");
    let output = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "eval",
            "--dict",
            dict.to_str().unwrap(),
            "--set",
            input.to_str().unwrap(),
            "--learn",
            learner.to_str().unwrap(),
            "--report-json",
            target.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(!learner.exists());
}

#[test]
fn markdown_hard_link_report_preserves_input_bytes() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("set.tsv");
    let output = dir.path().join("report.md");
    let dict = dir.path().join("dict.tsv");
    let original = "好的\thaode\thcde\n";
    std::fs::write(&input, original).unwrap();
    std::fs::write(&dict, "好的\thao de\t100\n").unwrap();
    std::fs::hard_link(&input, &output).unwrap();
    let result = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "eval",
            "--dict",
            dict.to_str().unwrap(),
            "--set",
            input.to_str().unwrap(),
            "--report",
            output.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(std::fs::read_to_string(&input).unwrap(), original);
    assert!(std::fs::read_to_string(&output).unwrap().starts_with('#'));
}
