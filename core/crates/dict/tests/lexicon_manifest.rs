//! `manifest.json` 受限解析契约：roundtrip、拒绝未知 / 重复 / 缺失字段与危险值。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use dict::{
    LEXICON_MANIFEST_SCHEMA_VERSION, LexiconId, LexiconKind, LexiconManifest, LexiconOrigin,
    ManifestError,
};

const SHA: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

fn manifest_json(file_name: &str) -> String {
    format!(
        r#"{{
  "schema_version": {LEXICON_MANIFEST_SCHEMA_VERSION},
  "id": "base-sample",
  "kind": "base",
  "origin": "bundled",
  "name": "样例词库",
  "license": "MIT",
  "attribution": "Lingxi tests",
  "source": "assets/sample",
  "source_revision": "deadbeef",
  "data_version": "2026-10-21",
  "sha256": "{SHA}",
  "entry_count": 54,
  "file_name": "{file_name}"
}}"#
    )
}

fn parse_ok(text: &str) -> LexiconManifest {
    LexiconManifest::parse(text).unwrap()
}

fn error(text: &str) -> ManifestError {
    LexiconManifest::parse(text).unwrap_err()
}

#[test]
fn roundtrip_is_stable_and_lossless() {
    let manifest = parse_ok(&manifest_json("base.lx"));
    assert_eq!(manifest.schema_version, LEXICON_MANIFEST_SCHEMA_VERSION);
    assert_eq!(manifest.id.as_str(), "base-sample");
    assert_eq!(manifest.kind, LexiconKind::Base);
    assert_eq!(manifest.origin, LexiconOrigin::Bundled);
    assert_eq!(manifest.name, "样例词库");
    assert_eq!(manifest.sha256.as_deref(), Some(SHA));
    assert_eq!(manifest.entry_count, 54);
    assert_eq!(manifest.file_name, "base.lx");

    let serialized = manifest.to_json_string();
    let reparsed = parse_ok(&serialized);
    assert_eq!(reparsed, manifest);
    assert_eq!(reparsed.to_json_string(), serialized);
}

#[test]
fn field_order_is_irrelevant_and_unknown_fields_are_rejected() {
    let shuffled = r#"{"file_name":"x.tsv","entry_count":1,"sha256":"","data_version":"1",
        "source_revision":"","source":"","attribution":"","license":"MIT","name":"n",
        "origin":"learned","kind":"user","id":"user-one","schema_version":1}"#;
    let manifest = parse_ok(shuffled);
    assert_eq!(manifest.origin, LexiconOrigin::Learned);
    assert_eq!(manifest.kind, LexiconKind::User);
    assert_eq!(manifest.sha256, None);

    let extra =
        manifest_json("base.lx").replace("\"entry_count\": 54,", "\"entry_count\": 54, \"x\": 1,");
    assert_eq!(error(&extra), ManifestError::UnknownField("x".to_string()));
}

#[test]
fn rejects_unknown_duplicate_and_missing_fields() {
    let unknown_schema =
        manifest_json("base.lx").replace("schema_version\": 1", "schema_version\": 2");
    assert_eq!(
        error(&unknown_schema),
        ManifestError::UnknownSchema {
            found: 2,
            expected: 1
        }
    );

    let duplicate = manifest_json("base.lx").replace(
        "\"name\": \"样例词库\",",
        "\"name\": \"a\", \"name\": \"b\",",
    );
    assert_eq!(
        error(&duplicate),
        ManifestError::DuplicateField("name".to_string())
    );

    let missing = manifest_json("base.lx").replace("\"license\": \"MIT\",", "");
    assert_eq!(error(&missing), ManifestError::MissingField("license"));

    assert_eq!(error("{}"), ManifestError::MissingField("schema_version"));
    assert_eq!(error("[]"), ManifestError::NotObject);
}

#[test]
fn rejects_wrong_value_kinds_and_syntax() {
    let numeric_name = manifest_json("base.lx").replace("\"name\": \"样例词库\"", "\"name\": 3");
    assert_eq!(
        error(&numeric_name),
        ManifestError::ExpectedString { field: "name" }
    );

    let string_count =
        manifest_json("base.lx").replace("\"entry_count\": 54", "\"entry_count\": \"54\"");
    assert_eq!(
        error(&string_count),
        ManifestError::ExpectedInteger {
            field: "entry_count"
        }
    );

    assert!(matches!(
        error("{\"schema_version\": 1,}"),
        ManifestError::Syntax { .. }
    ));
    assert!(matches!(
        error(&format!("{}\n{{", manifest_json("base.lx"))),
        ManifestError::Syntax { .. }
    ));
    assert!(matches!(
        error(&manifest_json("base.lx").replace("54", "true")),
        ManifestError::Syntax { .. }
    ));
}

