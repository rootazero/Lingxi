#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::{EMOJI_SEARCH_RESOURCE_HEADER, EmojiSearchIndex};

fn index() -> EmojiSearchIndex {
    EmojiSearchIndex::parse(&format!(
        "{EMOJI_SEARCH_RESOURCE_HEADER}\nface-grinning\tface\t小脸\txiao\txiao\t😂\nfood-pizza\tfood\t披萨\tpizza\tpizza\t🍕\nsymbol-right-arrow\tsymbol\t右箭头\tyoujiantou\tyoujiantou\t→\nsymbol-right-arrow-z\tsymbol\t右箭头\tyoujiantou\tyoujiantou\t→\n"
    ))
    .unwrap()
}

#[test]
fn emoji_search_aliases_and_paging() {
    let index = index();
    for (query, expected) in [("xiao", "😂"), ("pizza", "🍕"), ("youjiantou", "→")] {
        let page = index.search(query, &[], 0, 1);
        assert_eq!(
            page.items.first().map(|item| item.text.as_str()),
            Some(expected)
        );
        assert_eq!(page.total, 1);
        assert!(!page.has_more);
    }

    let first = index.search("", &[], 0, 2);
    let second = index.search("", &[], 2, 2);
    assert_eq!(first.items.len(), 2);
    assert_eq!(second.items.len(), 1);
    assert!(
        first
            .items
            .iter()
            .all(|left| { second.items.iter().all(|right| left.id != right.id) })
    );
    assert_eq!(first.total, second.total);
    assert_eq!(first.total, 3);
}

#[test]
fn emoji_search_accepts_read_only_pinyin_words() {
    let page = index().search("", &[String::from("xiao")], 0, 1);
    assert_eq!(
        page.items.first().map(|item| item.text.as_str()),
        Some("😂")
    );
}
