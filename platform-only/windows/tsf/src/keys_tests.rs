use crate::{
    candidate_layout::{pack_l1_rows, CellMeasure, Presentation},
    candidate_view::{CandidateView, Selection},
    keys::{self, Action, Draft, Key},
};
use lingxi_windows_offline_settings::{
    CandidateOrientation, InputScheme, OfflineOptions, PagingKeys,
};
use std::rc::Rc;
use windows::Win32::Foundation::RECT;

fn plan(current: Option<&Draft>, key: Key, engine: &mut LocalPinyin) -> Option<Action> {
    plan_with_options(current, key, engine, &OfflineOptions::default())
}

fn plan_with_options(
    current: Option<&Draft>,
    key: Key,
    engine: &mut LocalPinyin,
    options: &OfflineOptions,
) -> Option<Action> {
    keys::plan(current, key, None, Selection::default(), engine, options)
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
        Some(Action::Select(0))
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
        let Some(Action::Update(first)) = plan_with_options(None, Key::Letter(b'n'), &mut local, &options) else { panic!("{scheme:?}") };
        let Some(Action::Update(draft)) = plan_with_options(Some(&first), Key::Letter(b'i'), &mut local, &options) else { panic!("{scheme:?}") };
        assert_eq!(draft.candidates.first().map(String::as_str), Some("你"), "{scheme:?}");
        assert_eq!(draft.pinyin, "ni");
        assert!(draft.vertical);
        assert_eq!((draft.page_size, draft.width_dip), (5, 360));
        assert_eq!(plan_with_options(Some(&draft), Key::Enter, &mut local, &options), Some(Action::Finish("ni".into())));
    }
}

pub(crate) fn candidate_draft() -> Draft {
    Draft {
        raw: b"ni".to_vec(),
        candidates: ["超宽首词", "同", "同", "尾", "末", "终"]
            .map(str::to_owned)
            .to_vec(),
        annotations: Vec::new(),
        auxiliary_trigger: None,
        auxiliary_active: false,
        accepts_semicolon: false,
        page_size: 5,
        pinyin: String::new(),
        vertical: false,
        width_dip: 398,
    }
}

pub(crate) fn measured_view(
    id: u64,
    draft: &Rc<Draft>,
    selection: Selection,
    dpi: u32,
    work_width: i32,
    work_height: i32,
) -> CandidateView {
    let scale = |n| n * dpi as i32 / 96;
    let measures = [600, 90, 90, 180, 240, 240].map(|word_width| CellMeasure {
        word_width: scale(word_width),
        ordinal_width: scale(9),
        height: scale(20),
    });
    let rows = pack_l1_rows(
        &measures,
        work_width,
        dpi,
        Presentation {
            vertical: draft.vertical,
            max_width_dip: Some(draft.width_dip),
            header_height: 0,
        },
        draft.page_size,
        scale(10),
    )
    .unwrap();
    let work = RECT {
        right: work_width,
        bottom: work_height,
        ..Default::default()
    };
    let anchor = RECT {
        bottom: scale(20),
        ..Default::default()
    };
    CandidateView::new(id, draft.clone(), Rc::new(rows), selection, anchor, work).unwrap()
}