#[test]
fn rejects_oversized_strings_and_integer_overflow() {
    let long_name = manifest_json("base.lx").replace("样例词库", &"a".repeat(257));
    assert_eq!(
        error(&long_name),
        ManifestError::FieldTooLong {
            field: "name",
            limit: 256
        }
    );

    let overflow =
        manifest_json("base.lx").replace("\"entry_count\": 54", "\"entry_count\": 4294967296");
    assert_eq!(
        error(&overflow),
        ManifestError::IntegerOverflow {
            field: "entry_count",
            value: 4_294_967_296
        }
    );

    let huge = "a".repeat(dict::MAX_MANIFEST_BYTES + 1);
    assert!(matches!(
        LexiconManifest::parse(&huge),
        Err(ManifestError::TooLarge { .. })
    ));
}

#[test]
fn rejects_nul_and_control_characters() {
    // JSON 里未转义的控制字符（含 NUL）不合法。
    let nul = manifest_json("base.lx").replace("样例词库", "a\u{0}b");
    assert!(matches!(error(&nul), ManifestError::Syntax { .. }));

    // 合法转义的 NUL 进入字符串后由字段校验拒绝。
    let escaped = manifest_json("base.lx").replace("样例词库", "a\\u0000");
    assert!(matches!(error(&escaped), ManifestError::Syntax { .. }));

    let newline = manifest_json("base.lx").replace("样例词库", "a\\nb");
    assert_eq!(
        error(&newline),
        ManifestError::InvalidField {
            field: "name",
            reason: "must not contain control characters (including NUL)"
        }
    );
}

#[test]
fn rejects_unsafe_file_names() {
    for file_name in [
        "../escape.lx",
        "/absolute.lx",
        "nested/data.lx",
        "./data.lx",
        ".hidden.lx",
        "data.json",
        "",
        "a lx",
        "C:\\x.lx",
    ] {
        let result = LexiconManifest::parse(&manifest_json(file_name));
        assert!(result.is_err(), "file_name `{file_name}` must be rejected");
    }

    let traversal = manifest_json("..%2Fescape.lx");
    assert!(LexiconManifest::parse(&traversal).is_err());
}

#[test]
fn rejects_invalid_ids_and_hash() {
    for id in [
        "",
        "UPPER",
        "-leading",
        ".dot",
        "a/b",
        "..",
        "a..b",
        &"a".repeat(65),
    ] {
        let json = manifest_json("base.lx").replace("\"base-sample\"", &format!("\"{id}\""));
        assert!(
            matches!(
                LexiconManifest::parse(&json),
                Err(ManifestError::InvalidId(_))
            ),
            "id `{id}` must be rejected"
        );
    }

    let bad_hash = manifest_json("base.lx").replace(SHA, &"A".repeat(64));
    assert_eq!(
        error(&bad_hash),
        ManifestError::InvalidField {
            field: "sha256",
            reason: "must be 64 lowercase hex characters or empty"
        }
    );

    let short_hash = manifest_json("base.lx").replace(SHA, "abc");
    assert!(matches!(
        error(&short_hash),
        ManifestError::InvalidField {
            field: "sha256",
            ..
        }
    ));
}

#[test]
fn unknown_enum_values_are_rejected() {
    let kind = manifest_json("base.lx").replace("\"kind\": \"base\"", "\"kind\": \"magic\"");
    assert_eq!(
        error(&kind),
        ManifestError::InvalidField {
            field: "kind",
            reason: "unknown lexicon kind"
        }
    );
    let origin =
        manifest_json("base.lx").replace("\"origin\": \"bundled\"", "\"origin\": \"cloud\"");
    assert_eq!(
        error(&origin),
        ManifestError::InvalidField {
            field: "origin",
            reason: "unknown lexicon origin"
        }
    );
}

#[test]
fn id_and_enum_helpers_roundtrip() {
    let id = LexiconId::parse("user-dict.v2").unwrap();
    assert_eq!(id.to_string(), "user-dict.v2");

    for kind in [
        LexiconKind::Base,
        LexiconKind::Domain,
        LexiconKind::User,
        LexiconKind::CodeTable,
    ] {
        assert_eq!(LexiconKind::parse(kind.as_str()), Some(kind));
    }
    for origin in [
        LexiconOrigin::Bundled,
        LexiconOrigin::UserInstalled,
        LexiconOrigin::Learned,
    ] {
        assert_eq!(LexiconOrigin::parse(origin.as_str()), Some(origin));
    }
}

#[test]
fn with_id_revalidates_and_data_path_stays_in_directory() {
    let manifest = parse_ok(&manifest_json("base.lx"));
    let new_id = LexiconId::parse("renamed").unwrap();
    let renamed = manifest.with_id(new_id.clone()).unwrap();
    assert_eq!(renamed.id, new_id);
    assert_eq!(
        renamed.data_path(std::path::Path::new("/tmp/renamed")),
        std::path::Path::new("/tmp/renamed/base.lx")
    );
}
