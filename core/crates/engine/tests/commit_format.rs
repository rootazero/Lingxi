use engine::commit_format::{AdjacentText, SpacingOptions, format_commit};
use engine::utilities::FormatPolicy;

#[test]
fn toggles_are_independent_and_keep_unicode_clusters() {
    let adjacent = AdjacentText::default();
    for (han_latin, han_digit, expected) in [
        (false, false, "你好Linux第5章"),
        (true, false, "你好 Linux 第5章"),
        (false, true, "你好Linux第 5 章"),
        (true, true, "你好 Linux 第 5 章"),
    ] {
        let result = format_commit(
            "你好Linux第5章",
            SpacingOptions {
                han_latin,
                han_digit,
            },
            &adjacent,
            FormatPolicy::Eligible,
        );
        assert_eq!(result.text, expected);
        assert_eq!(result.utf16_len, expected.encode_utf16().count());
    }
    let options = SpacingOptions {
        han_latin: true,
        han_digit: true,
    };
    for (text, expected) in [
        ("你好Linux", "你好 Linux"),
        ("Linux你好", "Linux 你好"),
        ("你好 Linux\n第 5 章", "你好 Linux\n第 5 章"),
        ("汉かな👨‍👩‍👧‍👦字", "汉かな👨‍👩‍👧‍👦字"),
        ("汉e\u{301}字", "汉 e\u{301} 字"),
        ("汉é字", "汉 é 字"),
        ("𠀀Linux", "𠀀 Linux"),
    ] {
        assert_eq!(
            format_commit(text, options, &adjacent, FormatPolicy::Eligible).text,
            expected
        );
    }
    assert_eq!(
        format_commit("你好Linux", options, &adjacent, FormatPolicy::Eligible).utf16_len,
        8
    );
}

#[test]
fn adjacent_proof_adds_only_required_boundaries() {
    let options = SpacingOptions {
        han_latin: true,
        han_digit: true,
    };
    let result = format_commit(
        "Linux",
        options,
        &AdjacentText {
            left: Some("好".into()),
            right: Some("字".into()),
        },
        FormatPolicy::Eligible,
    );
    assert_eq!(result.text, " Linux ");
    assert!(result.inserted_prefix && result.inserted_suffix);
    let unknown = format_commit(
        "Linux",
        options,
        &AdjacentText::default(),
        FormatPolicy::Eligible,
    );
    assert_eq!(unknown.text, "Linux");
    assert!(!unknown.inserted_prefix && !unknown.inserted_suffix);
    let spaced = format_commit(
        " Linux ",
        options,
        &AdjacentText {
            left: Some("好".into()),
            right: Some("字".into()),
        },
        FormatPolicy::Eligible,
    );
    assert_eq!(spaced.text, " Linux ");
}

#[test]
fn raw_and_ascii_structures_are_preserved() {
    let options = SpacingOptions {
        han_latin: true,
        han_digit: true,
    };
    for policy in [
        FormatPolicy::PreserveRaw,
        FormatPolicy::PreserveAsciiStructure,
    ] {
        assert_eq!(
            format_commit("你好Linux", options, &AdjacentText::default(), policy).text,
            "你好Linux"
        );
    }
    for text in [
        "https://例子.com/a1",
        "用户@example.com",
        "`第5章`",
        "std::中文",
        "C:\\中文A",
        "www.例子.com",
    ] {
        assert_eq!(
            format_commit(
                text,
                options,
                &AdjacentText::default(),
                FormatPolicy::Eligible
            )
            .text,
            text
        );
    }
}