#[test]
fn expand_collapse_preserves_selection_and_never_intercepts_idle_keys() {
    let options = OfflineOptions {
        paging_keys: PagingKeys::Both,
        ..OfflineOptions::default()
    };
    let draft = Rc::new(candidate_draft());
    let selected = Selection {
        index: 2,
        expanded: false,
    };
    let collapsed = measured_view(1, &draft, selected, 96, 800, 100);
    let translate = |key: Key| key.with_options(Some(&draft), &options).unwrap();
    let expanded = collapsed.navigate(translate(Key::Down)).unwrap();
    assert_eq!(
        Some(expanded),
        collapsed.navigate(translate(Key::Punctuation(b'[')))
    );
    assert_eq!(
        expanded,
        Selection {
            expanded: true,
            ..selected
        }
    );
    let view = measured_view(2, &draft, expanded, 96, 800, 100);
    for key in [Key::Up, Key::Punctuation(b']')] {
        assert_eq!(view.navigate(translate(key)), Some(selected));
    }
    assert_eq!(view.navigate(translate(Key::Down)).unwrap().index, 3);
    assert_eq!(collapsed.navigate(translate(Key::Up)).unwrap().index, 0);
    assert_eq!(
        collapsed
            .navigate(translate(Key::Punctuation(b'-')))
            .unwrap()
            .index,
        0
    );
    assert_eq!(
        collapsed
            .navigate(translate(Key::Punctuation(b'=')))
            .unwrap()
            .index,
        3
    );
    assert_eq!(view.navigate(Key::Next).unwrap().index, 3);
    assert_eq!(view.navigate(Key::Previous).unwrap().index, 1);
    for key in [
        Key::Up,
        Key::Down,
        Key::PageForward,
        Key::PageBackward,
        Key::Next,
        Key::Previous,
        Key::Number(1),
    ] {
        assert!(!key.with_options(None, &options).unwrap().accepts(
            None,
            None,
            Selection::default()
        ));
    }
    for value in [b'[', b']', b'-', b'='] {
        assert!(
            matches!(Key::Punctuation(value).with_options(None, &options), Some(Key::Punctuation(mark)) if value == mark)
        );
        let mut auxiliary = candidate_draft();
        auxiliary.auxiliary_trigger = Some(value);
        assert!(
            matches!(Key::Punctuation(value).with_options(Some(&auxiliary), &options), Some(Key::Letter(mark)) if value == mark)
        );
    }
    let mut vertical = candidate_draft();
    vertical.vertical = true;
    let vertical = Rc::new(vertical);
    let view = measured_view(3, &vertical, selected, 96, 800, 120);
    assert!(view.layout.chevron.is_none());
    assert!(!Key::Down
        .with_options(Some(&vertical), &options)
        .unwrap()
        .accepts(Some(&vertical), Some(&view), selected));
    assert!(!Key::Up
        .with_options(Some(&vertical), &options)
        .unwrap()
        .accepts(Some(&vertical), Some(&view), selected));
    assert!(matches!(
        Key::Punctuation(b']').with_options(Some(&vertical), &options),
        Some(Key::PageForward)
    ));
    let options = OfflineOptions {
        paging_keys: PagingKeys::MinusEquals,
        ..options
    };
    assert!(matches!(
        Key::Punctuation(b']').with_options(Some(&vertical), &options),
        Some(Key::Punctuation(b']'))
    ));
}

#[test]
fn no_layout_disables_geometry_input_but_keeps_safe_confirmation_and_cancel() {
    let draft = candidate_draft();
    let options = OfflineOptions {
        paging_keys: PagingKeys::Both,
        ..OfflineOptions::default()
    };
    let mut local = LocalPinyin::new(Base::from_tsv("你\tni\t100").unwrap());
    let fallback = Selection {
        index: 2,
        expanded: false,
    };
    let mut plan = |key| keys::plan(Some(&draft), key, None, fallback, &mut local, &options);
    for key in [
        Key::Number(1),
        Key::Down,
        Key::Up,
        Key::Next,
        Key::Previous,
        Key::PageForward,
        Key::PageBackward,
        Key::Punctuation(b'['),
        Key::Punctuation(b']'),
        Key::Punctuation(b'='),
        Key::Punctuation(b'-'),
    ] {
        assert_eq!(plan(key), None);
    }
    assert_eq!(plan(Key::Space), Some(Action::Select(2)));
    assert_eq!(plan(Key::Enter), Some(Action::Finish("ni".into())));
    assert_eq!(plan(Key::Escape), Some(Action::Finish(String::new())));
}
