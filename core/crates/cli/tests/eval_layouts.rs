#![allow(clippy::unwrap_used, clippy::expect_used)]
use pinyin::BuiltinDoublePinyin;
use serde_json::Value;
use std::path::Path;
use std::process::{Command, Output};

fn eval(dir: &Path, set: &str, extra: &[&str]) -> Output {
    let dict = dir.join("dict.tsv");
    let input = dir.join("set.tsv");
    std::fs::write(&dict, "星\txing\t100\n").unwrap();
    std::fs::write(&input, set).unwrap();
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .arg("eval")
        .arg("--dict")
        .arg(dict)
        .arg("--set")
        .arg(input)
        .arg("--report-json")
        .arg(dir.join("out.json"))
        .args(extra)
        .output()
        .unwrap()
}

fn row(dir: &Path, output: Output) -> Value {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let report: Value =
        serde_json::from_slice(&std::fs::read(dir.join("out.json")).unwrap()).unwrap();
    assert_eq!(report["schema_version"], 1);
    report["passes"][0]["cases"][0].clone()
}

#[test]
fn report_records_the_digest_of_the_consumed_set_bytes() {
    use sha2::{Digest, Sha256};

    let dir = tempfile::tempdir().unwrap();
    let input = "# comment\r\n星\txing\txk\r\n";
    let output = eval(dir.path(), input, &[]);
    row(dir.path(), output);
    std::fs::write(dir.path().join("set.tsv"), "醒\txing\txk\n").unwrap();

    let report: Value =
        serde_json::from_slice(&std::fs::read(dir.path().join("out.json")).unwrap()).unwrap();
    assert_eq!(report["set_sha256"], format!("{:x}", Sha256::digest(input)));
}

#[test]
fn canonical_readings_replay_every_builtin_layout() {
    let dir = tempfile::tempdir().unwrap();
    let readings = dir.path().join("readings.json");
    std::fs::write(&readings, r#"{"schema_version":1,"rows":[{"data_row":1,"sentence":"星","syllables":["xing"],"canonical_quanpin":"xing","canonical_xiaohe":"xk","tags":[],"source":"manual"}]}"#).unwrap();
    let id = pinyin::syllable_id("xing").unwrap();
    let layouts = std::iter::once(("quanpin", "xing".to_owned())).chain(
        BuiltinDoublePinyin::ALL.into_iter().map(|layout| {
            let keys = layout.table().encode(id).unwrap();
            (
                layout.canonical_name(),
                String::from_utf8(keys.to_vec()).unwrap(),
            )
        }),
    );
    for (name, keys) in layouts {
        let output = eval(
            dir.path(),
            "# comment\n\n星\txjng\txl\t2\n",
            &[
                "--canonical-keys",
                "--readings",
                readings.to_str().unwrap(),
                "--scheme",
                name,
            ],
        );
        let result = row(dir.path(), output);
        assert_eq!(result["typed_keys"], keys, "{name}");
        assert_eq!(result["hypothesis"], "星", "{name}");
        assert_eq!(result["physical_line"], 3);
        assert_eq!(result["data_row"], 1);
    }
}

#[test]
fn unrepresentable_layout_preserves_row() {
    let dir = tempfile::tempdir().unwrap();
    let readings = dir.path().join("readings.json");
    std::fs::write(&readings, r#"{"schema_version":1,"rows":[{"data_row":1,"sentence":"咯","syllables":["lo"],"canonical_quanpin":"lo","canonical_xiaohe":"lo","tags":[],"source":"manual"}]}"#).unwrap();
    let result = row(
        dir.path(),
        eval(
            dir.path(),
            "# comment\n\n咯\tlo\tlo\n",
            &[
                "--canonical-keys",
                "--readings",
                readings.to_str().unwrap(),
                "--scheme",
                "xiaohe",
            ],
        ),
    );
    assert_eq!(result["physical_line"], 3);
    assert_eq!(result["data_row"], 1);
    assert_eq!(result["reference"], "咯");
    assert_eq!(result["canonical_keys"]["quanpin"], "lo");
    assert_eq!(result["status"], "skipped");
    assert_eq!(result["reason"], "unrepresentable_layout");
    assert_eq!(result["typed_keys"], "");
    assert!(result["exact"].is_null());
}

#[test]
fn raw_microsoft_semicolon_is_a_pinyin_key() {
    let dir = tempfile::tempdir().unwrap();
    let result = row(
        dir.path(),
        eval(
            dir.path(),
            "星\tx;\n",
            &["--raw-keys", "--scheme", "microsoft"],
        ),
    );
    assert_eq!(result["typed_keys"], "x;");
    assert_eq!(result["hypothesis"], "星");
}

#[test]
fn legacy_input_and_layout_scope_are_preserved() {
    let dir = tempfile::tempdir().unwrap();
    let result = row(
        dir.path(),
        eval(dir.path(), "星\txing\txk\n", &["--scheme", "xiaohe"]),
    );
    assert_eq!(result["typed_keys"], "xk");
    assert_eq!(result["hypothesis"], "星");
    for scheme in ["ninekey", "unknown"] {
        assert!(
            !eval(
                dir.path(),
                "星\txing\n",
                &["--scheme", scheme, "--raw-keys"]
            )
            .status
            .success()
        );
    }
    let learner = dir.path().join("learner");
    assert!(
        !eval(
            dir.path(),
            "星\txing\n",
            &["--raw-keys", "--learn", learner.to_str().unwrap()]
        )
        .status
        .success()
    );
    assert!(!learner.exists());
}
