#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;
use std::path::Path;
use std::process::Output;

const ANNOTATION: &str = r#"{"schema_version":1,"rows":[{"data_row":1,"sentence":"长大了","syllables":["chang","da","le"],"canonical_quanpin":"changdale","canonical_xiaohe":"ihdale","tags":[],"source":"manual"}]}"#;

fn annotated(dir: &Path, annotation: &str, extra: &[&str]) -> Output {
    let vocab = tiny_vocab(dir);
    let input = dir.join("input.tsv");
    let readings = dir.join("readings.json");
    std::fs::write(&input, "# 注释\n\n长大了\tchangdale\tihdale\n").unwrap();
    std::fs::write(&readings, annotation).unwrap();
    let out = dir.join("out.tsv");
    let record = dir.join("record.json");
    let mut args = vec![
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--readings",
        readings.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--generation-record",
        record.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    lx_build(&args)
}

#[test]
fn annotated_keys_preserve_low_prior_reading() {
    let dir = tempfile::tempdir().unwrap();
    let result = annotated(dir.path(), ANNOTATION, &[]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(
        std::fs::read_to_string(dir.path().join("out.tsv")).unwrap(),
        "长大了\tchangdale\tihdale\n"
    );
}

#[test]
fn invalid_annotation_never_replaces_output() {
    for invalid in [
        ANNOTATION.replace(r#""schema_version":1"#, r#""schema_version":2"#),
        ANNOTATION.replace(r#""data_row":1"#, r#""data_row":2"#),
        ANNOTATION.replace(r#""sentence":"长大了""#, r#""sentence":"长大啦""#),
        ANNOTATION.replace(r#""chang","da","le""#, r#""invalid","da","le""#),
        ANNOTATION.replace("changdale", "zhangdale"),
        ANNOTATION.replace("ihdale", "vhdale"),
        ANNOTATION.replace(
            r#""source":"manual""#,
            r#""source":"manual","unknown":true"#,
        ),
        ANNOTATION.replace(
            r#""schema_version":1"#,
            r#""schema_version":1,"schema_version":1"#,
        ),
        r#"{"schema_version":1,"rows":[]}"#.into(),
    ] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("out.tsv"), "sentinel").unwrap();
        let result = annotated(dir.path(), &invalid, &[]);
        assert!(!result.status.success(), "{invalid}");
        assert_eq!(
            std::fs::read_to_string(dir.path().join("out.tsv")).unwrap(),
            "sentinel"
        );
        assert!(!dir.path().join("record.json").exists());
    }
    let row = ANNOTATION
        .split("\"rows\":[")
        .nth(1)
        .unwrap()
        .strip_suffix("]}")
        .unwrap();
    let duplicate = format!(r#"{{"schema_version":1,"rows":[{row},{row}]}}"#);
    let dir = tempfile::tempdir().unwrap();
    assert!(!annotated(dir.path(), &duplicate, &[]).status.success());
}

#[test]
fn neighbor_xiaohe_changes_only_its_encoded_column() {
    let dir = tempfile::tempdir().unwrap();
    let extra = [
        "--perturb",
        "neighbor",
        "--neighbor-scheme",
        "xiaohe",
        "--seed",
        "20260930",
    ];
    let first = annotated(dir.path(), ANNOTATION, &extra);
    assert!(
        first.status.success(),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let text = std::fs::read_to_string(dir.path().join("out.tsv")).unwrap();
    let first_record = std::fs::read(dir.path().join("record.json")).unwrap();
    let columns: Vec<&str> = text.trim_end().split('\t').collect();
    assert_eq!(columns[1], "changdale");
    let offset: usize = columns[3].parse().unwrap();
    let canonical = b"ihdale";
    let changes: Vec<usize> = columns[2]
        .bytes()
        .zip(canonical)
        .enumerate()
        .filter_map(|(i, (a, b))| (a != *b).then_some(i))
        .collect();
    assert_eq!(changes, [offset]);
    assert!(
        lingxi_pinyin::keyboard::neighbors(canonical[offset])
            .contains(&columns[2].as_bytes()[offset])
    );
    assert!(annotated(dir.path(), ANNOTATION, &extra).status.success());
    assert_eq!(
        std::fs::read(dir.path().join("out.tsv")).unwrap(),
        text.as_bytes()
    );
    assert_eq!(
        std::fs::read(dir.path().join("record.json")).unwrap(),
        first_record
    );
}

#[test]
fn fuzzy_without_matching_rule_records_unchanged() {
    let dir = tempfile::tempdir().unwrap();
    let result = annotated(dir.path(), ANNOTATION, &["--perturb", "fuzzy=in_ing"]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let record = std::fs::read_to_string(dir.path().join("record.json")).unwrap();
    assert!(record.contains("\"changed\": false"), "{record}");
    assert_eq!(
        std::fs::read_to_string(dir.path().join("out.tsv")).unwrap(),
        "长大了\tchangdale\tihdale\t\n"
    );
}

#[test]
fn output_cannot_overwrite_reading_input() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let input = dir.path().join("input.tsv");
    std::fs::write(&input, "长大了\n").unwrap();
    let result = lx_build(&[
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        input.to_str().unwrap(),
    ]);
    assert!(!result.status.success());
    assert_eq!(std::fs::read_to_string(input).unwrap(), "长大了\n");
}
