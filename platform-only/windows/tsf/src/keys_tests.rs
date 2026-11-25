use crate::keys::{self, Action, Draft, Key};
use lingxi_windows_offline_settings::{CandidateOrientation, InputScheme, OfflineOptions, PagingKeys};

fn plan(current: Option<&Draft>, key: Key, engine: &mut LocalPinyin) -> Option<Action> {
    keys::plan(current, key, engine, &OfflineOptions::default())
}
use crate::l1::LocalPinyin;
use engine::Base;

#[test]
fn full_pinyin_keeps_raw_entry_separate_from_chinese_confirmation() {
    let mut local =
        LocalPinyin::new(Base::from_tsv("你好\tni hao\t400\n你\tni\t200\n好\thao\t200").unwrap());
    assert_eq!(plan(None, Key::Space, &mut local), None);
    let mut current = None;
    for letter in b"nihao" {
        let Some(Action::Update(draft)) = plan(current.as_ref(), Key::Letter(*letter), &mut local)
        else {
            panic!("no draft produced")
        };
        current = Some(draft);
    }
    assert_eq!(current.as_ref().unwrap().raw, b"nihao");
    assert_eq!(
        plan(current.as_ref(), Key::Space, &mut local),
        Some(Action::Finish("你好".into()))
    );
    assert_eq!(
        plan(current.as_ref(), Key::Enter, &mut local),
        Some(Action::Finish("nihao".into()))
    );
    assert_eq!(plan(current.as_ref(), Key::Number(9), &mut local), None);
    assert_eq!(
        plan(current.as_ref(), Key::Escape, &mut local),
        Some(Action::Finish(String::new()))
    );
    let Some(Action::Update(draft)) = plan(current.as_ref(), Key::Backspace, &mut local) else {
        panic!("backspace abandoned the draft")
    };
    assert_eq!(draft.raw, b"niha");
}

#[test]
fn navigation_and_number_selection_use_the_same_displayed_candidates() {
    let draft = Draft {
        raw: b"ni".to_vec(),
        candidates: vec!["你".into(), "尼".into()],
        highlighted: 0,
        page_size: 5,
        annotations: Vec::new(),
        auxiliary_trigger: None,
        auxiliary_active: false,
        accepts_semicolon: false,
        pinyin: String::new(),
        vertical: false,
        width_dip: 520,
    };
    let mut local = LocalPinyin::new(Base::from_tsv("你\tni\t100\n尼\tni\t80").unwrap());
    let Some(Action::Highlight(next)) = plan(Some(&draft), Key::Next, &mut local) else {
        panic!("failed to navigate candidates")
    };
    assert_eq!(next.highlighted, 1);
    assert_eq!(
        plan(Some(&next), Key::Previous, &mut local),
        Some(Action::Highlight(draft.clone()))
    );
    assert_eq!(
        plan(Some(&next), Key::Space, &mut local),
        plan(Some(&draft), Key::Number(2), &mut local)
    );
}

#[test]
fn all_shuangpin_settings_preserve_raw_enter_and_display_core_pinyin() {
    let base = || Base::from_tsv("你\tni\t100\n").unwrap();
    for scheme in [InputScheme::Xiaohe, InputScheme::Ziranma, InputScheme::Microsoft,
        InputScheme::Sogou, InputScheme::Abc, InputScheme::Jiajia, InputScheme::Ziguang] {
        let mut local = LocalPinyin::new(base());
        let options = OfflineOptions {
            scheme, page_size: 5, show_pinyin: true,
            candidate_orientation: CandidateOrientation::Vertical, horizontal_width: 360,
            ..OfflineOptions::default()
        };
        local.configure(&options);
        let Some(Action::Update(first)) = keys::plan(None, Key::Letter(b'n'), &mut local, &options) else { panic!("{scheme:?}") };
        let Some(Action::Update(draft)) = keys::plan(Some(&first), Key::Letter(b'i'), &mut local, &options) else { panic!("{scheme:?}") };
        assert_eq!(draft.candidates.first().map(String::as_str), Some("你"), "{scheme:?}");
        assert_eq!(draft.pinyin, "ni");
        assert!(draft.vertical);
        assert_eq!((draft.page_size, draft.width_dip), (5, 360));
        assert_eq!(keys::plan(Some(&draft), Key::Enter, &mut local, &options), Some(Action::Finish("ni".into())));
    }
}

#[test]
fn paging_config_and_page_relative_selection_agree() {
    let mut engine = LocalPinyin::new(Base::from_tsv("你\tni\t100").unwrap());
    let paging = OfflineOptions { paging_keys: PagingKeys::Brackets, ..OfflineOptions::default() };
    let Some(Action::Update(mut draft)) = keys::plan(None, Key::Letter(b'n'), &mut engine, &paging) else { panic!("no draft") };
    draft.page_size = 5;
    draft.candidates = (0..8).map(|index| index.to_string()).collect();
    assert!(matches!(Key::Punctuation(b'=').with_options(Some(&draft), &paging), Some(Key::Punctuation(b'='))));
    let Some(Action::Highlight(next)) = keys::plan(Some(&draft), Key::Punctuation(b']'), &mut engine, &paging) else { panic!("no next page") };
    assert_eq!(next.highlighted, 5);
    assert_eq!(keys::plan(Some(&next), Key::Number(2), &mut engine, &paging), Some(Action::Finish("6".into())));
}
