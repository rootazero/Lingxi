#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn sample() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/sample/sample.tsv")
}

fn sample_lm(dir: &std::path::Path) -> String {
    engine::testkit::write_sample_lx(dir)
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

fn validate_resources(paths: &[PathBuf; 4]) -> Output {
    let [base, domain, english, emoji] = paths.each_ref().map(|path| path.to_str().unwrap());
    lingxi(&[
        "validate-resources",
        "--base",
        base,
        "--domain",
        domain,
        "--english",
        english,
        "--emoji",
        emoji,
    ])
}

#[test]
fn resource_validator_admits_native_inputs_and_rejects_semantic_corruption() {
    let dir = tempfile::tempdir().unwrap();
    let paths = [
        engine::testkit::write_sample_lx(dir.path()),
        dir.path().join("domain.lx"),
        dir.path().join("english-words.tsv"),
        dir.path().join("emoji-annotations.tsv"),
    ];
    dict::Dictionary::parse_tsv("好\thao\t1\n")
        .unwrap()
        .save(&paths[1], 1)
        .unwrap();
    let english = format!(
        "{}\napp\tApp\t9000\tmeasured\ttest\tenglish\n",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let emoji = format!("{}\nok\t👌\n", engine::EMOJI_RESOURCE_HEADER);
    std::fs::write(&paths[2], &english).unwrap();
    std::fs::write(&paths[3], &emoji).unwrap();
    let admitted = validate_resources(&paths);
    assert!(
        admitted.status.success(),
        "{}",
        String::from_utf8_lossy(&admitted.stderr)
    );

    let search = dir.path().join("emoji-search.tsv");
    let levels = dir.path().join("levels-en.tsv");
    std::fs::write(
        &search,
        format!(
            "{}\ngrinnings\tsmileys\t笑\tgrin\tsmile\t😀\n",
            engine::EMOJI_SEARCH_RESOURCE_HEADER
        ),
    )
    .unwrap();
    std::fs::write(&levels, "A1\ta\nA2\tb\nB1\tc\nB2\td\nC1\te\nC2\tf\n").unwrap();
    let complete = || {
        lingxi(&[
            "validate-resources",
            "--base",
            paths[0].to_str().unwrap(),
            "--domain",
            paths[1].to_str().unwrap(),
            "--english",
            paths[2].to_str().unwrap(),
            "--emoji",
            paths[3].to_str().unwrap(),
            "--emoji-search",
            search.to_str().unwrap(),
            "--levels",
            levels.to_str().unwrap(),
        ])
    };
    let admitted = complete();
    assert!(
        admitted.status.success(),
        "{}",
        String::from_utf8_lossy(&admitted.stderr)
    );
    for path in [&search, &levels] {
        let original = std::fs::read(path).unwrap();
        std::fs::write(path, "invalid companion\n").unwrap();
        assert!(!complete().status.success(), "accepted {}", path.display());
        std::fs::write(path, original).unwrap();
    }
    let mut corrupt = std::fs::read(&paths[0]).unwrap();
    corrupt[10..12].copy_from_slice(&u16::MAX.to_le_bytes());
    let mut corrupt_domain = std::fs::read(&paths[1]).unwrap();
    corrupt_domain[10..12].copy_from_slice(&u16::MAX.to_le_bytes());
    for (index, invalid) in [
        (0, corrupt),
        (1, corrupt_domain),
        (2, english.replace("9000", "word").into_bytes()),
        (3, emoji.replace("👌", "word").into_bytes()),
        (
            3,
            format!("{}\n", engine::EMOJI_RESOURCE_HEADER).into_bytes(),
        ),
    ] {
        let path = &paths[index];
        let original = std::fs::read(path).unwrap();
        std::fs::write(path, invalid).unwrap();
        let rejected = validate_resources(&paths);
        assert!(!rejected.status.success(), "accepted {}", path.display());
        let error = String::from_utf8_lossy(&rejected.stderr);
        assert!(
            error.contains(path.file_name().unwrap().to_str().unwrap()),
            "{error}"
        );
        std::fs::write(path, original).unwrap();
    }
}

#[test]
fn positive_penalty_tuning_fails_for_cli() {
    let dict = sample();
    for name in [
        "backoff_penalty",
        "abbrev_penalty",
        "partial_penalty",
        "fuzzy_penalty",
        "correction_penalty",
    ] {
        let output = lingxi(&[
            "query",
            "nihao",
            "--dict",
            dict.to_str().unwrap(),
            "--tune",
            &format!("{name}=0.1"),
        ]);
        assert!(!output.status.success(), "{name}");
        assert!(String::from_utf8_lossy(&output.stderr).contains(name));
    }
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
    dict::Dictionary::parse_tsv(&src)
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

fn eval_set() -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/eval-sample.tsv")
        .to_str()
        .unwrap()
        .to_string()
}

#[test]
fn eval_reports_top1_and_char_accuracy() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let report = dir.path().join("eval/out.md");
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        &lx,
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = stdout(&output);
    assert!(text.contains("4 evaluated, 0 skipped"), "{text}");
    assert!(text.contains("top1 75.00% (3/4)"), "{text}");
    assert!(text.contains("chars 90.00% (9/10)"), "{text}");
    assert!(text.contains("; commit p50 "), "{text}");
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.starts_with("# lingxi eval report\n"), "{md}");
    assert!(md.contains("| 整句首选率 | 75.00% (3/4) |"), "{md}");
    assert!(md.contains("| 字准确率 | 90.00% (9/10) |"), "{md}");
    assert!(md.contains("| 上屏键延迟 p50 |"), "{md}");
    assert!(md.contains("| 上屏键延迟 p99 |"), "{md}");
    // 行号是物理文件行（含头部注释行），与 set.rs 的
    // `picks_column_by_scheme_and_skips_comments` 单元测试一致：
    // 注释占第 1 行，「你好得」是第 5 行，不是第 4 行。
    assert!(md.contains("| 5 | 你好得 | 你好的 |"), "{md}");
    assert!(md.contains("语言模型：有"), "{md}");
    assert!(!md.contains("⚠"), "{md}");
}

