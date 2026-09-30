#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

#[test]
fn keys_adds_quanpin_and_xiaohe_columns() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let input = dir.path().join("heldout.txt");
    std::fs::write(&input, "你好的\nX\n你好，的\n长大了\textra\n").unwrap();
    let out = dir.path().join("heldout.tsv");
    let output = lx_build(&[
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let text = std::fs::read_to_string(&out).unwrap();
    assert_eq!(text, "你好的\tnihaode\tnihcde\n长大了\tzhangdale\tvhdale\n");
    assert!(
        stdout(&output).contains("kept: 2, dropped: 2"),
        "{}",
        stdout(&output)
    );
}

#[test]
fn keys_reports_kept_ties() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let input = dir.path().join("heldout.txt");
    std::fs::write(&input, "你好的\n").unwrap();
    let out = dir.path().join("heldout.tsv");
    let output = lx_build(&[
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success());
    // tiny_vocab 里 长 chang/zhang 各 50 → 一组残余平局
    assert!(
        stdout(&output).contains("kept: 1, dropped: 0, ties-kept: 1"),
        "{}",
        stdout(&output)
    );
}

#[test]
fn keys_perturb_neighbor_is_deterministic_and_marks_the_offset() {
    let dir = tempfile::tempdir().unwrap();
    let input = "你好的\n长大了\n你好\n长大\n你好的长大了\n";
    let args = ["--perturb", "neighbor", "--seed", "20260923"];
    let (output, first) = keys_with(dir.path(), input, &args, "a");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    // 同 seed、同输入、同词表 → 逐字节相同
    let (_, second) = keys_with(dir.path(), input, &args, "b");
    assert_eq!(first, second);
    let originals = [
        ("nihaode", "nihcde"),
        ("zhangdale", "vhdale"),
        ("nihao", "nihc"),
        ("zhangda", "vhda"),
        ("nihaodezhangdale", "nihcdevhdale"),
    ];
    assert_eq!(first.lines().count(), originals.len());
    for (line, (quanpin, xiaohe)) in first.lines().zip(originals) {
        let cols: Vec<&str> = line.split('\t').collect();
        assert_eq!(cols.len(), 4, "{line}");
        assert_eq!(cols[2], xiaohe, "小鹤列不扰动");
        assert_eq!(cols[1].len(), quanpin.len(), "{line}");
        let offset: usize = cols[3].parse().unwrap();
        let diffs: Vec<usize> = (0..quanpin.len())
            .filter(|&i| cols[1].as_bytes()[i] != quanpin.as_bytes()[i])
            .collect();
        assert_eq!(diffs, vec![offset], "{line}");
    }
    // 换 seed → 输出不同（五句各自随机选择，全部撞上同一扰动的概率可忽略）
    let (_, other) = keys_with(
        dir.path(),
        input,
        &["--perturb", "neighbor", "--seed", "1"],
        "c",
    );
    assert_eq!(other.lines().count(), originals.len());
    assert_ne!(first, other);
}

#[test]
fn keys_perturb_fuzzy_rewrites_both_columns() {
    let dir = tempfile::tempdir().unwrap();
    let (output, text) = keys_with(
        dir.path(),
        "你好的\n长大了\n",
        &["--perturb", "fuzzy=z_zh,in_ing,n_l"],
        "f",
    );
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        text,
        "你好的\tlihaode\tlihcde\t0\n长大了\tzangdane\tzhdane\t0,2\n"
    );
}

#[test]
fn keys_perturb_rejects_bad_arguments() {
    let dir = tempfile::tempdir().unwrap();
    for args in [
        &["--perturb", "neighbor"][..],
        &["--perturb", "fuzzy=nope"],
        &["--perturb", "fuzzy=z_zh", "--seed", "3"],
        &["--perturb", "shuffle"],
        &["--seed", "3"],
    ] {
        let (output, _) = keys_with(dir.path(), "你好\n", args, "bad");
        assert!(!output.status.success(), "{args:?}");
    }
}
