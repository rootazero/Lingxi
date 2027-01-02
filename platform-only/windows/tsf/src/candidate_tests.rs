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
        ..Default::default()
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
    assert_eq!(target(Key::Number(2)), None);
    assert_eq!(target(Key::Number(3)), None);
    assert_eq!(click(0), CandidateHitAction::Select(1));
    assert_eq!(view.layout.popup.cells.len(), 1);
    assert!(view.hit_test(0, 0).is_none());
    unsafe {
        assert_eq!(com.GetCount().unwrap(), 6);
        assert_eq!(com.GetSelection().unwrap(), 1);
        assert_eq!(com.GetCurrentPage().unwrap(), 1);
        assert_eq!(com.GetString(1).unwrap(), com.GetString(2).unwrap());
        let mut count = 0;
        let mut starts = [0; 3];
        com.GetPageIndex(&mut starts, &mut count).unwrap();
        assert_eq!(count, 6);
        assert_eq!(starts, [0, 1, 2]);
    }
    let expanded = Rc::new(measured_view(
        11,
        &draft,
        Selection {
            index: 2,
            expanded: true,
            ..Default::default()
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
    assert_eq!(expanded.number_target(1), Some(2));
    assert_eq!(expanded.number_target(2), None);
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
        ..Default::default()
    };
    let old = measured_view(20, &draft, selected, 96, 800, 600);
    let left = &old.layout.popup.cells[0].bounds;
    let stale = old.hit_test(left.left, left.top).unwrap();
    assert_eq!(old.validate_hit(stale), Some(CandidateHitAction::Select(2)));
    let reflowed = measured_view(21, &draft, selected, 144, 200, 600);
    assert_eq!(reflowed.selection.index, 2);
    assert_eq!(reflowed.number_target(1), Some(2));
    assert_ne!(old.layout.popup.bounds, reflowed.layout.popup.bounds);
    assert_eq!(reflowed.validate_hit(stale), None);
    let left = &reflowed.layout.popup.cells[0].bounds;
    let fresh = reflowed.hit_test(left.left, left.top).unwrap();
    assert_eq!(
        reflowed.validate_hit(fresh),
        Some(CandidateHitAction::Select(2))
    );
}

#[test]
fn dpi_grid_retains_first_row() {
    use crate::candidate_layout::{pack_l1_rows, CellMeasure, Presentation};
    use windows::Win32::Foundation::RECT;
    let draft = Rc::new(candidate_draft());
    for dpi in [96, 120, 144, 192] {
        let scale = |v: i32| v * dpi / 96;
        let measures = [36, 40, 38, 500, 30, 50].map(|w| CellMeasure {
            word_width: scale(w),
            ordinal_width: scale(9),
            height: scale(20),
        });
        let rows = Rc::new(
            pack_l1_rows(
                &measures,
                1800,
                dpi as u32,
                Presentation::default(),
                3,
                scale(10),
            )
            .unwrap(),
        );
        let work = RECT {
            right: 1800,
            bottom: 900,
            ..Default::default()
        };
        let anchor = RECT {
            left: 1790,
            right: 1791,
            ..Default::default()
        };
        let view = |expanded| {
            CandidateView::new(
                1,
                draft.clone(),
                rows.clone(),
                Selection {
                    index: 2,
                    expanded,
                    ..Default::default()
                },
                anchor,
                work,
            )
            .unwrap()
        };
        let single = view(false);
        let grid = view(true);
        assert_eq!(grid.layout.popup.bounds.right, 1800);
        for (i, cell) in grid.layout.popup.cells.iter().enumerate() {
            let first = single.layout.popup.cells[i % 3].bounds;
            assert!(
                cell.bounds.left.abs_diff(first.left) <= 1
                    && cell.bounds.right.abs_diff(first.right) <= 1
            );
        }
        assert_eq!(grid.navigate(Key::Down).unwrap().index, 5);
    }
}

#[test]
fn stale_release_is_rejected() {
    use crate::candidate_layout::CellMeasure;
    use crate::candidate_view::SupplementCandidate;
    let draft = Rc::new(candidate_draft());
    let make = |id, expanded| {
        let mut view = measured_view(
            id,
            &draft,
            Selection {
                index: 0,
                expanded,
                ..Default::default()
            },
            96,
            800,
            600,
        );
        view.attach_supplements(vec![(
            SupplementCandidate {
                token: id,
                local_count: 1,
                text: "拟".into(),
            },
            CellMeasure {
                ordinal_width: 20,
                word_width: 30,
                height: 20,
            },
        )]);
        view
    };
    let first = make(10, false);
    let cell = first.supplements.as_ref().unwrap().layout.cells[0].bounds;
    let old = first.hit_test(cell.left, cell.top).unwrap();
    assert!(make(11, true).supplements.is_none());
    assert!(make(12, false).validate_hit(old).is_none());
}

fn three_column_view(selection: Selection) -> CandidateView {
    use crate::candidate_layout::{pack_l1_rows, CellMeasure, Presentation};
    use windows::Win32::Foundation::RECT;
    let mut draft = candidate_draft();
    draft.candidates = (0..17).map(|i| i.to_string()).collect();
    let draft = Rc::new(draft);
    let measured: Vec<_> = (0..17)
        .map(|_| CellMeasure {
            word_width: 20,
            ordinal_width: 8,
            height: 20,
        })
        .collect();
    let rows = Rc::new(pack_l1_rows(&measured, 800, 96, Presentation::default(), 3, 10).unwrap());
    CandidateView::new(
        4,
        draft,
        rows,
        selection,
        RECT::default(),
        RECT {
            right: 800,
            bottom: 500,
            ..Default::default()
        },
    )
    .unwrap()
}

#[test]
fn expanded_scroll_moves_one_row_and_clamps_short_tail() {
    let view = three_column_view;
    let mut grid = view(Selection {
        expanded: true,
        index: 2,
        ..Default::default()
    });
    for index in [5, 8, 11, 14, 16] {
        grid = view(grid.navigate(Key::Down).unwrap());
        assert_eq!(grid.selection.index, index);
    }
    assert_eq!(grid.layout.page, 3..17);
    assert_eq!(grid.number_target(2), Some(16));
    assert_eq!(grid.number_target(3), None);
    assert_eq!(view(grid.navigate(Key::Up).unwrap()).layout.page, 3..17);
}

#[test]
fn horizontal_shortcuts_follow_rows_and_pages() {
    use lingxi_windows_offline_settings::{OfflineOptions, PagingKeys};
    let options = OfflineOptions {
        paging_keys: PagingKeys::Both,
        ..Default::default()
    };
    let first = three_column_view(Selection::default());
    let translate = |mark| {
        Key::Punctuation(mark)
            .with_options(Some(&first.draft), &options)
            .unwrap()
    };
    let [open, close, forward, back] = [b'[', b']', b'=', b'-'].map(translate);
    let step = |v: &CandidateView, key: Key| {
        assert!(key.accepts(Some(&v.draft), Some(v), v.selection));
        three_column_view(v.navigate(key).unwrap())
    };
    for key in [Key::Up, close, back] {
        assert!(!key.accepts(Some(&first.draft), Some(&first), first.selection));
    }
    for key in [Key::Down, Key::Up, open, close, forward, back] {
        assert!(!key.accepts(Some(&first.draft), None, first.selection));
    }
    let grid = step(&first, open);
    assert_eq!(grid.layout.page, 0..15);
    assert_eq!(step(&grid, Key::Up).selection, first.selection);
    for key in [open, forward] {
        let last = step(&grid, key);
        assert_eq!(last.layout.page, 15..17);
        assert_eq!(step(&last, back).layout.page, 0..15);
        for unavailable in [open, forward, Key::Down] {
            assert!(!unavailable.accepts(Some(&last.draft), Some(&last), last.selection));
        }
    }
    let second = step(&first, forward);
    assert_eq!(second.layout.page, 3..6);
    for key in [Key::Up, close, back] {
        assert_eq!(step(&second, key).selection, first.selection);
    }
    let selected = step(&step(&second, Key::Next), Key::Next);
    for key in [Key::Down, open] {
        let expanded = step(&selected, key);
        assert_eq!(expanded.layout.page, 3..17);
        assert_eq!(expanded.selection.index, 5);
        assert_eq!(step(&expanded, close).selection, selected.selection);
        let previous = step(&expanded, Key::Up);
        assert_eq!(previous.selection.index, 2);
        assert_eq!(previous.layout.page, 0..15);
        assert_eq!(step(&expanded, back).layout.page, 0..15);
    }
}

#[test]
fn chevron_reopens_on_selected_row_with_same_columns() {
    let click = |v: &CandidateView| {
        let button = v.chevron().unwrap();
        let hit = v.hit_test(button.left, button.top).unwrap();
        assert_eq!(
            v.validate_hit(hit),
            Some(CandidateHitAction::ToggleExpanded)
        );
        three_column_view(v.toggle_expanded().unwrap())
    };
    for (index, start) in [(5, 3), (16, 15)] {
        let grid = three_column_view(Selection {
            index,
            expanded: true,
            ..Default::default()
        });
        let row = click(&grid);
        let reopened = click(&row);
        assert_eq!(reopened.layout.page.start, start);
        assert_eq!(reopened.selection.index, index);
        assert_eq!(reopened.number_target(index - start + 1), Some(index));
        for (i, cell) in row.layout.popup.cells.iter().enumerate() {
            let bounds = reopened.layout.popup.cells[i].bounds;
            assert_eq!(
                (bounds.left, bounds.right),
                (cell.bounds.left, cell.bounds.right)
            );
        }
        assert_eq!(reopened.navigate(Key::Up).unwrap().index, index - 3);
    }
}
