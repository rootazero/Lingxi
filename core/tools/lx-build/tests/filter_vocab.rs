#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

use std::fmt::Write;
use std::path::{Path, PathBuf};

/// 输入：1/2/3/4/5 字各一条，外加「渊海子平」两个读音（先验 0.6 + 0.4）。
const VOCAB: &str = "# lx-build vocab v1\n\
我\two\t900\t1.000000\t0\n\
你好\tni hao\t800\t1.000000\t0\n\
打印机\tda yin ji\t700\t1.000000\t0\n\
3D打印\tsan di da yin\t600\t1.000000\t0\n\
渊海子平\tyuan hai zi ping\t500\t0.600000\t0\n\
渊海子平\tyuan hai zi ping\t500\t0.400000\t0\n\
中国银行北京分行\tzhong guo yin hang bei jing fen hang\t400\t1.000000\t8\n";

struct Paths {
    vocab: PathBuf,
    out: PathBuf,
    report: PathBuf,
}

fn write_inputs(dir: &Path) -> Paths {
    let paths = Paths {
        vocab: dir.join("vocab.tsv"),
        out: dir.join("filtered.tsv"),
        report: dir.join("report.md"),
    };
    std::fs::write(&paths.vocab, VOCAB).unwrap();
    paths
}

/// 跑一次 `filter-vocab`，失败时 panic 并带上 stderr。
fn run_filter(paths: &Paths, extra: &[&str]) -> String {
    let mut args = vec![
        "filter-vocab",
        "--vocab",
        paths.vocab.to_str().unwrap(),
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
    std::fs::read_to_string(path)
        .unwrap()
        .lines()
        .map(str::to_string)
        .collect()
}

/// 留下 ≥4 字的条目，被留下的行**逐字节**不动（顺序、先验小数位、flags 都不变），
/// 表头原样保留。
#[test]
fn keeps_long_entries_verbatim_and_drops_short_ones() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let summary = run_filter(&paths, &[]);

    let lines = lines_of(&paths.out);
    assert_eq!(lines[0], "# lx-build vocab v1");
    assert_eq!(
        &lines[1..],
        &[
            "3D打印\tsan di da yin\t600\t1.000000\t0".to_string(),
            // 同一个文本的两个读音整组保留，先验文本 `0.600000` / `0.400000` 不被重排。
            "渊海子平\tyuan hai zi ping\t500\t0.600000\t0".to_string(),
            "渊海子平\tyuan hai zi ping\t500\t0.400000\t0".to_string(),
            // flags 列（8 = FLAG_BASIC）原样保留。
            "中国银行北京分行\tzhong guo yin hang bei jing fen hang\t400\t1.000000\t8".to_string(),
        ]
    );
    // 1/2/3 字的三条被筛掉。
    assert!(!lines.iter().any(|line| line.starts_with("我\t")));
    assert!(!lines.iter().any(|line| line.starts_with("你好\t")));
    assert!(!lines.iter().any(|line| line.starts_with("打印机\t")));
    assert!(
        summary.contains("filtered: 7 -> 4 entries (>= 4 chars)"),
        "{summary}"
    );
}

/// 门槛按 **Unicode 字符数**算，不是字节数：`3D打印` 是 4 字 7 字节（留下），
/// `打印机` 是 3 字 9 字节（不留）。按字节筛会得到相反的结果。
#[test]
fn counts_unicode_scalars_not_bytes() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_filter(&paths, &[]);

    let text = std::fs::read_to_string(&paths.out).unwrap();
    assert!(text.contains("3D打印"), "{text}");
    assert!(!text.contains("打印机"), "{text}");
    assert_eq!("打印机".len(), 9);
    assert_eq!("3D打印".chars().count(), 4);
}

/// `--min-chars` 可调：门槛 5 时 4 字的也走；门槛 2 时 2 字的留下。
#[test]
fn threshold_is_configurable() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_filter(&paths, &["--min-chars", "5"]);
    let lines = lines_of(&paths.out);
    assert_eq!(
        &lines[1..],
        &["中国银行北京分行\tzhong guo yin hang bei jing fen hang\t400\t1.000000\t8"]
    );

    let dir2 = tempfile::tempdir().unwrap();
    let paths2 = write_inputs(dir2.path());
    run_filter(&paths2, &["--min-chars", "2"]);
    let lines = lines_of(&paths2.out);
    assert!(lines.iter().any(|line| line.starts_with("你好\t")));
    assert!(lines.iter().any(|line| line.starts_with("打印机\t")));
    assert!(!lines.iter().any(|line| line.starts_with("我\t")));
}

/// 报告里只有数字，不贴词条正文（合规红线，与 merge-vocab 同一条规则）。
#[test]
fn report_contains_counts_but_no_entry_text() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    run_filter(&paths, &[]);

    let report = std::fs::read_to_string(&paths.report).unwrap();
    assert!(report.contains("| min characters | 4 |"), "{report}");
    assert!(report.contains("| input entries | 7 |"), "{report}");
    assert!(report.contains("| input unique texts | 6 |"), "{report}");
    assert!(report.contains("| kept entries | 4 |"), "{report}");
    assert!(report.contains("| kept unique texts | 3 |"), "{report}");
    assert!(
        report.contains("| dropped entries (text shorter than threshold) | 3 |"),
        "{report}"
    );
    assert!(report.contains("| dropped unique texts | 3 |"), "{report}");
    for word in ["我", "你好", "打印机", "3D", "渊海", "中国银行", "da yin"] {
        assert!(
            !report.contains(word),
            "报告里出现了词条正文：{word}\n{report}"
        );
    }
}

