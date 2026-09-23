#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn lx_build(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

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
        stdout(&output).contains("52 entries"),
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

fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
        .to_str()
        .unwrap()
        .to_string()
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
fn tiny_vocab(dir: &std::path::Path) -> PathBuf {
    let tsv = dir.join("tiny.tsv");
    std::fs::write(
        &tsv,
        "你\tni\t100\n好\thao\t100\n你好\tni hao\t500\n的\tde\t900\n了\tle\t800\n长\tchang\t50\n长\tzhang\t50\n大\tda\t100\n长大\tzhang da\t300\n",
    )
    .unwrap();
    let vocab = dir.join("vocab.tsv");
    let output = lx_build(&[
        "import-tsv",
        "--input",
        tsv.to_str().unwrap(),
        "--out",
        vocab.to_str().unwrap(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    vocab
}

fn tiny_corpus(dir: &std::path::Path) -> PathBuf {
    let corpus = dir.join("corpus.txt");
    std::fs::write(&corpus, "你好的\n你好的\n长大了，你好\n").unwrap();
    corpus
}

#[test]
fn count_writes_unigram_and_bigram_tsv() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let corpus = tiny_corpus(dir.path());
    let out = dir.path().join("counts");
    let output = lx_build(&[
        "count",
        "--vocab",
        vocab.to_str().unwrap(),
        "--corpus",
        corpus.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--min-bigram",
        "1",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let uni = std::fs::read_to_string(out.join("unigram.tsv")).unwrap();
    assert!(uni.contains("你好\t3\n"), "{uni}");
    assert!(uni.contains("长大\t1\n"), "{uni}");
    let bi = std::fs::read_to_string(out.join("bigram.tsv")).unwrap();
    assert!(bi.contains("<s>\t你好\t2\n"), "{bi}");
    assert!(bi.contains("你好\t的\t2\n"), "{bi}");
    assert!(bi.contains("长大\t了\t1\n"), "{bi}");
    let text = stdout(&output);
    assert!(text.contains("pass 2"), "{text}");
    assert!(text.contains("sentences: 3"), "{text}");
}

/// 输出顺序只看文本与次数，不看 id（id 随哈希表迭代顺序变）：两次独立运行必须
/// 产出逐字节相同的文件，因为 `pack` 的构建 id 由这些文件的字节决定。
#[test]
fn count_output_is_byte_reproducible_across_runs() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let corpus = tiny_corpus(dir.path());
    let run = |out: &std::path::Path| {
        let output = lx_build(&[
            "count",
            "--vocab",
            vocab.to_str().unwrap(),
            "--corpus",
            corpus.to_str().unwrap(),
            "--out",
            out.to_str().unwrap(),
            "--min-bigram",
            "1",
        ]);
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    };
    let out_a = dir.path().join("counts-a");
    let out_b = dir.path().join("counts-b");
    run(&out_a);
    run(&out_b);
    let uni_a = std::fs::read(out_a.join("unigram.tsv")).unwrap();
    let uni_b = std::fs::read(out_b.join("unigram.tsv")).unwrap();
    assert_eq!(uni_a, uni_b);
    let bi_a = std::fs::read(out_a.join("bigram.tsv")).unwrap();
    let bi_b = std::fs::read(out_b.join("bigram.tsv")).unwrap();
    assert_eq!(bi_a, bi_b);
}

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

fn pack_tiny(dir: &std::path::Path) -> PathBuf {
    let vocab = tiny_vocab(dir);
    let corpus = tiny_corpus(dir);
    let counts = dir.join("counts");
    let output = lx_build(&[
        "count",
        "--vocab",
        vocab.to_str().unwrap(),
        "--corpus",
        corpus.to_str().unwrap(),
        "--out",
        counts.to_str().unwrap(),
        "--min-bigram",
        "1",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let out = dir.join("tiny.lx");
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--name",
        "tiny",
        "--license",
        "MIT",
        "--attribution",
        "lx-build tests",
        "--source",
        "tiny=1=MIT",
        "--report",
        dir.join("report.md").to_str().unwrap(),
        "--notice",
        dir.join("NOTICE").to_str().unwrap(),
        "--probe",
        "你好",
        "--min-bigram",
        "1",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    out
}

#[test]
fn pack_writes_lx_with_meta_dict_and_lm() {
    let dir = tempfile::tempdir().unwrap();
    let lx = pack_tiny(dir.path());
    let container = lingxi_format::Container::open(&lx).unwrap();
    let tags: Vec<String> = container
        .sections()
        .iter()
        .map(|s| String::from_utf8_lossy(&s.tag).into_owned())
        .collect();
    assert_eq!(
        tags,
        [
            "META", "SYLL", "KEYS", "KIDX", "SLOT", "TEXT", "BOFF", "BSUC", "SSUC"
        ]
    );
    let meta = std::str::from_utf8(container.section(*b"META").unwrap()).unwrap();
    assert!(meta.contains("name = \"tiny\"\n"), "{meta}");
    assert!(meta.contains("\"lambda\" = \"0.8\"\n"), "{meta}");
    assert!(
        meta.contains("[[sources]]\nname = \"tiny\"\nversion = \"1\"\nlicense = \"MIT\"\n"),
        "{meta}"
    );
    let base = lingxi_engine::Base::open(&lx).unwrap();
    assert_eq!(base.dict.len(), 9);
    let lm = base.lm.unwrap();
    assert_eq!(lm.word_count(), 9);
    let nihao = base.dict.entries().find(|e| e.text == "你好").unwrap().id;
    let de = base.dict.entries().find(|e| e.text == "的").unwrap().id;
    assert!(lm.bigram(nihao, de).is_some());
    assert!(lm.start_bigram(nihao).is_some());
    let report = std::fs::read_to_string(dir.path().join("report.md")).unwrap();
    assert!(report.contains("| META |"), "{report}");
    assert!(report.contains("你好"), "{report}");
    let notice = std::fs::read_to_string(dir.path().join("NOTICE")).unwrap();
    assert!(notice.contains("tiny 1 (MIT)"), "{notice}");
}

#[test]
fn pack_is_deterministic_and_query_reads_it() {
    let dir = tempfile::tempdir().unwrap();
    let first = std::fs::read(pack_tiny(dir.path())).unwrap();
    let dir2 = tempfile::tempdir().unwrap();
    let second = std::fs::read(pack_tiny(dir2.path())).unwrap();
    assert_eq!(first, second);

    // 同样的 vocab/counts，只改一个参数（lambda），构建 id 必须变。
    let lambda_out = dir.path().join("tiny-lambda.lx");
    let output = lx_build(&[
        "pack",
        "--vocab",
        dir.path().join("vocab.tsv").to_str().unwrap(),
        "--counts",
        dir.path().join("counts").to_str().unwrap(),
        "--out",
        lambda_out.to_str().unwrap(),
        "--name",
        "tiny",
        "--license",
        "MIT",
        "--attribution",
        "lx-build tests",
        "--source",
        "tiny=1=MIT",
        "--min-bigram",
        "1",
        "--lambda",
        "0.5",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let build_id_of = |bytes: &[u8]| {
        lingxi_format::Container::from_vec(bytes.to_vec())
            .unwrap()
            .header()
            .build_id
            .get()
    };
    let with_different_lambda = std::fs::read(&lambda_out).unwrap();
    assert_ne!(
        build_id_of(&first),
        build_id_of(&with_different_lambda),
        "different --lambda must change the build id"
    );

    let lingxi = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .arg("report")
        .arg(dir.path().join("tiny.lx"))
        .args(["--word", "你好", "--top", "3"])
        .output()
        .unwrap();
    assert!(
        lingxi.status.success(),
        "{}",
        String::from_utf8_lossy(&lingxi.stderr)
    );
    let text = stdout(&lingxi);
    assert!(text.contains("name = \"tiny\""), "{text}");
    assert!(text.contains("的"), "{text}");
}

#[test]
fn pack_refuses_missing_counts() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        dir.path().join("nope").to_str().unwrap(),
        "--out",
        dir.path().join("x.lx").to_str().unwrap(),
        "--name",
        "x",
        "--license",
        "MIT",
    ]);
    assert!(!output.status.success());
}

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

fn keys_with(dir: &std::path::Path, input: &str, extra: &[&str], name: &str) -> (Output, String) {
    let vocab = tiny_vocab(dir);
    let src = dir.join(format!("{name}.txt"));
    std::fs::write(&src, input).unwrap();
    let out = dir.join(format!("{name}.tsv"));
    let mut args = vec![
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        src.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ];
    args.extend_from_slice(extra);
    let output = lx_build(&args);
    let text = std::fs::read_to_string(&out).unwrap_or_default();
    (output, text)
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
