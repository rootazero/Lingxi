//! `pack --report` 的裁剪与门槛豁免统计：数字必须对得上账（pruned total = 各档之和），
//! 免得报告里出现「看起来是总数、其实是某一档」的误导列。
#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

const FLAG_AMBIGUOUS: u8 = 0b10;
const FLAG_CATEGORY: u8 = 0b100;
const FLAG_BASIC: u8 = 0b1000;

fn write_vocab(dir: &std::path::Path, rows: &str) -> (std::path::PathBuf, std::path::PathBuf) {
    let vocab = dir.join("vocab.tsv");
    std::fs::write(&vocab, format!("# lx-build vocab v1\n{rows}")).unwrap();
    let counts = dir.join("counts");
    std::fs::create_dir(&counts).unwrap();
    std::fs::write(counts.join("unigram.tsv"), "").unwrap();
    std::fs::write(counts.join("bigram.tsv"), "").unwrap();
    (vocab, counts)
}

/// 跑一次 `pack`，返回报告正文（失败时报错信息带 stderr）。
fn pack_report(dir: &std::path::Path, extra: &[&str]) -> String {
    let (vocab, counts) = write_vocab(
        dir,
        &format!(
            "好\thao\t100\t1.000000\t0\n\
             基础甲\tji chu jia\t30\t1.000000\t{FLAG_BASIC}\n\
             基础乙\tji chu yi\t20\t1.000000\t{FLAG_BASIC}\n\
             类别甲\tlei bie jia\t20\t1.000000\t{FLAG_CATEGORY}\n\
             类别乙\tlei bie yi\t10\t1.000000\t{FLAG_CATEGORY}\n"
        ),
    );
    let out = dir.join("out.lx");
    let report = dir.join("report.md");
    let mut args = vec![
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--name",
        "tiers",
        "--license",
        "MIT",
        "--report",
        report.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let output = lx_build(&args);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    std::fs::read_to_string(&report).unwrap()
}

/// 上限 2：1 个 ≤2 字词占 1 个名额，剩 1 个给基础层（裁 1 条），类别层整档让位（裁 2 条）。
/// 「pruned total」必须是 1 + 2 = 3，不是只数其余档。
#[test]
fn pruned_total_adds_up_the_tiers() {
    let dir = tempfile::tempdir().unwrap();
    let report = pack_report(dir.path(), &["--max-entries", "2"]);
    for expected in [
        "- pruned total (every entry dropped from the dictionary): 3",
        "- of which basic tier (reservation overflow): 1",
        "- of which category tier (reservation overflow): 2",
        "- start input text pairs: 0",
        "- ordinary reading pairs kept: 0",
    ] {
        assert!(report.contains(expected), "缺 `{expected}`\n{report}");
    }
}

/// 层级保护豁免门槛时要有数字：`min_category_count` 豁免带基础位的类别词，
/// `ambiguous_min_count` 豁免带层级位的推音词；普通条目照旧被门槛删掉。
#[test]
fn tier_protection_exemptions_are_counted() {
    let dir = tempfile::tempdir().unwrap();
    let (vocab, counts) = write_vocab(
        dir.path(),
        &format!(
            "好\thao\t100\t1.000000\t0\n\
             基础类别\tji chu lei bie\t100\t1.000000\t{}\n\
             普通类别\tpu tong lei bie\t100\t1.000000\t{FLAG_CATEGORY}\n\
             基础多音\tji chu duo yin\t100\t1.000000\t{}\n\
             普通多音\tpu tong duo yin\t100\t1.000000\t{FLAG_AMBIGUOUS}\n",
            FLAG_BASIC | FLAG_CATEGORY,
            FLAG_BASIC | FLAG_AMBIGUOUS,
        ),
    );
    let out = dir.path().join("out.lx");
    let report = dir.path().join("report.md");
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--name",
        "tiers",
        "--license",
        "MIT",
        "--report",
        report.to_str().unwrap(),
        // 计数全为 0：门槛会把普通类别词与普通多音词删掉，层级位的两条被豁免。
        "--min-category-count",
        "5",
        "--ambiguous-min-count",
        "5",
        "--max-entries",
        "0",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let report = std::fs::read_to_string(&report).unwrap();
    for expected in [
        "- dropped category words (raw count below threshold): 1",
        "- dropped ambiguous (count below threshold): 1",
        "- exempt from min_category_count by tier protection: 1",
        "- exempt from ambiguous_min_count by tier protection: 1",
    ] {
        assert!(report.contains(expected), "缺 `{expected}`\n{report}");
    }
}
