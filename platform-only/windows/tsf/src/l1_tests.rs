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

#[test]
fn offline_supplements_reach_the_same_l1_candidate_frame() {
    use lingxi_windows_offline_settings::OfflineOptions;
    let english = engine::EnglishIndex::from_bytes(
        format!("{}\nhao\thao\t1\tmeasured\ttest\ttest\n", engine::english::ENGLISH_RESOURCE_HEADER).as_bytes(),
    ).unwrap();
    let emoji = engine::EmojiIndex::parse(&format!("{}\n好\t👌\n", engine::emoji::EMOJI_RESOURCE_HEADER)).unwrap();
    let base = Base::from_tsv("好\thao\t100\n号\thao\t90\n").unwrap()
        .with_english(english).with_emoji(emoji);
    let mut local = LocalPinyin::new(base);
    local.load_auxiliary(engine::AuxiliaryIndex::parse("好\tab\n号\tcd\n", engine::AuxiliaryWordRule::None).unwrap());
    let mut options = OfflineOptions::default();
    options.auxiliary.enabled = true;
    options.auxiliary.show_annotations = true;
    options.auxiliary.trigger = b'=' as char;
    local.configure(&options);

    let plain = local.candidates_for(b"hao");
    assert!(plain.words.iter().any(|word| word == "hao"));
    assert!(plain.words.iter().any(|word| word == "👌"));
    assert_eq!(plain.auxiliary_trigger, Some(b'='));
    let filtered = local.candidates_for(b"hao=a");
    let segment = filtered.segment.as_ref().unwrap();
    assert_eq!(segment.pinyin, b"hao");
    assert_eq!(segment.first.as_ref(), plain.words.first());
    assert_eq!(filtered.words.first().map(String::as_str), Some("好"));
    assert_eq!(filtered.annotations.first().and_then(Option::as_deref), Some("ab"));
    assert!(!filtered.words.iter().any(|word| word == "号"));
}
