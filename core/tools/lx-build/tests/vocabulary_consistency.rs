#![allow(clippy::expect_used, clippy::unwrap_used)]

use std::collections::BTreeSet;
use std::fs;
use std::path::Path;
use std::process::Command;

use engine::Base;
use tempfile::TempDir;

const VOCAB_HEADER: &str = "# lx-build vocab v1";
const FULL_VOCAB: &str = "# lx-build vocab v1
待\tdai\t1000\t1.0\t0
归\tgui\t800\t1.0\t0
档\tdang\t800\t1.0\t0
归档\tgui dang\t1000\t1.0\t0
代\tdai\t800\t1.0\t0
归挡\tgui dang\t800\t1.0\t0
待归档\tdai gui dang\t100000\t1.0\t0
";
const SHORT_VOCAB: &str = "# lx-build vocab v1
待\tdai\t1000\t1.0\t0
归\tgui\t800\t1.0\t0
档\tdang\t800\t1.0\t0
归档\tgui dang\t1000\t1.0\t0
代\tdai\t800\t1.0\t0
归挡\tgui dang\t800\t1.0\t0
";

fn run_build(args: &[&Path]) {
    let mut command = Command::new(env!("CARGO_BIN_EXE_lx-build"));
    for arg in args {
        command.arg(arg);
    }
    let output = command.output().expect("run lx-build");
    assert!(
        output.status.success(),
        "lx-build failed: {}\n{}",
        output.status,
        String::from_utf8_lossy(&output.stderr)
    );
}

fn run_count(vocab: &Path, corpus: &Path, out: &Path) {
    run_build(&[
        Path::new("count"),
        Path::new("--vocab"),
        vocab,
        Path::new("--corpus"),
        corpus,
        Path::new("--out"),
        out,
        Path::new("--passes"),
        Path::new("2"),
        Path::new("--kappa"),
        Path::new("1"),
        Path::new("--min-bigram"),
        Path::new("1"),
    ]);
}

fn run_pack(vocab: &Path, counts: &Path, out: &Path, max_entries: &str) {
    run_build(&[
        Path::new("pack"),
        Path::new("--vocab"),
        vocab,
        Path::new("--counts"),
        counts,
        Path::new("--out"),
        out,
        Path::new("--name"),
        Path::new("consistency-test"),
        Path::new("--license"),
        Path::new("test"),
        Path::new("--lambda"),
        Path::new("0.8"),
        Path::new("--kappa"),
        Path::new("100"),
        Path::new("--min-bigram"),
        Path::new("1"),
        Path::new("--max-successors"),
        Path::new("256"),
        Path::new("--max-entries"),
        Path::new(max_entries),
        Path::new("--ambiguous-min-count"),
        Path::new("0"),
        Path::new("--min-category-count"),
        Path::new("0"),
    ]);
}

fn dictionary_words(path: &Path) -> BTreeSet<String> {
    Base::open(path)
        .expect("open packed dictionary")
        .dict
        .entries()
        .map(|entry| entry.text.to_string())
        .collect()
}

fn word_id(path: &Path, text: &str) -> u32 {
    Base::open(path)
        .expect("open packed dictionary")
        .dict
        .entries()
        .find(|entry| entry.text == text)
        .map(|entry| entry.id)
        .expect("word exists in packed dictionary")
}

#[test]
fn counting_the_retained_vocab_restores_composition_evidence() {
    let temp = TempDir::new().unwrap();
    let full_vocab = temp.path().join("full.tsv");
    let short_vocab = temp.path().join("short.tsv");
    let corpus = temp.path().join("corpus.txt");
    let old_counts = temp.path().join("old-counts");
    let new_counts = temp.path().join("new-counts");
    let old_lx = temp.path().join("old.lx");
    let new_lx = temp.path().join("new.lx");

    fs::write(&full_vocab, FULL_VOCAB).unwrap();
    fs::write(&short_vocab, SHORT_VOCAB).unwrap();
    fs::write(&corpus, "待归档\n".repeat(12)).unwrap();

    run_count(&full_vocab, &corpus, &old_counts);
    run_count(&short_vocab, &corpus, &new_counts);
    run_pack(&full_vocab, &old_counts, &old_lx, "2");
    run_pack(&short_vocab, &new_counts, &new_lx, "0");

    let old_words = dictionary_words(&old_lx);
    let new_words = dictionary_words(&new_lx);
    let expected: BTreeSet<String> = ["待", "归", "档", "归档", "代", "归挡"]
        .into_iter()
        .map(String::from)
        .collect();
    assert_eq!(old_words, expected);
    assert_eq!(new_words, expected);

    let old = Base::open(&old_lx).unwrap();
    let new = Base::open(&new_lx).unwrap();
    let old_wait = word_id(&old_lx, "待");
    let old_archive = word_id(&old_lx, "归档");
    let new_wait = word_id(&new_lx, "待");
    let new_archive = word_id(&new_lx, "归档");
    let old_lm = old.lm.as_ref().expect("old route has an LM");
    let new_lm = new.lm.as_ref().expect("new route has an LM");

    assert!(old_lm.start_bigram(old_wait).is_none());
    assert!(old_lm.bigram(old_wait, old_archive).is_none());
    assert!(new_lm.start_bigram(new_wait).is_some());
    assert!(new_lm.bigram(new_wait, new_archive).is_some());

    let old_bigram = fs::read_to_string(old_counts.join("bigram.tsv")).unwrap();
    let new_bigram = fs::read_to_string(new_counts.join("bigram.tsv")).unwrap();
    assert!(
        !old_bigram
            .lines()
            .any(|line| line.starts_with("待\t归档\t"))
    );
    assert!(
        new_bigram
            .lines()
            .any(|line| line.starts_with("待\t归档\t"))
    );
}

#[test]
fn fixture_vocab_has_the_expected_header() {
    assert!(FULL_VOCAB.starts_with(VOCAB_HEADER));
    assert!(SHORT_VOCAB.starts_with(VOCAB_HEADER));
}
