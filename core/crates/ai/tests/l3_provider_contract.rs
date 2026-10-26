#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l3_contract::*;
use format::ai_contract::digest;

fn response() -> L3ProviderResponse {
    L3ProviderResponse {
        schema_version: 1,
        correction_kind: CorrectionKind::TypoOnly,
        expected_utf8_digest: digest("我在这理。".as_bytes()),
        replacement_text: "我在这里。".into(),
        edits: vec![LocalEdit {
            relative_utf16_start: 3,
            relative_utf16_end: 4,
            expected_text: "理".into(),
            replacement_text: "里".into(),
        }],
    }
}
#[test]
fn exact_reconstruction_rejects_an_unreported_full_text_patch() {
    let r = response();
    r.validate_against("我在这理。").unwrap();
    let mut patch = r.clone();
    patch.replacement_text = "你在这里。".into();
    assert!(patch.validate_against("我在这理。").is_err());
    patch.replacement_text = "我在这里！".into();
    assert!(patch.validate_against("我在这理。").is_err());
    patch.replacement_text = "我在这里。追加".into();
    assert!(patch.validate_against("我在这理。").is_err());
    let mut wrong = r;
    wrong.expected_utf8_digest = digest(b"other");
    assert!(wrong.validate_against("我在这理。").is_err());
}
#[test]
fn edits_must_be_one_or_two_ordered_nonoverlapping_single_han_changes() {
    let r = response();
    let mutations: Vec<fn(&mut L3ProviderResponse)> = vec![
        |r| r.edits.clear(),
        |r| r.edits = vec![r.edits[0].clone(); 3],
        |r| r.edits.push(r.edits[0].clone()),
        |r| r.edits[0].expected_text = "这理".into(),
        |r| r.edits[0].replacement_text = "里子".into(),
        |r| r.edits[0].replacement_text = "a".into(),
        |r| r.edits[0].replacement_text = "。".into(),
        |r| r.edits[0].replacement_text = "理".into(),
        |r| r.edits[0].relative_utf16_start = 2,
        |r| r.edits[0].relative_utf16_end = u64::MAX,
        |r| r.edits[0].relative_utf16_start = 30,
        |r| r.schema_version = 2,
    ];
    for change in mutations {
        let mut bad = r.clone();
        change(&mut bad);
        assert!(bad.validate_against("我在这理。").is_err());
    }
    let mut two = r;
    two.replacement_text = "我再这里。".into();
    two.edits.insert(
        0,
        LocalEdit {
            relative_utf16_start: 1,
            relative_utf16_end: 2,
            expected_text: "在".into(),
            replacement_text: "再".into(),
        },
    );
    two.validate_against("我在这理。").unwrap();
    two.edits.reverse();
    assert!(two.validate_against("我在这理。").is_err());
}
#[test]
fn all_unicode_control_characters_including_newline_tab_are_rejected() {
    // Enumerate the Unicode control property rather than only testing NUL.
    for c in (0..=0x10ffff)
        .filter_map(char::from_u32)
        .filter(|c| c.is_control())
    {
        let text = format!("我{c}理");
        let request = L3ProviderRequest {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_utf8_digest: digest(text.as_bytes()),
            sentence_length_scalars: 3,
            expected_text: text.clone(),
            provider_scope: L3ProviderScope::CloudAuto,
        };
        assert!(request.validate().is_err(), "accepted U+{:04X}", c as u32);
        let mut r = response();
        r.replacement_text = text;
        assert!(r.validate_shape().is_err());
    }
}
#[test]
fn provider_scope_kind_and_mode_have_closed_explicit_wire_values() {
    for scope in [L3ProviderScope::CloudAuto, L3ProviderScope::CloudAuto] {
        assert_eq!(
            L3ProviderScope::from_wire(scope.wire_value()).unwrap(),
            scope
        );
    }
    assert_eq!(
        CorrectionKind::from_wire("typo_only").unwrap(),
        CorrectionKind::TypoOnly
    );
    for value in ["rewrite", "rank", "continuation", "", "TypoOnly"] {
        assert!(CorrectionKind::from_wire(value).is_err());
        assert!(L3ProviderScope::from_wire(value).is_err());
    }
    assert!(
        L3ProviderScope::from_wire("cloud-l2-v1:composition.keys,composition.candidates,context")
            .is_err()
    );
    assert!(ai::l2_contract::AssociationMode::from_wire("enabled ").is_err());
    assert!(ai::l2_contract::AssociationKind::from_wire("continuation").is_err());
}
#[test]
fn sentence_scalar_and_utf8_bounds_and_surrogate_boundaries_are_independent() {
    let make = |text: String| L3ProviderRequest {
        schema_version: 1,
        correction_kind: CorrectionKind::TypoOnly,
        expected_utf8_digest: digest(text.as_bytes()),
        sentence_length_scalars: text.chars().count() as u32,
        expected_text: text,
        provider_scope: L3ProviderScope::CloudAuto,
    };
    make("𠀀".repeat(1024)).validate().unwrap();
    assert!(make("𠀀".repeat(1025)).validate().is_err());
    assert!(make(String::new()).validate().is_err());
    let mut r = response();
    r.expected_utf8_digest = digest("😀理。".as_bytes());
    r.replacement_text = "😀里。".into();
    r.edits[0].relative_utf16_start = 2;
    r.edits[0].relative_utf16_end = 3;
    r.validate_against("😀理。").unwrap();
    r.edits[0].relative_utf16_start = 1;
    r.edits[0].relative_utf16_end = 2;
    assert!(
        r.validate_against("😀理。").is_err(),
        "cannot split a surrogate pair"
    );
}
