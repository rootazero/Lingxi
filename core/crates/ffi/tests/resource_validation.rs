#![allow(clippy::unwrap_used, clippy::expect_used)]

use ffi::{
    LX_RESOURCE_KIND_EMOJI, LX_RESOURCE_KIND_ENGLISH, LxBytes, LxStatus, lx_resource_validate_file,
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
