use crate::l1::LocalPinyin;
use engine::Base;

#[test]
fn derives_chinese_candidates_and_does_not_learn() {
    let base = Base::from_tsv("你好\tni hao\t400\n你\tni\t200\n好\thao\t200").unwrap();
    let mut pinyin = LocalPinyin::new(base);
    let before = pinyin.candidates(b"nihao");
    assert_eq!(before.first().map(String::as_str), Some("你好"));
    assert!(!pinyin.learning_enabled());
    assert_eq!(pinyin.candidates(b""), Vec::<String>::new());
    assert_eq!(pinyin.candidates(b"nihao"), before);
}
