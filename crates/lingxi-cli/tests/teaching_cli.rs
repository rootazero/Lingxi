#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;
use std::process::{Command, Output};

fn execute(dir: &Path, scheme: &str, keys: &str, extras: &[&str]) -> Output {
    let dict = dir.join("dict.tsv");
    let set = dir.join("set.tsv");
    let learner = dir.join("learner");
    std::fs::write(&dict, "行\txing\t4000\n行\thang\t800\n的\tde\t1000\n").unwrap();
    let columns = if scheme == "quanpin" {
        format!("行的\t{keys}\thhde\n")
    } else {
        format!("行的\thangde\t{keys}\n")
    };
    std::fs::write(&set, columns).unwrap();
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "eval",
            "--set",
            set.to_str().unwrap(),
            "--dict",
            dict.to_str().unwrap(),
            "--scheme",
            scheme,
            "--learn",
            learner.to_str().unwrap(),
        ])
        .args(extras)
        .output()
        .unwrap()
}

#[test]
fn input_reading_beats_unigram_for_both_schemes() {
    for (scheme, keys) in [
        ("quanpin", "hangde"),
        ("xiaohe", "hhde"),
        ("quanpin", "hang'de"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let output = execute(dir.path(), scheme, keys, &[]);
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let words = std::fs::read_to_string(dir.path().join("learner/words.tsv")).unwrap();
        assert!(
            words
                .lines()
                .any(|line| line.starts_with("hang de\t行的\t")),
            "{words}"
        );
        assert!(!words.contains("xing de"), "{words}");
    }
}

#[test]
fn annotations_teach_canonical_reading_for_typed_keys() {
    let dir = tempfile::tempdir().unwrap();
    let readings = dir.path().join("readings.json");
    std::fs::write(&readings, r#"{"schema_version":1,"rows":[{"data_row":1,"sentence":"行的","syllables":["hang","de"],"canonical_quanpin":"hangde","canonical_xiaohe":"hhde","tags":["correction"],"source":"manual"}]}"#).unwrap();
    let output = execute(
        dir.path(),
        "quanpin",
        "xingde",
        &["--readings", readings.to_str().unwrap()],
    );
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let words = std::fs::read_to_string(dir.path().join("learner/words.tsv")).unwrap();
    assert!(words.contains("hang de\t行的\t"), "{words}");
}

#[test]
fn learner_config_rejects_bad_fields_before_creating_learning_directory() {
    for config in [
        r#"{"schema_version":1,"personal_k":0}"#,
        r#"{"schema_version":1,"personal_mu_cap":1.1}"#,
        r#"{"schema_version":1,"personal_k":NaN}"#,
        r#"{"schema_version":1,"personal_k":8,"personal_k":9}"#,
        r#"{"schema_version":1,"max_counts":10}"#,
        r#"{"schema_version":2}"#,
    ] {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.json");
        std::fs::write(&path, config).unwrap();
        let output = execute(
            dir.path(),
            "quanpin",
            "hangde",
            &["--learner-config", path.to_str().unwrap()],
        );
        assert!(!output.status.success(), "{config}");
        assert!(!dir.path().join("learner").exists());
    }
}

#[test]
fn learner_config_is_used_in_teach_and_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let config = dir.path().join("config.json");
    std::fs::write(
        &config,
        r#"{"schema_version":1,"personal_k":512,"personal_mu_cap":0}"#,
    )
    .unwrap();
    let output = execute(
        dir.path(),
        "quanpin",
        "hangde",
        &["--learner-config", config.to_str().unwrap()],
    );
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(String::from_utf8_lossy(&output.stdout).contains("second"));
    // 教学仍会产表；μ=0 只影响挂载后的评分，不能跳过教学。
    let counts = std::fs::read_to_string(dir.path().join("learner/counts.tsv")).unwrap();
    assert!(counts.contains("行\t"), "{counts}");
}

#[test]
fn learner_config_mu_zero_disables_personal_ranking_on_mount() {
    let dir = tempfile::tempdir().unwrap();
    let dict = lingxi_engine::testkit::write_sample_lx(dir.path());
    let learner = dir.path().join("learner");
    lingxi_learning::testkit::write_sample_tables(&learner);
    let set = dir.path().join("set.tsv");
    std::fs::write(&set, "你好得\tnihaode\tnihcde\n").unwrap();
    let config = dir.path().join("config.json");
    std::fs::write(&config, r#"{"schema_version":1,"personal_mu_cap":0}"#).unwrap();
    let args = [
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        dict.to_str().unwrap(),
        "--learner",
        learner.to_str().unwrap(),
    ];
    let default = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .output()
        .unwrap();
    let zero = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .args(["--learner-config", config.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(default.status.success() && zero.status.success());
    assert!(String::from_utf8_lossy(&default.stdout).contains("top1 100.00% (1/1)"));
    assert!(String::from_utf8_lossy(&zero.stdout).contains("top1 0.00% (0/1)"));
}

#[test]
fn wrong_annotation_fails_before_teaching() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("readings.json");
    std::fs::write(&path, r#"{"schema_version":1,"rows":[{"data_row":1,"sentence":"错位","syllables":["hang","de"],"canonical_quanpin":"hangde","canonical_xiaohe":"hhde","tags":[],"source":"manual"}]}"#).unwrap();
    let result = execute(
        dir.path(),
        "quanpin",
        "hangde",
        &["--readings", path.to_str().unwrap()],
    );
    assert!(!result.status.success());
    assert!(!dir.path().join("learner").exists());
}
