#![allow(clippy::expect_used, clippy::unwrap_used)]

use std::fs;
use std::path::Path;
use std::process::{Command, Output};

use tempfile::TempDir;

const VOCAB: &str = "# lx-build vocab v1
行\txing\t100\t0.75\t1
行\thang\t100\t0.25\t2
短\tduan\t30\t1.0\t0
短语\tduan yu\t40\t1.0\t0
";
const RETAINED_VOCAB: &str = "# lx-build vocab v1
短\tduan\t30\t1.0\t0
短语\tduan yu\t40\t1.0\t0
行\thang\t100\t0.25\t2
行\txing\t100\t0.75\t1
";

fn run_pack(vocab: &Path, counts: &Path, output: &Path, retained: Option<&Path>) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_lx-build"));
    command.args([
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        output.to_str().unwrap(),
        "--name",
        "retained-vocab-test",
        "--license",
        "test",
        "--kappa",
        "100",
        "--max-entries",
        "0",
        "--ambiguous-min-count",
        "0",
        "--min-category-count",
        "0",
        "--min-bigram",
        "1",
    ]);
    if let Some(retained) = retained {
        command.args(["--retained-vocab-out", retained.to_str().unwrap()]);
    }
    command.output().expect("run lx-build pack")
}

fn fixture() -> (TempDir, std::path::PathBuf, std::path::PathBuf) {
    let temp = TempDir::new().unwrap();
    let vocab = temp.path().join("vocab.tsv");
    let counts = temp.path().join("counts");
    fs::create_dir(&counts).unwrap();
    fs::write(&vocab, VOCAB).unwrap();
    fs::write(counts.join("unigram.tsv"), "").unwrap();
    fs::write(counts.join("bigram.tsv"), "").unwrap();
    (temp, vocab, counts)
}

#[test]
fn partially_retained_readings_remain_a_valid_count_input() {
    let (temp, vocab, counts) = fixture();
    fs::write(
        &vocab,
        "# lx-build vocab v1\n行行行\txing xing xing\t100\t0.9\t0\n行行行\thang hang hang\t100\t0.1\t0\n",
    )
    .unwrap();
    let retained = temp.path().join("retained.tsv");
    let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(["pack", "--vocab"])
        .arg(&vocab)
        .arg("--counts")
        .arg(&counts)
        .arg("--out")
        .arg(temp.path().join("base.lx"))
        .args([
            "--name",
            "partial",
            "--license",
            "test",
            "--max-entries",
            "1",
            "--ambiguous-min-count",
            "0",
        ])
        .arg("--retained-vocab-out")
        .arg(&retained)
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let text = fs::read_to_string(&retained).unwrap();
    let fields: Vec<_> = text.lines().nth(1).unwrap().split('\t').collect();
    assert_eq!(fields[3].parse::<f32>().unwrap(), 1.0);
    let corpus = temp.path().join("corpus.txt");
    fs::write(&corpus, "行\n行\n").unwrap();
    let count = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .arg("count")
        .arg("--vocab")
        .arg(&retained)
        .arg("--corpus")
        .arg(&corpus)
        .arg("--out")
        .arg(temp.path().join("final-counts"))
        .output()
        .unwrap();
    assert!(
        count.status.success(),
        "{}",
        String::from_utf8_lossy(&count.stderr)
    );
}

#[test]
fn report_and_notice_cannot_overwrite_retained_vocabulary() {
    for option in ["--report", "--notice"] {
        let (temp, vocab, counts) = fixture();
        let retained = temp.path().join("retained.tsv");
        let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
            .args(["pack", "--vocab"])
            .arg(&vocab)
            .arg("--counts")
            .arg(&counts)
            .arg("--out")
            .arg(temp.path().join("base.lx"))
            .args(["--name", "aliases", "--license", "test"])
            .arg("--retained-vocab-out")
            .arg(&retained)
            .arg(option)
            .arg(&retained)
            .output()
            .unwrap();
        assert!(
            !result.status.success(),
            "{option} must not destroy the frozen TSV"
        );
        assert!(!retained.exists());
    }
}

#[test]
fn missing_parent_dotdot_alias_cannot_overwrite_retained_vocabulary() {
    for option in ["--report", "--notice"] {
        let (temp, vocab, counts) = fixture();
        let retained = temp.path().join("new/sub/../retained.tsv");
        let alias = temp.path().join("new/retained.tsv");
        let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
            .args(["pack", "--vocab"])
            .arg(&vocab)
            .arg("--counts")
            .arg(&counts)
            .arg("--out")
            .arg(temp.path().join("base.lx"))
            .args(["--name", "missing-parent", "--license", "test"])
            .arg("--retained-vocab-out")
            .arg(&retained)
            .arg(option)
            .arg(&alias)
            .output()
            .unwrap();
        assert!(
            !result.status.success(),
            "{option} must not alias a normalized output"
        );
        assert!(!alias.exists());
    }
}

