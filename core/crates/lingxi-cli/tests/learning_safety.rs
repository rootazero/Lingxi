//! 挂载诊断必须解释未保存状态，不泄露学习表正文。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::{collections::BTreeMap, ffi::OsString, path::Path, process::Command};

fn snapshot(dir: &Path) -> BTreeMap<OsString, Vec<u8>> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            assert!(e.file_type().unwrap().is_file());
            (e.file_name(), std::fs::read(e.path()).unwrap())
        })
        .collect()
}

fn evaluate(root: &Path, learn: &Path, mode: &str) -> String {
    let dict = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../assets/sample/sample.tsv");
    let set = root.join("set.tsv");
    let report = root.join("report.md");
    std::fs::write(&set, "你好\tnihao\tnihc\n").unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .arg("eval")
        .arg("--set")
        .arg(&set)
        .arg("--dict")
        .arg(dict)
        .arg("--learner")
        .arg(learn)
        .args(["--learning", mode])
        .arg("--report")
        .arg(&report)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(!String::from_utf8_lossy(&out.stdout).contains("密文哨兵"));
    assert!(!String::from_utf8_lossy(&out.stderr).contains("密文哨兵"));
    std::fs::read_to_string(report).unwrap()
}

#[test]
fn eval_reports_blocked_learning_without_modifying_files() {
    for mode in ["on", "off"] {
        let root = tempfile::tempdir().unwrap();
        let learn = root.path().join("learn");
        lingxi_learning::testkit::write_sample_tables(&learn);
        std::fs::write(learn.join("counts.tsv"), "# lingxi-learning v2\n密文哨兵\n").unwrap();
        let before = snapshot(&learn);
        let report = evaluate(root.path(), &learn, mode);
        assert!(report.contains("学习保存受阻"), "{report}");
        assert!(report.contains("本会话学习未保存"));
        assert!(report.contains("需重新加载"));
        assert!(report.contains("counts.tsv") && report.contains("v2"));
        assert!(!report.contains("密文哨兵"));
        assert_eq!(snapshot(&learn), before);
    }
}

#[test]
fn healthy_and_successfully_quarantined_loads_do_not_report_blocked_saving() {
    let root = tempfile::tempdir().unwrap();
    let learn = root.path().join("learn");
    lingxi_learning::testkit::write_sample_tables(&learn);
    assert!(!evaluate(root.path(), &learn, "off").contains("学习保存受阻"));
    std::fs::write(learn.join("words.tsv"), [0xff]).unwrap();
    let report = evaluate(root.path(), &learn, "off");
    assert!(!report.contains("学习保存受阻"));
    assert!(report.contains("损坏文件 [words.tsv]"));
    assert_eq!(
        std::fs::read(learn.join("words.tsv.corrupt")).unwrap(),
        [0xff]
    );
}
