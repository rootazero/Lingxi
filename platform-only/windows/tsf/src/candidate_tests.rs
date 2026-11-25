use crate::candidate_layout::{self, CellMeasure, PopupLayout, Presentation};

fn layout_candidate_popup(
    cells: &[CellMeasure],
    anchor: RECT,
    work: RECT,
    dpi: u32,
) -> Option<PopupLayout> {
    candidate_layout::layout_candidate_popup(cells, anchor, work, dpi, Presentation::default())
}
use crate::keys::Draft;
use windows::Win32::Foundation::RECT;

#[test]
fn candidate_popup_keeps_highlight_and_ordinal_from_draft() {
    let draft = Draft {
        raw: b"nihao".to_vec(),
        candidates: (1..=9)
            .map(|i| format!("候选{i}𠮷{}", "你好".repeat(i)))
            .collect(),
        highlighted: 8,
        page_size: 9,
        annotations: Vec::new(),
        auxiliary_trigger: None,
        auxiliary_active: false,
        accepts_semicolon: false,
        pinyin: String::new(),
        vertical: false,
        width_dip: 520,
    };
    let items = crate::candidate_popup::popup_items(&draft);
    assert_eq!(items.len(), 9);
    for (index, item) in items.iter().enumerate() {
        assert_eq!(
            item.ordinal,
            (index + 1).to_string().encode_utf16().collect::<Vec<_>>()
        );
        assert_eq!(
            item.word,
            draft.candidates[index].encode_utf16().collect::<Vec<_>>()
        );
        assert_eq!(item.selected, index == 8);
    }
}

fn rect(left: i32, top: i32, right: i32, bottom: i32) -> RECT {
    RECT {
        left,
        top,
        right,
        bottom,
    }
}

#[test]
fn popup_presentation_reserves_pinyin_header_and_honors_orientation_and_width_at_150_percent() {
    let cells: Vec<_> = (0..5)
        .map(|_| CellMeasure {
            ordinal_width: 12,
            word_width: 120,
            height: 24,
        })
        .collect();
    let anchor = rect(20, 30, 22, 53);
    let work = rect(0, 0, 1920, 1080);
    let horizontal = candidate_layout::layout_candidate_popup(
        &cells,
        anchor,
        work,
        144,
        Presentation {
            vertical: false,
            max_width_dip: Some(280),
            header_height: 22,
        },
    )
    .unwrap();
    assert!(horizontal.bounds.right - horizontal.bounds.left <= 420);
    assert_eq!(
        horizontal.cells[0].bounds.top,
        horizontal.cells[1].bounds.top
    );
    assert!(horizontal.header.unwrap().bottom < horizontal.cells[0].bounds.top);
    assert_eq!(horizontal.cells.len(), cells.len());

    let vertical = candidate_layout::layout_candidate_popup(
        &cells,
        anchor,
        work,
        144,
        Presentation {
            vertical: true,
            max_width_dip: None,
            header_height: 0,
        },
    )
    .unwrap();
    assert!(vertical.header.is_none());
    assert!(vertical
        .cells
        .windows(2)
        .all(|pair| pair[0].bounds.bottom < pair[1].bounds.top));
    assert_eq!(vertical.cells.len(), cells.len());
}

#[test]
fn popup_layout_fits_only_measured_content() {
    let measures = (0..6)
        .map(|i| CellMeasure {
            ordinal_width: 8,
            word_width: 16 + 4 * i,
            height: 18,
        })
        .collect::<Vec<_>>();
    let layout =
        layout_candidate_popup(&measures, rect(60, 80, 80, 100), rect(0, 0, 1920, 1080), 96)
            .unwrap();
    assert_eq!(layout.bounds.left, 60);
    assert_eq!(layout.bounds.top, 102);
    assert_eq!(layout.cells.len(), 6);
    assert!(layout.cells.iter().all(|cell| cell.bounds.top == 4));
    for (cell, measure) in layout.cells.iter().zip(&measures) {
        assert_eq!(cell.word.right - cell.word.left, measure.word_width);
    }
    let last = layout.cells.last().unwrap();
    assert_eq!(
        layout.bounds.right - layout.bounds.left - last.bounds.right,
        4
    );
    assert!(layout.bounds.right < 400);
}

#[test]
fn popup_layout_preserves_nine_numbered_cells_when_narrow() {
    let measures = (0..9)
        .map(|i| CellMeasure {
            ordinal_width: 8 + i,
            word_width: 200 + i,
            height: 18,
        })
        .collect::<Vec<_>>();
    let layout =
        layout_candidate_popup(&measures, rect(6, 5, 20, 20), rect(0, 0, 116, 230), 96).unwrap();
    assert_eq!(layout.cells.len(), measures.len());
    assert!(layout.cells.iter().any(|cell| cell.bounds.top > 4));
    for (cell, measure) in layout.cells.iter().zip(&measures) {
        assert_eq!(
            cell.ordinal.right - cell.ordinal.left,
            measure.ordinal_width
        );
        assert!(cell.word.left >= cell.ordinal.right && cell.word.right >= cell.word.left);
        assert!(cell.word.right <= cell.bounds.right);
        assert!(cell.bounds.right <= layout.bounds.right - layout.bounds.left);
    }
    for pair in layout.cells.windows(2) {
        let [previous, next] = pair else {
            unreachable!()
        };
        assert!(
            next.bounds.top >= previous.bounds.bottom
                || (next.bounds.top == previous.bounds.top
                    && next.bounds.left >= previous.bounds.right)
        );
    }
}

#[test]
fn popup_layout_uses_available_rows_to_preserve_readable_word_width() {
    let measures = [(); 9].map(|()| CellMeasure {
        ordinal_width: 8,
        word_width: 200,
        height: 18,
    });
    let layout =
        layout_candidate_popup(&measures, rect(6, 5, 20, 20), rect(0, 0, 230, 230), 96).unwrap();
    assert_eq!(layout.cells.len(), measures.len());
    assert!(layout
        .cells
        .iter()
        .all(|cell| cell.word.right - cell.word.left >= 86));
}

#[test]
fn popup_layout_flips_clamps_and_scales() {
    let work = rect(-600, -400, -20, -10);
    let anchor = rect(-30, -41, -20, -12);
    let mut last_width = 0;
    for (dpi, ordinal, word, height) in [(96, 8, 20, 18), (144, 12, 30, 27), (192, 16, 40, 36)] {
        let measures = [CellMeasure {
            ordinal_width: ordinal,
            word_width: word,
            height,
        }];
        let layout = layout_candidate_popup(&measures, anchor, work, dpi).unwrap();
        assert_eq!(layout.bounds.right, work.right);
        assert!(layout.bounds.bottom < anchor.top && layout.bounds.top >= work.top);
        let width = layout.bounds.right - layout.bounds.left;
        assert!(width > last_width);
        last_width = width;
    }
    let nine = [(); 9].map(|()| CellMeasure {
        ordinal_width: 8,
        word_width: 20,
        height: 18,
    });
    for work in [
        rect(0, 0, 0, 100),
        rect(10, 0, 0, 100),
        rect(0, 0, 18, 500),
        rect(0, 0, 100, 12),
    ] {
        assert!(layout_candidate_popup(&nine, anchor, work, 96).is_none());
    }
}
