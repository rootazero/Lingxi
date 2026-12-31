//! 学习层的命令行接线（spec §11.2，分期 4）：`--learner` 挂载、`--learn` 三步学习回归、
//! `synth-learning` 合成表。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use engine::Learner;
use learning::{FileLearner, LearnerConfig, LoadReport, TableSizes};

const FILES: [&str; 3] = ["words.tsv", "counts.tsv", "ngram.tsv"];

fn lingxi(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

fn stderr(output: &Output) -> String {
    String::from_utf8_lossy(&output.stderr).into_owned()
}

fn sample_lm(dir: &Path) -> String {
    engine::testkit::write_sample_lx(dir)
        .to_str()
        .unwrap()
        .to_string()
}

fn write(dir: &Path, name: &str, body: &str) -> String {
    let path = dir.join(name);
    std::fs::write(&path, body).unwrap();
    path.to_str().unwrap().to_string()
}

fn snapshot(dir: &Path) -> Vec<Vec<u8>> {
    FILES
        .iter()
        .map(|name| std::fs::read(dir.join(name)).unwrap())
        .collect()
}

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(name)
}

#[test]
fn a_mounted_learner_preserves_static_sentences_and_never_writes() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    learning::testkit::write_sample_tables(&learn_dir);
    let before = snapshot(&learn_dir);
    let learn = learn_dir.to_str().unwrap();
    let set = write(
        tmp.path(),
        "set.tsv",
        "# 学习挂载\n你好得\tnihaode\tnihcde\n",
    );
    let off = lingxi(&["eval", "--set", &set, "--dict", &lx]);
    assert!(
        stdout(&off).contains("top1 0.00% (0/1)"),
        "{}",
        stdout(&off)
    );
    let report = tmp.path().join("r.md");
    let on = lingxi(&[
        "eval",
        "--set",
        &set,
        "--dict",
        &lx,
        "--learner",
        learn,
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(on.status.success(), "{}", stderr(&on));
    // The mounted 你好 → 得 transition must leave the static result unchanged.
    assert!(stdout(&on).contains("top1 0.00% (0/1)"), "{}", stdout(&on));
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("learning off"), "{md}");
    assert!(md.contains("用户词 1、计数 3、n-gram 1"), "{md}");
    assert!(md.contains("跳过 0 行、丢弃 0 条、损坏文件 []"), "{md}");
    let learning_on = lingxi(&[
        "eval",
        "--set",
        &set,
        "--dict",
        &lx,
        "--learner",
        learn,
        "--learning",
        "on",
    ]);
    assert!(learning_on.status.success(), "{}", stderr(&learning_on));
    assert!(stdout(&learning_on).contains("top1 0.00% (0/1)"));
    assert_eq!(snapshot(&learn_dir), before, "the mount never persists");
}

#[test]
fn a_corrupt_learning_file_is_reported_and_quarantined() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    std::fs::create_dir_all(&learn_dir).unwrap();
    write(&learn_dir, "words.tsv", "garbage\n");
    let report = tmp.path().join("r.md");
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learner",
        learn_dir.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(out.status.success(), "{}", stderr(&out));
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("损坏文件 [words.tsv]"), "{md}");
    assert!(learn_dir.join("words.tsv.corrupt").exists());
}

#[test]
fn the_learning_flag_only_takes_on_or_off() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learner",
        tmp.path().to_str().unwrap(),
        "--learning",
        "maybe",
    ]);
    assert!(!out.status.success());
    assert!(stderr(&out).contains("maybe"), "{}", stderr(&out));
}

#[test]
fn learn_runs_three_steps_and_writes_the_tables() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    let report = tmp.path().join("r.md");
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learn",
        learn_dir.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(
        stdout(&out).contains("learn: first 90.00% (9/10); second "),
        "{}",
        stdout(&out)
    );
    for name in FILES {
        assert!(
            learning::testkit::current_table(&learn_dir, name).exists(),
            "{name}"
        );
    }
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("## 学习回归（--learn）"), "{md}");
    assert!(
        md.contains("| 第一遍字准确率（冷评，无学习层） | 90.00% (9/10) |"),
        "{md}"
    );
    assert!(md.contains("| 教学句数 | 4 |"), "{md}");
    // 好的 / 你好 各一段；你好的、你好得 各切成两段并建出两个用户词；句内两条二元；每句从句首教起，
    // 另有 `<s> → 好的`、`<s> → 你好` 两条二元与 `<s> 你好 → 的`、`<s> 你好 → 得` 两条三元（`<s>` 不计数）
    assert!(
        md.contains("| 学习目录 | 用户词 2、计数 6、n-gram 6 |"),
        "{md}"
    );
    let both = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learn",
        learn_dir.to_str().unwrap(),
        "--learner",
        learn_dir.to_str().unwrap(),
    ]);
    assert!(!both.status.success(), "--learn and --learner conflict");
}