/// 门槛 0 等于不筛，静默产出全量词表会让下游以为领域层生效了——直接报错且不产出文件。
#[test]
fn zero_threshold_is_rejected_without_writing_output() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let output = lx_build(&[
        "filter-vocab",
        "--vocab",
        paths.vocab.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
        "--min-chars",
        "0",
    ]);
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("--min-chars"), "{stderr}");
    assert!(!paths.out.exists(), "非法参数不该产出输出文件");
}

/// 一条都过不了门槛时不是「筛得干净」，是门槛写错：报错且不产出空词表。
#[test]
fn empty_result_fails_without_writing_output() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let output = lx_build(&[
        "filter-vocab",
        "--vocab",
        paths.vocab.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
        "--min-chars",
        "99",
    ]);
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("99"), "{stderr}");
    assert!(!paths.out.exists(), "空结果不该产出输出文件");
}

/// 实验先排除基础库已有文本及非单一显式读音，再按原始计数取有界前缀。
#[test]
fn short_coverage_keeps_attested_explicit_triples_within_budget() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let retained = dir.path().join("base-retained.tsv");
    let unigram = dir.path().join("unigram.tsv");
    std::fs::write(
        &retained,
        "# lx-build vocab v1\n打印机\tda yin ji\t1\t1.000000\t0\n",
    )
    .unwrap();
    let mut vocab = format!(
        "{VOCAB}纸风车\tzhi feng che\t1\t1.000000\t0\n薄荷糖\tbo he tang\t1\t0.600000\t0\n薄荷糖\tbao he tang\t1\t0.400000\t0\n水彩笔\tshui cai bi\t1\t1.000000\t1\n山茶花\tshan cha hua\t1\t1.000000\t0\n"
    );
    let mut counts = String::from("打印机\t80\n纸风车\t80\n薄荷糖\t90\n水彩笔\t90\n山茶花\t19\n");
    let first = char::from_u32(0x5100).unwrap();
    for index in (0..65_536).rev() {
        let second = char::from_u32(0x5200 + index / 256).unwrap();
        let third = char::from_u32(0x5300 + index % 256).unwrap();
        writeln!(vocab, "{first}{second}{third}\ta a a\t1\t1.000000\t0").unwrap();
        writeln!(counts, "{first}{second}{third}\t20").unwrap();
    }
    std::fs::write(&paths.vocab, vocab).unwrap();
    std::fs::write(&unigram, counts).unwrap();
    let summary = run_filter(
        &paths,
        &[
            "--short-coverage-base",
            retained.to_str().unwrap(),
            "--short-coverage-unigram",
            unigram.to_str().unwrap(),
        ],
    );
    assert!(
        summary.contains("short coverage entries: 65536"),
        "{summary}"
    );
    let filtered = std::fs::read_to_string(&paths.out).unwrap();
    assert!(filtered.contains("\n纸风车\t"));
    for excluded in ["打印机", "薄荷糖", "水彩笔", "山茶花"] {
        assert!(!filtered.contains(&format!("\n{excluded}\t")), "{excluded}");
    }
    let last_selected = format!("\n{first}{}{}\t", '\u{52ff}', '\u{53fe}');
    let first_omitted = format!("\n{first}{}{}\t", '\u{52ff}', '\u{53ff}');
    assert!(filtered.contains(&last_selected));
    assert!(!filtered.contains(&first_omitted));
}

/// 表头不对直接报错：领域词表要和 base 词表同格式，不能靠下游猜。
#[test]
fn bad_header_fails() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    std::fs::write(
        &paths.vocab,
        "# lx-build vocab v2\n渊海子平\tyuan hai zi ping\t1\t1.000000\t0\n",
    )
    .unwrap();
    let output = lx_build(&[
        "filter-vocab",
        "--vocab",
        paths.vocab.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
    ]);
    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("expected header"), "{stderr}");
    assert!(!paths.out.exists());
}

/// 先验和不为 1 的非法词表在读入时就报错，不产出文件（校验逻辑与其它 vocab 命令一致）。
#[test]
fn invalid_priors_fail() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    std::fs::write(
        &paths.vocab,
        "# lx-build vocab v1\n渊海子平\tyuan hai zi ping\t100\t0.500000\t0\n",
    )
    .unwrap();
    let output = lx_build(&[
        "filter-vocab",
        "--vocab",
        paths.vocab.to_str().unwrap(),
        "--out",
        paths.out.to_str().unwrap(),
    ]);
    assert!(!output.status.success());
    assert!(!paths.out.exists());
}

/// `--exclude-vocab` 按文本整组剔除另一份词表已有的词（多读音一起走），其余行逐字节不动。
#[test]
fn exclude_vocab_drops_known_texts_with_all_readings() {
    let dir = tempfile::tempdir().unwrap();
    let paths = write_inputs(dir.path());
    let exclude = dir.path().join("base.tsv");
    std::fs::write(
        &exclude,
        "# lx-build vocab v1\n渊海子平\tyuan hai zi ping\t1\t1.000000\t0\n打印机\tda yin ji\t1\t1.000000\t0\n",
    )
    .unwrap();
    run_filter(
        &paths,
        &[
            "--min-chars",
            "1",
            "--exclude-vocab",
            exclude.to_str().unwrap(),
        ],
    );
    let lines = lines_of(&paths.out);
    assert_eq!(
        &lines[1..],
        &[
            "我\two\t900\t1.000000\t0",
            "你好\tni hao\t800\t1.000000\t0",
            "3D打印\tsan di da yin\t600\t1.000000\t0",
            "中国银行北京分行\tzhong guo yin hang bei jing fen hang\t400\t1.000000\t8",
        ]
    );
}
