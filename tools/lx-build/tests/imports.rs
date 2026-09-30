#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

#[test]
fn import_tsv_writes_vocab_with_priors() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let sample = root().join("assets/sample/sample.tsv");
    let output = lx_build(&[
        "import-tsv",
        "--input",
        sample.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        stdout(&output).contains("54 entries"),
        "{}",
        stdout(&output)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("好的\thao de\t9000\t1.000000\t0\n"), "{text}");
}

#[test]
fn import_tsv_rejects_bad_input() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("bad.tsv");
    std::fs::write(&input, "你\tzzz\n").unwrap();
    let output = lx_build(&[
        "import-tsv",
        "--input",
        input.to_str().unwrap(),
        "--out",
        dir.path().join("v.tsv").to_str().unwrap(),
    ]);
    assert!(!output.status.success());
}

#[test]
fn import_rime_merges_files_first_wins_and_reports() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    // sub 先导入：好 hao 权重 1 先到，mini 里的 9000 是重复，丢弃。
    assert!(text.contains("好\thao\t1\t1.000000\t0\n"), "{text}");
    assert!(text.contains("你好\tni hao\t7000\t1.000000\t0\n"), "{text}");
    assert!(text.contains("的\tde\t9500\t0.989583\t0\n"), "{text}");
    assert!(text.contains("的\tdi\t100\t0.010417\t0\n"), "{text}");
    assert!(!text.contains("长大"), "{text}"); // 没给推音表，无注音行丢弃
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("| sub |"), "{md}");
    assert!(md.contains("| mini |"), "{md}");
    assert!(md.contains("no_code_dropped"), "{md}");
}

#[test]
fn import_rime_section_filter() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let spec = format!("{}:常用", fixture("mini.dict.yaml"));
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &spec,
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("好的\thao de\t8000"), "{text}");
    assert!(!text.contains("你好"), "{text}"); // 段过滤对导入的子表同样生效：sub 没有该段
}

#[test]
fn import_rime_infers_readings_for_rows_without_code() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let samples = dir.path().join("import-samples.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--char-table",
        &fixture("mini.dict.yaml"),
        "--char-fallback",
        &fixture("chars.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
        "--samples",
        samples.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(
        text.contains("长大\tzhang da\t100\t1.000000\t1\n"),
        "{text}"
    ); // 短语表覆盖
    assert!(text.contains("好了\thao le\t100\t1.000000\t1\n"), "{text}");
    assert!(!text.contains("好X"), "{text}"); // 未知字
    let report_text = std::fs::read_to_string(&report).unwrap();
    assert!(report_text.contains("unknown_char"), "{report_text}");
    // 样例（掉行原文）只进独立的 --samples 文件，--report 里永远不出现。
    assert!(!report_text.contains("好X"), "{report_text}");
    assert!(!report_text.contains("dropped samples"), "{report_text}");
    let samples_text = std::fs::read_to_string(&samples).unwrap();
    assert!(samples_text.contains("好X"), "{samples_text}");
    assert!(samples_text.contains("unknown char"), "{samples_text}");
}

#[test]
fn import_rime_without_samples_flag_writes_no_samples_file() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--char-table",
        &fixture("mini.dict.yaml"),
        "--char-fallback",
        &fixture("chars.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let report = stdout(&output);
    assert!(report.contains("unknown_char"), "{report}");
    assert!(!report.contains("好X"), "{report}");
    assert!(!dir.path().join("import-samples.md").exists());
}

#[test]
fn import_seed_writes_vocab() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("seed.tsv");
    let output = lx_build(&[
        "import-seed",
        "--tghz",
        &fixture("chars.txt"),
        "--primary",
        &fixture("primary.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("长\tzhang\t100\t0.800000\t0\n"), "{text}");
    assert!(text.contains("你好\tni hao\t100\t1.000000\t0\n"), "{text}");
    assert!(stdout(&output).contains("chars: 7"), "{}", stdout(&output));
}

/// 自造的小词库（计划 1 的三列格式）→ vocab.tsv，返回 vocab 路径。
#[test]
fn import_rime_primary_breaks_ties() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let samples = dir.path().join("samples.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--char-table",
        &fixture("mini.dict.yaml"),
        "--char-fallback",
        &fixture("chars.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--primary",
        &fixture("primary.txt"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
        "--samples",
        samples.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    // 长 chang/zhang 权重相同 → 并列 0.5/0.5；primary.txt 说 zhǎng → 0.8/0.2
    assert!(text.contains("长\tzhang\t500\t0.800000\t0\n"), "{text}");
    assert!(text.contains("长\tchang\t500\t0.200000\t0\n"), "{text}");
    // 的 de/di 权重不同 → 不是并列，不动
    assert!(text.contains("的\tde\t9500\t0.989583\t0\n"), "{text}");
    let report_text = std::fs::read_to_string(&report).unwrap();
    assert!(
        report_text.contains("## primary tie-break"),
        "{report_text}"
    );
    assert!(report_text.contains("| 1 | 1 | 0 |"), "{report_text}");
    assert!(
        stdout(&output).contains("primary table: 5 chars"),
        "{}",
        stdout(&output)
    );
}

#[test]
fn import_rime_without_primary_keeps_ties() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("长\tchang\t500\t0.500000\t0\n"), "{text}");
    let report_text = std::fs::read_to_string(&report).unwrap();
    assert!(!report_text.contains("primary tie-break"), "{report_text}");
}
