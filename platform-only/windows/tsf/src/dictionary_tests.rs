use crate::dictionary::base_path;
use std::path::Path;

const MANIFEST: &str = r#"{"schema_version":1,"release_id":"2026.11.22.082604","default_resource_ids":["local-base","domain"],"resources":[{"id":"local-base","kind":"base","filename":"base.lx","format_version":1},{"id":"domain","kind":"extension","filename":"domain.lx","format_version":1}]}"#;

#[test]
fn resolves_only_the_default_base_in_the_active_release() {
    let base = base_path(Path::new("dict"), "2026.11.22.082604", MANIFEST).unwrap();
    assert_eq!(
        base,
        Path::new("dict/base/official/2026.11.22.082604/base.lx")
    );
}

#[test]
fn rejects_cross_release_ambiguous_and_nonlocal_paths() {
    let root = Path::new("dict");
    assert!(base_path(root, "2026.11.23.100000", MANIFEST).is_none());
    for filename in [
        "../base.lx",
        "link/base.lx",
        "C:base.lx",
        "CON.lx",
        "base.lx.",
    ] {
        assert!(base_path(
            root,
            "2026.11.22.082604",
            &MANIFEST.replace("base.lx", filename)
        )
        .is_none());
    }
    assert!(base_path(
        root,
        "2026.11.22.082604",
        &MANIFEST.replace("extension", "base")
    )
    .is_none());
    assert!(base_path(
        root,
        "2026.11.22.082604",
        &MANIFEST.replace("[\"local-base\",\"domain\"]", "[\"domain\"]")
    )
    .is_none());
}
