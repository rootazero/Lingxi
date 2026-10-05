#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;
use std::process::Command;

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
