#![allow(clippy::expect_used, clippy::unwrap_used)]

use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;

use dict::Dictionary;
use format::Container;
use pinyin::syllable_id;
use tempfile::TempDir;

const VOCAB: &str = "# lx-build vocab v1
待\tdai\t1000\t1.0\t8
归\tgui\t800\t1.0\t8
档\tdang\t800\t1.0\t8
归档\tgui dang\t1000\t1.0\t8
代\tdai\t800\t1.0\t0
归挡\tgui dang\t800\t1.0\t0
待归档\tdai gui dang\t100000\t1.0\t8
";

fn core_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .unwrap()
}

fn write_fixture(data: &Path) {
    fs::create_dir_all(data.join("generated")).unwrap();
    fs::create_dir_all(data.join("corpus")).unwrap();
    fs::write(data.join("generated/vocab-base.tsv"), VOCAB).unwrap();
    fs::write(data.join("corpus/wiki.txt"), "待归档\n待归档\n").unwrap();
    fs::write(data.join("corpus/lccc.txt"), "待归档\n").unwrap();
}

fn run_recipe(data: &Path) {
    let output = Command::new("make")
        .current_dir(core_root())
        .args([
            "--no-print-directory",
            "retained-base",
            &format!("DATA={}", data.display()),
            &format!("LXB={}", env!("CARGO_BIN_EXE_lx-build")),
            "PACK_FLAGS=--max-entries 2",
        ])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "make retained-base failed:\n{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

fn slots_from_vocab(path: &Path) -> BTreeSet<(String, Vec<u16>)> {
    fs::read_to_string(path)
        .unwrap()
        .lines()
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .map(|line| {
            let mut fields = line.split('\t');
            let text = fields.next().unwrap().to_owned();
            let key = fields
                .next()
                .unwrap()
                .split_whitespace()
                .map(|syllable| syllable_id(syllable).unwrap())
                .collect();
            (text, key)
        })
        .collect()
}

fn slots_from_lx(path: &Path) -> BTreeSet<(String, Vec<u16>)> {
    let dictionary = Dictionary::from_container(Arc::new(Container::open(path).unwrap())).unwrap();
    dictionary
        .entries()
        .map(|entry| {
            (
                entry.text.to_string(),
                entry.key.iter().map(|syllable| syllable.get()).collect(),
            )
        })
        .collect()
}

#[test]
fn frozen_recipe_counts_and_packs_the_same_members() {
    let temp = TempDir::new().unwrap();
    let data = temp.path().join("data");
    write_fixture(&data);
    run_recipe(&data);

    let frozen = data.join("generated/retained/base/vocab.tsv");
    let final_lx = data.join("out/base-retained.lx");
    assert_eq!(slots_from_vocab(&frozen), slots_from_lx(&final_lx));
    let final_bigrams =
        fs::read_to_string(data.join("generated/retained/base/counts/bigram.tsv")).unwrap();
    assert!(final_bigrams.contains("<s>\t待\t"), "{final_bigrams}");
    assert!(final_bigrams.contains("待\t归档\t"), "{final_bigrams}");
}

#[test]
fn frozen_recipe_is_byte_reproducible() {
    let first = TempDir::new().unwrap();
    let second = TempDir::new().unwrap();
    for data in [first.path().join("data"), second.path().join("data")] {
        write_fixture(&data);
        run_recipe(&data);
    }
    assert_eq!(
        fs::read(first.path().join("data/out/base-retained.lx")).unwrap(),
        fs::read(second.path().join("data/out/base-retained.lx")).unwrap()
    );
}