fn learn_into(dict: &str, dir: &Path) -> Output {
    let set = fixture("tests/fixtures/eval-sample.tsv");
    lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        dict,
        "--learn",
        dir.to_str().unwrap(),
    ])
}

#[test]
fn learn_teaches_the_sentence_start_of_every_sentence() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    let out = learn_into(&lx, &learn_dir);
    assert!(out.status.success(), "{}", stderr(&out));
    let ngram = learning::testkit::read_table(&learn_dir, "ngram.tsv");
    for line in [
        "<s>\t好的\t1",
        "<s>\t你好\t3",
        "<s> 你好\t的\t1",
        "<s> 你好\t得\t1",
    ] {
        assert!(ngram.lines().any(|l| l == line), "{line:?} in {ngram}");
    }
}

#[test]
fn learn_refuses_a_non_empty_directory_and_leaves_it_alone() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let learn_dir = tmp.path().join("learn");
    learning::testkit::write_sample_tables(&learn_dir);
    let before = snapshot(&learn_dir);
    let out = learn_into(&lx, &learn_dir);
    assert!(!out.status.success());
    assert!(stderr(&out).contains("not empty"), "{}", stderr(&out));
    assert!(stdout(&out).is_empty(), "fails before any evaluation");
    assert_eq!(snapshot(&learn_dir), before);
    // 普通文件也不行；已存在的空目录可以
    let file = write(tmp.path(), "plain", "x");
    let out = learn_into(&lx, Path::new(&file));
    assert!(!out.status.success(), "{}", stdout(&out));
    let empty = tmp.path().join("empty");
    std::fs::create_dir_all(&empty).unwrap();
    let out = learn_into(&lx, &empty);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(learning::testkit::current_table(&empty, "words.tsv").exists());
}

#[test]
fn learning_on_without_a_learner_is_a_usage_error() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learning",
        "on",
    ]);
    assert_eq!(out.status.code(), Some(2), "{}", stderr(&out));
    assert!(stderr(&out).contains("--learner"), "{}", stderr(&out));
}

/// `eval --learner <path>` 挂载后的报告。
fn mount_report(tmp: &Path, learner: &Path) -> (Output, String) {
    let lx = sample_lm(tmp);
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let report = tmp.join("r.md");
    let out = lingxi(&[
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        &lx,
        "--learner",
        learner.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    let md = std::fs::read_to_string(&report).unwrap_or_default();
    (out, md)
}

#[test]
fn a_missing_learner_directory_mounts_empty_and_is_not_created() {
    let tmp = tempfile::tempdir().unwrap();
    let missing = tmp.path().join("missing");
    let (out, md) = mount_report(tmp.path(), &missing);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(md.contains("用户词 0、计数 0、n-gram 0"), "{md}");
    assert!(md.contains("损坏文件 []"), "{md}");
    assert!(!missing.exists(), "the mount never writes");
}

#[test]
fn a_learner_path_that_is_a_file_mounts_empty_and_leaves_the_file_alone() {
    let tmp = tempfile::tempdir().unwrap();
    let file = write(tmp.path(), "plain", "x");
    let (out, md) = mount_report(tmp.path(), Path::new(&file));
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(md.contains("用户词 0、计数 0、n-gram 0"), "{md}");
    // 路径错误属于读取阻塞，不尝试隔离，原文件保持。
    assert!(md.contains("损坏文件 []"), "{md}");
    let learner = FileLearner::open(Path::new(&file), LearnerConfig::default());
    let mut blocked = learner
        .load_report()
        .blocked_files
        .iter()
        .map(|block| block.file.as_str())
        .collect::<Vec<_>>();
    blocked.sort_unstable();
    assert_eq!(
        blocked,
        [
            "counts.tsv",
            "expressions-v1.tsv",
            "ngram.tsv",
            "selection-preferences-v1.tsv",
            "words.tsv"
        ]
    );
    assert!(
        learner
            .load_report()
            .blocked_files
            .iter()
            .all(|b| matches!(b.reason, learning::LoadBlockReason::Read(_)))
    );
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "x");
}

fn learn_with(dict: &str, dir: &Path, extra: &[&str]) -> (Output, String) {
    let set = fixture("tests/fixtures/eval-sample.tsv");
    let report = dir.with_extension("md");
    let mut args = vec![
        "eval",
        "--set",
        set.to_str().unwrap(),
        "--dict",
        dict,
        "--learn",
        dir.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let out = lingxi(&args);
    let md = std::fs::read_to_string(&report).unwrap_or_default();
    (out, md)
}

#[test]
fn learn_honours_the_limit_and_skips_sentences_over_max_keys() {
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let (out, md) = learn_with(&lx, &tmp.path().join("limited"), &["--limit", "3"]);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(md.contains("| 教学句数 | 3 |"), "{md}");
    // 样例集的按键长 5、5、7、7：max_keys=5 时后两句评测跳过、也不教
    let (out, md) = learn_with(&lx, &tmp.path().join("short"), &["--tune", "max_keys=5"]);
    assert!(out.status.success(), "{}", stderr(&out));
    assert!(md.contains("| 教学句数 | 2 |"), "{md}");
}

#[cfg(unix)]
#[test]
fn learn_reports_a_failed_persist() {
    use std::os::unix::fs::PermissionsExt;
    let tmp = tempfile::tempdir().unwrap();
    let lx = sample_lm(tmp.path());
    let dir = tmp.path().join("readonly");
    std::fs::create_dir(&dir).unwrap();
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o555)).unwrap();
    let (out, _) = learn_with(&lx, &dir, &[]);
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert!(!out.status.success());
    assert!(stderr(&out).contains("persist"), "{}", stderr(&out));
    assert!(std::fs::read_dir(&dir).unwrap().next().is_none());
}

