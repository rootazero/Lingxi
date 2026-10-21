#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

use std::path::{Path, PathBuf};

/// base：两个文本，「长」有两个读音（先验 0.6 + 0.4）。
const BASE: &str = "# lx-build vocab v1\n\
你\tni\t100\t1.000000\t0\n\
好\thao\t900\t1.000000\t0\n\
长\tchang\t50\t0.600000\t0\n\
长\tzhang\t50\t0.400000\t0\n";

/// add：
/// - 「好」在 base 里已有 → 整组丢弃（哪怕读音/权重/flags 都不同）；
/// - 「长」在 base 里已有 → 整组丢弃（两个读音一起丢，不拆散）；
/// - 「新鲜」是 base 没有的 → 两个读音整组追加，顺序原样，flags（FLAG_CATEGORY = 4）保留。
const ADD: &str = "# lx-build vocab v1\n\
好\thao\t999\t1.000000\t2\n\
长\tchang\t1\t0.500000\t0\n\
长\tzhang\t1\t0.500000\t0\n\
新鲜\txin xian\t10\t0.700000\t4\n\
新鲜\txin xian\t11\t0.300000\t4\n\
类别词\tlei bie ci\t7\t1.000000\t4\n";

struct Paths {
    base: PathBuf,
    add: PathBuf,
    out: PathBuf,
    report: PathBuf,
}

fn write_inputs(dir: &Path) -> Paths {
    let paths = Paths {
        base: dir.join("base.tsv"),
        add: dir.join("add.tsv"),
        out: dir.join("merged.tsv"),
        report: dir.join("report.md"),
    };
    std::fs::write(&paths.base, BASE).unwrap();
    std::fs::write(&paths.add, ADD).unwrap();
    paths
}

/// 跑一次 `merge-vocab`，返回输出（失败时 panic 并带上 stderr）。
fn run_merge(paths: &Paths) -> String {
    run_merge_with(paths, &[])
}

/// 同 `run_merge`，但可以附加额外参数（如 `--add-flag basic`）。
fn run_merge_with(paths: &Paths, extra: &[&str]) -> String {
    let mut args = vec![
        "merge-vocab",
        "--base",
        paths.base.to_str().unwrap(),
        "--add",
        paths.add.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
        "--report",
        paths.report.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let output = lx_build(&args);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    stdout(&output)
}

fn lines_of(path: &Path) -> Vec<String> {
    let text = std::fs::read_to_string(path).unwrap();
    text.lines().map(str::to_string).collect()
}

#[test]
fn base_rows_are_kept_verbatim_and_only_new_texts_are_appended() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let summary = run_merge(&paths);

    let lines = lines_of(&paths.out);
    assert_eq!(lines[0], "# lx-build vocab v1");
    // base 的行逐字节不动，顺序也不动，且都在前面。
    let base_lines: Vec<String> = BASE.lines().skip(1).map(str::to_string).collect();
    assert_eq!(&lines[1..1 + base_lines.len()], &base_lines[..]);
    // add 里独有的 text 按 add 的原序追加：「新鲜」两个读音一组，然后「类别词」。
    assert_eq!(
        &lines[1 + base_lines.len()..],
        &[
            "新鲜\txin xian\t10\t0.700000\t4".to_string(),
            "新鲜\txin xian\t11\t0.300000\t4".to_string(),
            "类别词\tlei bie ci\t7\t1.000000\t4".to_string(),
        ]
    );
    // 摘要：base 4 行 + 追加 3 行 = 7 行。
    assert!(
        summary.contains("merged: base 4 + added 3 -> out 7"),
        "{summary}"
    );
}

#[test]
fn duplicated_text_is_dropped_as_a_whole_group() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_merge(&paths);

    let text = std::fs::read_to_string(&paths.out).unwrap();
    // base 里的「长」保留（两个读音都在），add 里的「长」整组丢弃。
    assert_eq!(text.matches("长\t").count(), 2);
    // base 里的「好」保留；add 里那个权重不同、flags 不同的「好」被丢弃。
    assert_eq!(text.matches("好\t").count(), 1);
    assert!(!text.contains("999"));
    assert!(!text.contains("\t2\n"));
}

