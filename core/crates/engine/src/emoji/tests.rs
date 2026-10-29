use super::*;

const VALID: &str = "# lingxi-emoji-resource-v1 word emoji\nok\t👌\nred heart\t❤️\n哈哈\t😄\n";

#[test]
fn parses_v1_and_looks_up_exact_words() {
    let index = EmojiIndex::parse(VALID).unwrap();
    assert_eq!(index.lookup("哈哈"), Some("😄"));
    assert_eq!(index.lookup("ok"), Some("👌"));
    assert_eq!(index.lookup("red heart"), Some("❤️"));
    assert_eq!(index.lookup("missing"), None);
    assert_eq!(index.lookup("red"), None);
    assert_eq!(index.lookup("OK"), None);
}

#[test]
fn accepts_only_complete_official_emoji_sequences() {
    assert!(is_official_emoji_sequence("❤️"));
    assert!(is_official_emoji_sequence("👨‍👩‍👧‍👦"));
    for value in ["⌀", "😀text", "👍‍", "❤", "☀"] {
        assert!(!is_official_emoji_sequence(value), "accepted {value:?}");
    }
}

#[test]
fn rejects_bad_header_and_columns() {
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v0 word emoji\nok\t👌\n"),
        Err(EmojiResourceError::MissingHeader { .. })
    ));
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v1 word emoji\nok\t👌\textra\n"),
        Err(EmojiResourceError::InvalidColumns { line: 2 })
    ));
}

#[test]
fn rejects_duplicate_empty_unsorted_and_non_emoji_rows() {
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v1 word emoji\nok\t👌\nok\t😀\n"),
        Err(EmojiResourceError::Duplicate { line: 3, .. })
    ));
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v1 word emoji\nok\t👌\na\t😀\n"),
        Err(EmojiResourceError::Unsorted { line: 3, .. })
    ));
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v1 word emoji\n\t👌\n"),
        Err(EmojiResourceError::EmptyField {
            line: 2,
            field: "word"
        })
    ));
    assert!(matches!(
        EmojiIndex::parse("# lingxi-emoji-resource-v1 word emoji\nok\tword\n"),
        Err(EmojiResourceError::InvalidEmoji { line: 2 })
    ));
}

#[test]
fn rejects_invalid_utf8_and_field_limits() {
    assert!(matches!(
        EmojiIndex::parse_bytes(b"# lingxi-emoji-resource-v1 word emoji\nok\t\xff\n"),
        Err(EmojiResourceError::InvalidUtf8)
    ));
    let long_word = format!(
        "# lingxi-emoji-resource-v1 word emoji\n{}\t😀\n",
        "a".repeat(MAX_EMOJI_WORD_BYTES + 1)
    );
    assert!(matches!(
        EmojiIndex::parse(&long_word),
        Err(EmojiResourceError::FieldTooLarge { field: "word", .. })
    ));
    let long_emoji = format!(
        "# lingxi-emoji-resource-v1 word emoji\nok\t{}\n",
        "😀".repeat(17)
    );
    assert!(matches!(
        EmojiIndex::parse(&long_emoji),
        Err(EmojiResourceError::FieldTooLarge { field: "emoji", .. })
    ));
}

#[test]
fn rejects_file_and_entry_limits() {
    let oversized = vec![b'x'; MAX_EMOJI_FILE_BYTES + 1];
    assert!(matches!(
        EmojiIndex::parse_bytes(&oversized),
        Err(EmojiResourceError::FileTooLarge { .. })
    ));

    let mut many = String::from("# lingxi-emoji-resource-v1 word emoji\n");
    for index in 0..=MAX_EMOJI_ENTRIES {
        many.push_str(&format!("a{index:06}\t😀\n"));
    }
    assert!(matches!(
        EmojiIndex::parse(&many),
        Err(EmojiResourceError::TooManyEntries { .. })
    ));
}
