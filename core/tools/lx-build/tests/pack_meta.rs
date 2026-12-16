//! `pack` 的 META 显示名/描述、类别词计数门槛，以及 `FLAG_CATEGORY` 落盘后还能读回。
#![allow(clippy::unwrap_used, clippy::expect_used)]
mod common;
use common::*;
use std::sync::Arc;

const FLAG_CATEGORY: u8 = 0b100;

/// 写一份带类别词的小词表 + 计数目录：类别词「直播」计数 9、「带货」计数 1，
/// 非类别词「吧」不在计数表里（原始计数 0）。
fn tiny_category_input(dir: &std::path::Path) -> (std::path::PathBuf, std::path::PathBuf) {
    let vocab = dir.join("vocab.tsv");
    std::fs::write(
        &vocab,
        "# lx-build vocab v1\n\
         好\thao\t100\t1.000000\t0\n\
         吧\tba\t100\t1.000000\t0\n\
         直播\tzhi bo\t100\t1.000000\t4\n\
         带货\tdai huo\t100\t1.000000\t5\n",
    )
    .unwrap();
    let counts = dir.join("counts");
    std::fs::create_dir(&counts).unwrap();
    std::fs::write(counts.join("unigram.tsv"), "好\t10\n直播\t9\n带货\t1\n").unwrap();
    std::fs::write(counts.join("bigram.tsv"), "").unwrap();
    (vocab, counts)
}

/// 打包 + 读回词库；返回 (out.lx 路径, 打开的词库)。
fn pack_and_open(dir: &std::path::Path, extra: &[&str]) -> (std::path::PathBuf, dict::Dictionary) {
    let (vocab, counts) = tiny_category_input(dir);
    let out = dir.join("tiny.lx");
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
        "category",
        "--license",
        "MIT AND Unicode-3.0",
        "--display-name",
        "类别词库",
        "--description",
        "领域与类别词，数据层暂不加载",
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
    let container = Arc::new(format::Container::open(&out).unwrap());
    let dict = dict::Dictionary::from_container(container).unwrap();
    (out, dict)
}

#[test]
fn meta_carries_chinese_display_name_and_description() {
    let dir = tempfile::tempdir().unwrap();
    let (lx, _dict) = pack_and_open(dir.path(), &[]);
    let container = format::Container::open(&lx).unwrap();
    let raw = std::str::from_utf8(container.section(*b"META").unwrap()).unwrap();
    assert!(raw.contains("display_name = \"类别词库\"\n"), "{raw}");
    assert!(
        raw.contains("description = \"领域与类别词，数据层暂不加载\"\n"),
        "{raw}"
    );
    let meta = format::Meta::from_toml(raw).unwrap();
    assert_eq!(meta.name, "category");
    assert_eq!(meta.display_name.as_deref(), Some("类别词库"));
    assert_eq!(
        meta.description.as_deref(),
        Some("领域与类别词，数据层暂不加载")
    );
    // 阈值参数进了 params，改门槛会改 build id。
    assert!(
        meta.params
            .iter()
            .any(|(k, v)| k == "min_category_count" && v == "0"),
        "{:?}",
        meta.params
    );
}

#[test]
fn category_threshold_drops_only_low_count_category_words() {
    let dir = tempfile::tempdir().unwrap();
    let (_lx, dict) = pack_and_open(dir.path(), &["--min-category-count", "5"]);
    let texts: Vec<&str> = dict.entries().map(|e| e.text).collect();
    assert!(texts.contains(&"直播"), "{texts:?}");
    assert!(!texts.contains(&"带货"), "{texts:?}");
    // 非类别词不受门槛影响：原始计数为 0 也留下。
    assert!(texts.contains(&"吧"), "{texts:?}");

    let report = std::fs::read_to_string(dir.path().join("report.md")).unwrap();
    assert!(
        report.contains("dropped category words (raw count below threshold): 1"),
        "{report}"
    );
}

