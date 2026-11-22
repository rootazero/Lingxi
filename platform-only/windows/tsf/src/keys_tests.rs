use crate::keys::{plan, Action, Draft, Key};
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
