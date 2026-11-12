#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{EMOJI_SEARCH_RESOURCE_HEADER, EmojiSearchIndex};
#[test]
fn official_optional_language_and_alias_fields_are_valid() {
    let text = format!("{EMOJI_SEARCH_RESOURCE_HEADER}\nen-only\temoji\t\tface\t\t😀\n");
    assert!(EmojiSearchIndex::parse(&text).is_ok());
}
#[test]
fn required_identity_category_and_text_are_rejected_when_empty() {
    for row in [
        "\temoji\t\tface\t\t😀",
        "id\t\t\tface\t\t😀",
        "id\temoji\t\tface\t\t",
    ] {
        let text = format!("{EMOJI_SEARCH_RESOURCE_HEADER}\n{row}\n");
        assert!(EmojiSearchIndex::parse(&text).is_err());
    }
}