#[test]
fn exports_exact_retained_members_and_original_metadata() {
    let (temp, vocab, counts) = fixture();
    let output = temp.path().join("base.lx");
    let retained = temp.path().join("retained.tsv");
    let result = run_pack(&vocab, &counts, &output, Some(&retained));
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(fs::read_to_string(&retained).unwrap(), RETAINED_VOCAB);
}

#[test]
fn export_is_deterministic_and_does_not_change_pack_bytes() {
    let (temp, vocab, counts) = fixture();
    let without_export = temp.path().join("without.lx");
    let with_export = temp.path().join("with.lx");
    let retained = temp.path().join("retained.tsv");
    assert!(
        run_pack(&vocab, &counts, &without_export, None)
            .status
            .success()
    );
    assert!(
        run_pack(&vocab, &counts, &with_export, Some(&retained))
            .status
            .success()
    );
    assert_eq!(
        fs::read(without_export).unwrap(),
        fs::read(with_export).unwrap()
    );
}

#[test]
fn refuses_export_over_input_or_main_output() {
    let (temp, vocab, counts) = fixture();
    let output = temp.path().join("base.lx");
    let original = fs::read(&vocab).unwrap();
    let input_alias = run_pack(&vocab, &counts, &output, Some(&vocab));
    assert!(!input_alias.status.success());
    assert_eq!(fs::read(&vocab).unwrap(), original);

    let main_alias = run_pack(&vocab, &counts, &output, Some(&output));
    assert!(!main_alias.status.success());
    assert!(!output.exists());
}

#[test]
fn refuses_hard_link_aliases_without_changing_sources() {
    let (temp, vocab, counts) = fixture();
    let output = temp.path().join("base.lx");
    let retained_input_alias = temp.path().join("retained-input-alias.tsv");
    fs::hard_link(&vocab, &retained_input_alias).unwrap();
    let input_before = fs::read(&vocab).unwrap();
    let input_alias_result = run_pack(&vocab, &counts, &output, Some(&retained_input_alias));
    assert!(!input_alias_result.status.success());
    assert_eq!(fs::read(&vocab).unwrap(), input_before);

    let retained_output_alias = temp.path().join("retained-output-alias.tsv");
    fs::write(&output, b"sentinel").unwrap();
    fs::hard_link(&output, &retained_output_alias).unwrap();
    let output_before = fs::read(&output).unwrap();
    let output_alias_result = run_pack(&vocab, &counts, &output, Some(&retained_output_alias));
    assert!(!output_alias_result.status.success());
    assert_eq!(fs::read(&output).unwrap(), output_before);
}

#[test]
fn refuses_unrelated_hard_link_and_count_aliases() {
    let (temp, vocab, counts) = fixture();
    let output = temp.path().join("base.lx");
    let victim = temp.path().join("victim.txt");
    let retained_victim_alias = temp.path().join("retained-victim.tsv");
    fs::write(&victim, b"victim").unwrap();
    fs::hard_link(&victim, &retained_victim_alias).unwrap();
    let victim_before = fs::read(&victim).unwrap();
    let victim_result = run_pack(&vocab, &counts, &output, Some(&retained_victim_alias));
    assert!(!victim_result.status.success());
    assert_eq!(fs::read(&victim).unwrap(), victim_before);

    let unigram = counts.join("unigram.tsv");
    let retained_unigram_alias = temp.path().join("retained-unigram.tsv");
    fs::hard_link(&unigram, &retained_unigram_alias).unwrap();
    let unigram_before = fs::read(&unigram).unwrap();
    let count_result = run_pack(&vocab, &counts, &output, Some(&retained_unigram_alias));
    assert!(!count_result.status.success());
    assert_eq!(fs::read(&unigram).unwrap(), unigram_before);
}

#[cfg(unix)]
#[test]
fn refuses_symbolic_link_destination() {
    let (temp, vocab, counts) = fixture();
    let output = temp.path().join("base.lx");
    let victim = temp.path().join("symlink-victim.txt");
    let retained_link = temp.path().join("retained-link.tsv");
    fs::write(&victim, b"victim").unwrap();
    std::os::unix::fs::symlink(&victim, &retained_link).unwrap();
    let result = run_pack(&vocab, &counts, &output, Some(&retained_link));
    assert!(!result.status.success());
    assert_eq!(fs::read(&victim).unwrap(), b"victim");
}