#[test]
fn report_contains_counts_but_no_entry_text() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_merge(&paths);

    let report = std::fs::read_to_string(&paths.report).unwrap();
    assert!(report.contains("| base entries | 4 |"), "{report}");
    assert!(report.contains("| add entries | 6 |"), "{report}");
    assert!(report.contains("| added entries | 3 |"), "{report}");
    assert!(
        report.contains("| skipped entries (text already in base) | 3 |"),
        "{report}"
    );
    assert!(report.contains("| output entries | 7 |"), "{report}");
    assert!(report.contains("| base unique texts | 3 |"), "{report}");
    assert!(report.contains("| output unique texts | 5 |"), "{report}");
    // 合规红线：报告里只有数字，不贴词条正文。
    for word in ["你", "好", "长", "新鲜", "类别词", "xin xian"] {
        assert!(
            !report.contains(word),
            "报告里出现了词条正文：{word}\n{report}"
        );
    }
}

#[test]
fn invalid_input_fails_without_writing_the_output() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    // base 里的「坏」只有一个读音，先验 0.5 ≠ 1 → 非法。
    std::fs::write(
        &paths.base,
        "# lx-build vocab v1\n好\thao\t900\t1.000000\t0\n坏\thuai\t100\t0.500000\t0\n",
    )
    .unwrap();
    let output = lx_build(&[
        "merge-vocab",
        "--base",
        paths.base.to_str().unwrap(),
        "--add",
        paths.add.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
    ]);
    assert!(!output.status.success());
    assert!(!paths.out.exists(), "非法输入不该产出输出文件");
}

#[test]
fn empty_text_row_fails_without_writing_the_output() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    // 空文本：文本必须非空。
    std::fs::write(
        &paths.base,
        "# lx-build vocab v1\n好\thao\t900\t1.000000\t0\n\thao\t10\t1.000000\t0\n",
    )
    .unwrap();
    let output = lx_build(&[
        "merge-vocab",
        "--base",
        paths.base.to_str().unwrap(),
        "--add",
        paths.add.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
    ]);
    assert!(!output.status.success());
    assert!(!paths.out.exists(), "非法输入不该产出输出文件");
}

/// `--add-flag basic`：base 里 text 也出现在 add 的行、以及追加的行都置上 FLAG_BASIC（8），
/// 其余列逐字节不动（尤其先验文本 `1.000000` 不被重新序列化）。
#[test]
fn add_flag_tags_base_and_appended_rows_without_touching_other_columns() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_merge_with(&paths, &["--add-flag", "basic"]);

    let lines = lines_of(&paths.out);
    assert_eq!(lines[0], "# lx-build vocab v1");
    assert_eq!(
        &lines[1..],
        &[
            // 「你」不在 add 里：一行都不动。
            "你\tni\t100\t1.000000\t0".to_string(),
            // 「好」「长」在 add 里：只把最后一列 0 改成 8。
            "好\thao\t900\t1.000000\t8".to_string(),
            "长\tchang\t50\t0.600000\t8".to_string(),
            "长\tzhang\t50\t0.400000\t8".to_string(),
            // 追加的两行原 flags 是 4，再加 8。
            "新鲜\txin xian\t10\t0.700000\t12".to_string(),
            "新鲜\txin xian\t11\t0.300000\t12".to_string(),
            "类别词\tlei bie ci\t7\t1.000000\t12".to_string(),
        ]
    );
    // 统计数字与不加 flag 时完全一致（只改 flags 列）。
    let report = std::fs::read_to_string(&paths.report).unwrap();
    assert!(report.contains("| output entries | 7 |"), "{report}");
}

/// `--add-flag category` 走同一个名字空间，未知名字直接报错且不产出文件。
#[test]
fn unknown_add_flag_is_rejected() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let output = lx_build(&[
        "merge-vocab",
        "--base",
        paths.base.to_str().unwrap(),
        "--add",
        paths.add.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
        "--add-flag",
        "nope",
    ]);
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("basic") && stderr.contains("category"),
        "{stderr}"
    );
    assert!(!paths.out.exists());
}

#[test]
fn add_only_file_produces_base_verbatim() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    // add 里全是 base 已有或空表 → 输出就是 base 本身。
    std::fs::write(&paths.add, "# lx-build vocab v1\n好\thao\t1\t1.000000\t0\n").unwrap();
    let summary = run_merge(&paths);
    assert!(
        summary.contains("merged: base 4 + added 0 -> out 4"),
        "{summary}"
    );
    let lines = lines_of(&paths.out);
    let base_lines: Vec<String> = BASE.lines().skip(1).map(str::to_string).collect();
    assert_eq!(&lines[1..], &base_lines[..]);
}