#[test]
fn eval_skips_long_sentences_and_honours_limit_and_scheme() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        &lx,
        "--tune",
        "max_keys=6",
    ]);
    let text = stdout(&output);
    assert!(
        text.contains("2 evaluated, 2 skipped (> max_keys 6)"),
        "{text}"
    );
    assert!(text.contains("top1 100.00% (2/2)"), "{text}");
    let output = lingxi(&["eval", "--set", &eval_set(), "--dict", &lx, "--limit", "1"]);
    assert!(
        stdout(&output).contains("1 evaluated"),
        "{}",
        stdout(&output)
    );
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        &lx,
        "--scheme",
        "xiaohe",
    ]);
    assert!(
        stdout(&output).contains("top1 75.00% (3/4)"),
        "{}",
        stdout(&output)
    );
}

#[test]
fn eval_without_language_model_warns_in_report() {
    let dir = tempfile::tempdir().unwrap();
    let report = dir.path().join("out.md");
    let output = lingxi(&[
        "eval",
        "--set",
        &eval_set(),
        "--dict",
        sample().to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("⚠ 词库没有语言模型"), "{md}");
}

#[test]
fn eval_rejects_bad_set_lines_with_line_numbers() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let bad = dir.path().join("bad.tsv");
    std::fs::write(&bad, "好的\thaode\thcde\n你好\tnihao\n").unwrap();
    let bad_path = bad.to_str().unwrap();
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("line 2"));
    std::fs::write(&bad, "好的\thao1de\thcde\n").unwrap();
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("line 1"));
    let output = lingxi(&["eval", "--set", bad_path, "--dict", &lx, "--scheme", "nope"]);
    assert!(!output.status.success());
}

#[test]
fn eval_reads_four_column_sets_and_boolean_tunes() {
    let dir = tempfile::tempdir().unwrap();
    let lx = sample_lm(dir.path());
    let set = dir.path().join("typo.tsv");
    // 第 4 列是扰动位置（不评分）；vei 是 bei 的邻键错（b→v），没有全精确的竞争句
    std::fs::write(&set, "# typo\n我爱北京\twoaiveijing\twoaibwjk\t4\n").unwrap();
    let set = set.to_str().unwrap();
    let report = dir.path().join("typo.md");
    let on = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--tune",
        "correction_enabled=1",
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(
        on.status.success(),
        "{}",
        String::from_utf8_lossy(&on.stderr)
    );
    assert!(
        stdout(&on).contains("top1 100.00% (1/1)"),
        "{}",
        stdout(&on)
    );
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("correction_enabled 1"), "{md}");
    // 显式关闭纠错仍可隔离原始拼写基线。
    let off = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--tune",
        "correction_enabled=0",
    ]);
    assert!(
        stdout(&off).contains("top1 0.00% (0/1)"),
        "{}",
        stdout(&off)
    );
    let bad = lingxi(&[
        "eval",
        "--set",
        set,
        "--dict",
        &lx,
        "--tune",
        "fuzzy_z_zh=2",
    ]);
    assert!(!bad.status.success());
    assert!(String::from_utf8_lossy(&bad.stderr).contains("bad value"));
}
