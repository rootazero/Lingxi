#![allow(dead_code, clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

pub fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

pub fn lx_build(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(args)
        .output()
        .unwrap()
}

pub fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

pub fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
        .to_str()
        .unwrap()
        .to_string()
}

pub fn tiny_vocab(dir: &std::path::Path) -> PathBuf {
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

pub fn tiny_corpus(dir: &std::path::Path) -> PathBuf {
    let corpus = dir.join("corpus.txt");
    std::fs::write(&corpus, "你好的\n你好的\n长大了，你好\n").unwrap();
    corpus
}

pub fn pack_tiny(dir: &std::path::Path) -> PathBuf {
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

pub fn keys_with(
    dir: &std::path::Path,
    input: &str,
    extra: &[&str],
    name: &str,
) -> (Output, String) {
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