#[test]
fn synth_learning_rejects_an_empty_dictionary() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = write(tmp.path(), "empty.tsv", "# 空词库\n");
    let out_dir = tmp.path().join("out");
    let out = lingxi(&["synth-learning", out_dir.to_str().unwrap(), "--dict", &dict]);
    assert!(!out.status.success());
    assert!(stderr(&out).contains("no entries"), "{}", stderr(&out));
    assert!(!out_dir.exists());
}

#[test]
fn synth_learning_is_deterministic_and_loads_cleanly() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = fixture("../../assets/sample/sample.tsv");
    let run = |name: &str, seed: &str| {
        let dir = tmp.path().join(name);
        let out = lingxi(&[
            "synth-learning",
            dir.to_str().unwrap(),
            "--dict",
            dict.to_str().unwrap(),
            "--words",
            "5",
            "--counts",
            "20",
            "--transitions",
            "30",
            "--seed",
            seed,
        ]);
        assert!(out.status.success(), "{}", stderr(&out));
        assert!(
            stdout(&out).contains("synth-learning: words 5 counts 20 transitions 30"),
            "{}",
            stdout(&out)
        );
        dir
    };
    let a = run("a", "7");
    let b = run("b", "7");
    let c = run("c", "8");
    assert_eq!(snapshot(&a), snapshot(&b), "same seed, same bytes");
    assert_ne!(snapshot(&a), snapshot(&c), "another seed, other tables");
    let learner = FileLearner::open(&a, LearnerConfig::default());
    assert_eq!(learner.load_report(), &LoadReport::default());
    assert_eq!(
        learner.table_sizes(),
        TableSizes {
            user_words: 5,
            counts: 20,
            ngrams: 30
        }
    );
    assert!(
        learner.user_words().is_some(),
        "every synthetic user word is visible"
    );
    assert!(stdout(&lingxi(&["--help"])).contains("synth-learning"));
}

#[test]
fn synth_learning_mixed_ngrams_are_deterministic_and_load_cleanly() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = fixture("../../assets/sample/sample.tsv");
    let run = |name: &str, trigrams: &str| {
        let dir = tmp.path().join(name);
        let out = lingxi(&[
            "synth-learning",
            dir.to_str().unwrap(),
            "--dict",
            dict.to_str().unwrap(),
            "--words",
            "5",
            "--counts",
            "20",
            "--transitions",
            "30",
            "--trigrams",
            trigrams,
            "--seed",
            "20260928",
        ]);
        (dir, out)
    };
    let (a, out) = run("a", "12");
    assert!(out.status.success(), "{}", stderr(&out));
    let (b, out) = run("b", "12");
    assert!(out.status.success(), "{}", stderr(&out));
    assert_eq!(snapshot(&a), snapshot(&b));
    let ngrams = learning::testkit::read_table(&a, "ngram.tsv");
    assert_eq!(
        ngrams
            .lines()
            .skip(1)
            .filter(|line| line.split('\t').next().unwrap().contains(' '))
            .count(),
        12
    );
    let learner = FileLearner::open(&a, LearnerConfig::default());
    assert_eq!(learner.load_report(), &LoadReport::default());
    assert_eq!(
        learner.table_sizes(),
        TableSizes {
            user_words: 5,
            counts: 20,
            ngrams: 30
        }
    );
    let (invalid, out) = run("invalid", "31");
    assert!(!out.status.success());
    assert!(!invalid.exists());
}
