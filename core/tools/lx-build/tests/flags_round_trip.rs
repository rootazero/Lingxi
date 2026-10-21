//! 层级位（`FLAG_BASIC` / `FLAG_CATEGORY`）走完 `pack` → `.lx` → `Dictionary` 的往返。
//!
//! 这两位的唯一作用就是在产物里标明「这条词属于哪一层」，所以「写进去的位 == 读回来的位」
//! 是它们的全部契约：`build.rs::push_group` 把 `entry.flags` 原样塞进 `Slot.flags`（裸 u8、
//! 不做掩码），`Dictionary::flags()` 再原样读回。中间任何一环掩码/截断，层级信息就没了。
#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;

const FLAG_AMBIGUOUS: u8 = 0b10;
const FLAG_CATEGORY: u8 = 0b100;
const FLAG_BASIC: u8 = 0b1000;

/// 写一份小词表 + 计数目录：基础层词、类别词、两者兼有、无层级位各一条；计数全 0，
/// 于是裁剪/门槛都碰不到它们（门槛关着），flags 是这里唯一的变量。
fn input(dir: &std::path::Path) -> (std::path::PathBuf, std::path::PathBuf) {
    let vocab = dir.join("vocab.tsv");
    let flags = |bits: u8| bits.to_string();
    std::fs::write(
        &vocab,
        format!(
            "# lx-build vocab v1\n\
             好\thao\t100\t1.000000\t{}\n\
             基础词\tji chu ci\t100\t1.000000\t{}\n\
             类别词\tlei bie ci\t100\t1.000000\t{}\n\
             双层词\tshuang ceng ci\t100\t1.000000\t{}\n",
            flags(0),
            flags(FLAG_BASIC),
            flags(FLAG_CATEGORY),
            flags(FLAG_BASIC | FLAG_CATEGORY),
        ),
    )
    .unwrap();
    let counts = dir.join("counts");
    std::fs::create_dir(&counts).unwrap();
    std::fs::write(counts.join("unigram.tsv"), "").unwrap();
    std::fs::write(counts.join("bigram.tsv"), "").unwrap();
    (vocab, counts)
}

fn pack(dir: &std::path::Path) -> dict::Dictionary {
    let (vocab, counts) = input(dir);
    let out = dir.join("layers.lx");
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--name",
        "layers",
        "--license",
        "MIT",
        // 门槛全关：只让 flags 决定结果，不让门槛把条目先删掉。
        "--ambiguous-min-count",
        "0",
        "--min-category-count",
        "0",
        "--max-entries",
        "0",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    dict::Dictionary::open(&out).unwrap()
}

#[test]
fn layer_flag_bits_survive_pack_and_read_back() {
    let dir = tempfile::tempdir().unwrap();
    let dictionary = pack(dir.path());
    let flags = |text: &str| {
        let entry = dictionary
            .entries()
            .find(|e| e.text == text)
            .unwrap_or_else(|| panic!("{text}"));
        // 走现成 API 读，而不是读 `entries()` 自带的副本。
        dictionary.flags(entry.id).unwrap()
    };
    assert_eq!(flags("好") & (FLAG_BASIC | FLAG_CATEGORY), 0);
    assert_eq!(flags("基础词") & FLAG_BASIC, FLAG_BASIC);
    assert_eq!(flags("基础词") & FLAG_CATEGORY, 0);
    assert_eq!(flags("类别词") & FLAG_CATEGORY, FLAG_CATEGORY);
    assert_eq!(flags("类别词") & FLAG_BASIC, 0);
    assert_eq!(
        flags("双层词") & (FLAG_BASIC | FLAG_CATEGORY),
        FLAG_BASIC | FLAG_CATEGORY
    );
    // 无层级位的词条读回来仍不带层级位（不是「全都打上位」的假阳性）。
    assert_eq!(flags("好"), 0);
}

/// 与推音/多音位共存时不串位：`FLAG_AMBIGUOUS`（bit1）与层级位（bit2/bit3）互不覆盖。
#[test]
fn layer_bits_coexist_with_inferred_bits() {
    let dir = tempfile::tempdir().unwrap();
    let (vocab, counts) = input(dir.path());
    // 追加一条「推音 + 多音 + 基础层」的条目，检查位不互相踩。
    let mut text = std::fs::read_to_string(&vocab).unwrap();
    text.push_str(&format!(
        "推音词\ttui yin ci\t100\t1.000000\t{}\n",
        FLAG_BASIC | FLAG_AMBIGUOUS
    ));
    std::fs::write(&vocab, text).unwrap();
    let out = dir.path().join("layers.lx");
    let output = lx_build(&[
        "pack",
        "--vocab",
        vocab.to_str().unwrap(),
        "--counts",
        counts.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--name",
        "layers",
        "--license",
        "MIT",
        "--ambiguous-min-count",
        "0",
        "--max-entries",
        "0",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let dictionary = dict::Dictionary::open(&out).unwrap();
    let entry = dictionary
        .entries()
        .find(|e| e.text == "推音词")
        .expect("推音词");
    assert_eq!(
        dictionary.flags(entry.id).unwrap(),
        FLAG_BASIC | FLAG_AMBIGUOUS
    );
}