#[test]
fn flag_category_bit_survives_into_the_lx_and_reads_back() {
    let dir = tempfile::tempdir().unwrap();
    let (_lx, dict) = pack_and_open(dir.path(), &[]);
    let flags_of = |text: &str| {
        dict.entries()
            .find(|e| e.text == text)
            .unwrap_or_else(|| panic!("{text}"))
            .flags
    };
    assert_eq!(flags_of("直播") & FLAG_CATEGORY, FLAG_CATEGORY);
    assert_eq!(flags_of("带货") & FLAG_CATEGORY, FLAG_CATEGORY);
    assert_eq!(flags_of("好") & FLAG_CATEGORY, 0);
    assert_eq!(flags_of("吧") & FLAG_CATEGORY, 0);
}

fn logp_of(dict: &dict::Dictionary, text: &str) -> f32 {
    dict.entries().find(|e| e.text == text).unwrap().logp
}

/// 扩展词库共用基础词库的分母：`--logp-total-out` 写出本包分母，`--logp-total-from`
/// 读回后整体换分母，每个词条的 logp 平移 ln(新分母/旧分母)，分母也记进 META params。
#[test]
fn logp_total_round_trips_between_packs() {
    let base_dir = tempfile::tempdir().unwrap();
    let total_path = base_dir.path().join("logp-total.txt");
    let (_lx, own) = pack_and_open(
        base_dir.path(),
        &[
            "--max-successors",
            "0",
            "--logp-total-out",
            total_path.to_str().unwrap(),
        ],
    );
    let total: f64 = std::fs::read_to_string(&total_path)
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    assert!(total.is_finite() && total > 0.0, "{total}");

    let shared_dir = tempfile::tempdir().unwrap();
    let shared_total = shared_dir.path().join("shared-total.txt");
    std::fs::write(&shared_total, format!("{}\n", total * 2f64.exp())).unwrap();
    let (lx, shared) = pack_and_open(
        shared_dir.path(),
        &[
            "--max-successors",
            "0",
            "--logp-total-from",
            shared_total.to_str().unwrap(),
        ],
    );
    for text in ["好", "直播", "带货"] {
        let shift = logp_of(&own, text) - logp_of(&shared, text);
        assert!((shift - 2.0).abs() < 0.01, "{text}: shift {shift}");
    }
    let container = format::Container::open(&lx).unwrap();
    let meta =
        format::Meta::from_toml(std::str::from_utf8(container.section(*b"META").unwrap()).unwrap())
            .unwrap();
    assert!(
        meta.params.iter().any(|(k, _)| k == "logp_total"),
        "{:?}",
        meta.params
    );
}

/// 分母只给不带语言模型的扩展词库用；文件内容不是正的有限数就拒绝。
#[test]
fn logp_total_from_rejects_language_models_and_bad_values() {
    let dir = tempfile::tempdir().unwrap();
    let (vocab, counts) = tiny_category_input(dir.path());
    let total = dir.path().join("total.txt");
    let pack = |total_text: &str, successors: &str| {
        std::fs::write(&total, total_text).unwrap();
        let output = lx_build(&[
            "pack",
            "--vocab",
            vocab.to_str().unwrap(),
            "--counts",
            counts.to_str().unwrap(),
            "--out",
            dir.path().join("x.lx").to_str().unwrap(),
            "--name",
            "x",
            "--license",
            "MIT",
            "--max-successors",
            successors,
            "--logp-total-from",
            total.to_str().unwrap(),
        ]);
        (
            output.status.success(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    };
    let (ok, stderr) = pack("1000\n", "512");
    assert!(
        !ok && stderr.contains("requires --max-successors 0"),
        "{stderr}"
    );
    for bad in ["0", "-5", "nan", "inf", "abc", ""] {
        let (ok, stderr) = pack(bad, "0");
        assert!(!ok && stderr.contains("positive finite"), "{bad}: {stderr}");
    }
    assert!(pack("1000\n", "0").0);
}
