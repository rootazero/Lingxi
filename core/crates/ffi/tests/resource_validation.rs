#![allow(clippy::unwrap_used, clippy::expect_used)]

use ffi::{
    LX_RESOURCE_KIND_EMOJI, LX_RESOURCE_KIND_EMOJI_SEARCH, LX_RESOURCE_KIND_ENGLISH,
    LX_RESOURCE_KIND_LEVELS, LxBytes, LxStatus, lx_resource_validate_file,
};

fn validate(path: &std::path::Path, kind: u32) -> LxStatus {
    let bytes = path.to_str().unwrap().as_bytes();
    // SAFETY: the path bytes remain readable for this synchronous validation call.
    unsafe {
        lx_resource_validate_file(
            kind,
            LxBytes {
                ptr: bytes.as_ptr(),
                len: bytes.len() as u32,
                _pad: 0,
            },
        )
    }
}

#[test]
fn apple_installation_fixture_is_a_valid_dictionary_with_a_mismatched_lm() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../distribution/fixtures/validation/mismatched-lm.lx");
    assert_eq!(validate(&path, ffi::LX_RESOURCE_KIND_LX), LxStatus::Ok);
    assert!(matches!(
        engine::Base::open(&path),
        Err(engine::Error::LmWordCount { lm: 55, dict: 54 })
    ));
}

#[test]
fn search_and_levels_use_their_production_parsers() {
    let root = tempfile::tempdir().unwrap();
    let search = root.path().join("emoji-search.tsv");
    std::fs::write(
        &search,
        format!(
            "{}\ngrinnings\tsmileys\t笑\tgrin\tsmile\t😀\n",
            engine::EMOJI_SEARCH_RESOURCE_HEADER
        ),
    )
    .unwrap();
    assert_eq!(
        validate(&search, LX_RESOURCE_KIND_EMOJI_SEARCH),
        LxStatus::Ok
    );
    std::fs::write(&search, "wrong header\n").unwrap();
    assert_ne!(
        validate(&search, LX_RESOURCE_KIND_EMOJI_SEARCH),
        LxStatus::Ok
    );
    let levels = root.path().join("levels-en.tsv");
    std::fs::write(&levels, "A1\ta\nA2\tb\nB1\tc\nB2\td\nC1\te\nC2\tf\n").unwrap();
    assert_eq!(validate(&levels, LX_RESOURCE_KIND_LEVELS), LxStatus::Ok);
    std::fs::write(&levels, "D1\tinvalid\n").unwrap();
    assert_ne!(validate(&levels, LX_RESOURCE_KIND_LEVELS), LxStatus::Ok);
}

#[test]
fn validated_sidecars_cannot_silently_disable_a_candidate_family() {
    let root = tempfile::tempdir().unwrap();
    let english = root.path().join("english.tsv");
    std::fs::write(
        &english,
        format!(
            "{}\nhello\thello\t9000\tmeasured\ttest\tenglish\n",
            engine::ENGLISH_RESOURCE_HEADER
        ),
    )
    .unwrap();
    assert_eq!(validate(&english, LX_RESOURCE_KIND_ENGLISH), LxStatus::Ok);
    std::fs::write(&english, "invalid\n").unwrap();
    assert_ne!(validate(&english, LX_RESOURCE_KIND_ENGLISH), LxStatus::Ok);
    let emoji = root.path().join("emoji.tsv");
    std::fs::write(&emoji, "# lingxi-emoji-resource-v1 word emoji\n你好\t👋\n").unwrap();
    assert_eq!(validate(&emoji, LX_RESOURCE_KIND_EMOJI), LxStatus::Ok);
    std::fs::write(&emoji, "# lingxi-emoji-resource-v1 word emoji\n").unwrap();
    assert_ne!(validate(&emoji, LX_RESOURCE_KIND_EMOJI), LxStatus::Ok);
    assert_ne!(
        validate(&root.path().join("absent"), LX_RESOURCE_KIND_EMOJI),
        LxStatus::Ok
    );
    assert_eq!(validate(&english, 999), LxStatus::InvalidArgument);
}

#[test]
fn repository_cefr_asset_passes_installation_preflight() {
    let path =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data/levels/levels-en.tsv");
    assert_eq!(validate(&path, LX_RESOURCE_KIND_LEVELS), LxStatus::Ok);
    let table = statistics::LevelTable::parse(&std::fs::read_to_string(path).unwrap()).unwrap();
    assert_eq!(
        table
            .rows()
            .iter()
            .map(|r| (r.level.as_str(), r.total))
            .collect::<Vec<_>>(),
        [
            ("A1", 1084),
            ("A2", 1272),
            ("B1", 2174),
            ("B2", 2490),
            ("C1", 929),
            ("C2", 896)
        ]
    );
}
