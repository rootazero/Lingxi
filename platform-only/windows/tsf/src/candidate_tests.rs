use super::*;
use crate::candidate_view::CandidateHitAction;
use crate::keys::Key;
use crate::keys_tests::{candidate_draft, measured_view};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER,
    COINIT_APARTMENTTHREADED,
};
use windows::Win32::UI::TextServices::CLSID_TF_ThreadMgr;

#[test]
fn variable_page_keys_click_and_com_share_the_same_view() {
    unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap() };
    struct Apartment;
    impl Drop for Apartment {
        fn drop(&mut self) {
            unsafe { CoUninitialize() };
        }
    }
    let _apartment = Apartment;
    let thread: ITfThreadMgr =
        unsafe { CoCreateInstance(&CLSID_TF_ThreadMgr, None, CLSCTX_INPROC_SERVER) }.unwrap();
    let list: ComObject<List> = List {
        document: unsafe { thread.CreateDocumentMgr() }.unwrap(),
        allowed: Cell::new(true),
        popup: CandidatePopup::new(HWND::default(), |_| {}).unwrap(),
        _object: Object::new(),
    }
    .into();
    let com = list.to_interface::<ITfCandidateListUIElement>();
    let draft = Rc::new(candidate_draft());
    let selected = Selection {
        index: 1,
        expanded: false,
    };
    let view = Rc::new(measured_view(10, &draft, selected, 96, 800, 600));
    list.popup.set_test_view(view.clone());
    let target = |key: Key| key.candidate_target(Some(&view), Selection::default());
    let click = |offset: usize| {
        let cell = &view.layout.popup.cells[offset];
        view.hit_test(cell.bounds.left + 1, cell.bounds.top + 1)
            .unwrap()
            .action
    };
    assert_eq!(target(Key::Number(1)), Some(1));
    assert_eq!(target(Key::Number(2)), Some(2));
    assert_eq!(target(Key::Number(3)), None);
    assert_eq!(click(0), CandidateHitAction::Select(1));
    assert_eq!(click(1), CandidateHitAction::Select(2));
    assert!(view.hit_test(0, 0).is_none());
    unsafe {
        assert_eq!(com.GetCount().unwrap(), 6);
        assert_eq!(com.GetSelection().unwrap(), 1);
        assert_eq!(com.GetCurrentPage().unwrap(), 1);
        assert_eq!(com.GetString(1).unwrap(), com.GetString(2).unwrap());
        let mut count = 0;
        let mut starts = [0; 3];
        com.GetPageIndex(&mut starts, &mut count).unwrap();
        assert_eq!(count, 5);
        assert_eq!(starts, [0, 1, 3]);
    }
    let expanded = Rc::new(measured_view(
        11,
        &draft,
        Selection {
            index: 2,
            expanded: true,
        },
        96,
        800,
        600,
    ));
    list.popup.set_test_view(expanded.clone());
    let nonactive = &expanded.layout.popup.cells[0].bounds;
    assert_eq!(
        expanded
            .hit_test(nonactive.left, nonactive.top)
            .unwrap()
            .action,
        CandidateHitAction::Select(0)
    );
    assert_eq!(expanded.number_target(1), Some(1));
    assert_eq!(expanded.number_target(2), Some(2));
    assert_eq!(expanded.number_target(3), None);
    unsafe {
        assert_eq!(com.GetSelection().unwrap(), 2);
    }
    list.popup.hide();
    unsafe {
        assert_eq!(com.GetCount().unwrap(), 0);
        assert!(com.GetSelection().is_err());
        assert!(com.GetCurrentPage().is_err());
    }
}

#[test]
fn stale_click_and_reflow_cannot_commit_a_different_candidate() {
    let draft = Rc::new(candidate_draft());
    let selected = Selection {
        index: 2,
        expanded: false,
    };
    let old = measured_view(20, &draft, selected, 96, 800, 600);
    let left = &old.layout.popup.cells[0].bounds;
    let stale = old.hit_test(left.left, left.top).unwrap();
    assert_eq!(old.validate_hit(stale), Some(CandidateHitAction::Select(1)));
    let reflowed = measured_view(21, &draft, selected, 144, 200, 600);
    assert_eq!(reflowed.selection.index, 2);
    assert_eq!(reflowed.number_target(1), Some(2));
    assert_ne!(old.page_starts(), reflowed.page_starts());
    assert_eq!(reflowed.validate_hit(stale), None);
    let left = &reflowed.layout.popup.cells[0].bounds;
    let fresh = reflowed.hit_test(left.left, left.top).unwrap();
    assert_eq!(
        reflowed.validate_hit(fresh),
        Some(CandidateHitAction::Select(2))
    );
}
