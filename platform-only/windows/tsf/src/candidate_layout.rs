use std::ops::Range;
use windows::Win32::Foundation::RECT;

pub(crate) struct CellMeasure {
    pub ordinal_width: i32,
    pub word_width: i32,
    pub height: i32,
}

#[derive(Clone)]
pub(crate) struct CellLayout {
    pub bounds: RECT,
    pub ordinal: RECT,
    pub word: RECT,
}

#[derive(Clone)]
pub(crate) struct PopupLayout {
    pub bounds: RECT,
    pub cells: Vec<CellLayout>,
    pub header: Option<RECT>,
}

#[derive(Clone, Copy, Default)]
pub(crate) struct Presentation {
    pub vertical: bool,
    pub max_width_dip: Option<u32>,
    pub header_height: i32,
}

pub(crate) struct L1Rows {
    panel_width_px: i32,
    rows: Vec<Range<usize>>,
    cells: Vec<CellLayout>,
    row_height: i64,
    outer: i64,
    inset: i64,
    gap: i64,
    label_gap: i64,
    header_height: i64,
    chevron_width: i64,
    vertical_item_limit: Option<usize>,
    // The measured text widths, kept beside the clipped flow cells.
    word_widths: Vec<i32>,
}

impl L1Rows {
    #[cfg(test)]
    pub(crate) fn panel_width_px(&self) -> i32 {
        self.panel_width_px
    }

    pub(crate) fn rows(&self) -> &[Range<usize>] {
        &self.rows
    }

    pub(crate) fn page_ranges(&self, rows_per_page: usize) -> Vec<Range<usize>> {
        if rows_per_page == 0 {
            return Vec::new();
        }
        self.rows
            .chunks(rows_per_page)
            .map(|rows| rows[0].start..rows[rows.len() - 1].end)
            .collect()
    }

    pub(crate) fn rows_per_page(&self, anchor: RECT, work: RECT, expanded: bool) -> Option<usize> {
        let (above, below) = self.side_space(anchor, work)?;
        let available =
            above.max(below).min(i64::from(i32::MAX)) - 2 * self.outer - self.header_space();
        let count = (available + self.gap) / (self.row_height + self.gap);
        if count < 1 {
            return None;
        }
        let limit = self
            .vertical_item_limit
            .unwrap_or(if expanded { 5 } else { 1 });
        Some((count as usize).min(limit))
    }

    fn header_space(&self) -> i64 {
        if self.header_height > 0 {
            self.header_height + self.gap
        } else {
            0
        }
    }

    fn side_space(&self, anchor: RECT, work: RECT) -> Option<(i64, i64)> {
        let top = i64::from(work.top);
        let bottom = i64::from(work.bottom);
        if i64::from(work.right) - i64::from(work.left) < i64::from(self.panel_width_px)
            || bottom <= top
            || anchor.top > anchor.bottom
        {
            return None;
        }
        let above = i64::from(anchor.top).clamp(top, bottom) - self.gap - top;
        let below = bottom - (i64::from(anchor.bottom).clamp(top, bottom) + self.gap);
        Some((above, below))
    }
}

pub(crate) fn pack_l1_rows(
    measures: &[CellMeasure],
    work_width_px: i32,
    dpi: u32,
    presentation: Presentation,
    item_limit: usize,
    ellipsis_width_px: i32,
) -> Option<L1Rows> {
    if measures.is_empty()
        || work_width_px <= 0
        || dpi == 0
        || item_limit == 0
        || ellipsis_width_px <= 0
        || measures
            .iter()
            .any(|c| c.ordinal_width <= 0 || c.word_width < 0 || c.height <= 0)
    {
        return None;
    }
    let scaled = |points| (points * i64::from(dpi) + 48) / 96;
    let outer = scaled(4);
    let inset = scaled(6);
    let gap = scaled(2);
    let label_gap = scaled(4);
    // Reserve the control even on pages where it does not need to be drawn.
    let chevron_width = if presentation.vertical { 0 } else { scaled(28) };
    let cell_chrome = |cell: &CellMeasure| 2 * inset + i64::from(cell.ordinal_width) + label_gap;
    let width = if presentation.vertical {
        let natural = measures
            .iter()
            .map(|cell| cell_chrome(cell) + i64::from(cell.word_width))
            .max()?;
        (natural + 2 * outer).min(i64::from(work_width_px))
    } else {
        scaled(i64::from(presentation.max_width_dip.unwrap_or(398))).min(i64::from(work_width_px))
    };
    let row_height = i64::from(measures.iter().map(|cell| cell.height).max()?) + 2 * scaled(4);
    if row_height > i64::from(i32::MAX) {
        return None;
    }
    let content_right = width - outer - chevron_width;
    let mut rows = Vec::new();
    let mut cells = Vec::with_capacity(measures.len());
    let mut word_widths = Vec::with_capacity(measures.len());
    let mut start = 0;
    let mut right = outer;
    let row_limit = if presentation.vertical { 1 } else { item_limit };
    for (index, measure) in measures.iter().enumerate() {
        let chrome = cell_chrome(measure);
        let word_width = i64::from(measure.word_width);
        let natural = chrome + word_width;
        // An overwide singleton must show at least the body-font ellipsis.
        let min_word_width = word_width.min(i64::from(ellipsis_width_px));
        if outer + chrome + min_word_width > content_right {
            return None;
        }
        if index > start && (index - start == row_limit || right + gap + natural > content_right) {
            rows.push(start..index);
            start = index;
        }
        let left = if start == index { outer } else { right + gap };
        let ordinal_left = left + inset;
        let ordinal_right = ordinal_left + i64::from(measure.ordinal_width);
        let word_left = ordinal_right + label_gap;
        let word_right = (word_left + word_width).min(content_right - inset);
        right = word_right + inset;
        word_widths.push(measure.word_width);
        cells.push(CellLayout {
            bounds: rect(left, 0, right, row_height),
            ordinal: rect(ordinal_left, 0, ordinal_right, row_height),
            word: rect(word_left, 0, word_right, row_height),
        });
    }
    rows.push(start..measures.len());
    Some(L1Rows {
        panel_width_px: width as i32,
        rows,
        cells,
        row_height,
        outer,
        inset,
        gap,
        label_gap,
        header_height: i64::from(presentation.header_height.max(0)),
        chevron_width,
        vertical_item_limit: presentation.vertical.then_some(item_limit),
        word_widths,
    })
}

/// Lays the items of one page on uniform column starts, so every row of the
/// page starts its items on one grid. A word that does not fit into a single
/// column spans the next one.
///
/// The row composition, the page ranges and the selection keep the measured
/// flow. No candidate is compressed for the sake of the alignment: a word
/// keeps its measured width and a row that cannot fit the grid keeps its
/// measured placement.
fn aligned_page_cells(packed: &L1Rows, rows: &[Range<usize>]) -> Option<Vec<CellLayout>> {
    if rows.len() < 2 || packed.vertical_item_limit.is_some() {
        return None;
    }
    let content_right = i64::from(packed.panel_width_px) - packed.outer - packed.chevron_width;
    let content_width = content_right - packed.outer;
    if content_width <= 0 {
        return None;
    }
    // One ordinal slot for the page keeps every word of a column on one start.
    let ordinal = rows
        .iter()
        .flat_map(|row| row.clone())
        .filter_map(|index| packed.cells.get(index))
        .map(|cell| i64::from(cell.ordinal.right - cell.ordinal.left))
        .max()?;
    let chrome = 2 * packed.inset + ordinal + packed.label_gap;
    let advance = |index: usize| -> Option<i64> {
        Some(chrome + i64::from(*packed.word_widths.get(index)?) + packed.gap)
    };
    // The narrowest item of the page defines the smallest column: every item
    // then starts on a column of its own and keeps its own width.
    let min_advance = rows
        .iter()
        .flat_map(|row| row.clone())
        .filter_map(|index| advance(index))
        .min()?;
    let columns_of = |advance: i64, pitch: i64| -> i64 { (advance + pitch - 1) / pitch };
    // The grid uses one pitch for the whole page; a long word spans columns.
    let spanned = |row: &Range<usize>, pitch: i64| -> Option<i64> {
        let mut column = 0;
        for index in row.clone() {
            column += columns_of(advance(index)?, pitch).max(1);
        }
        Some(column)
    };
    // The coarsest grid that still holds the most rows wins.
    let mut best: Option<(usize, i64, i64)> = None;
    for columns in 1..=content_width / min_advance {
        let pitch = content_width / columns;
        if pitch <= 0 {
            break;
        }
        let grid_columns = content_width / pitch;
        let aligned = rows
            .iter()
            .filter(|row| spanned(row, pitch).map_or(false, |used| used <= grid_columns))
            .count();
        let better = match best {
            Some((score, _, _)) => aligned > score,
            None => true,
        };
        if better {
            best = Some((aligned, pitch, grid_columns));
        }
    }
    let (score, pitch, columns) = best?;
    if score == 0 {
        return None;
    }
    let mut cells = Vec::with_capacity(rows.iter().map(|row| row.len()).sum());
    for row in rows {
        if spanned(row, pitch).map_or(true, |used| used > columns) {
            // The row does not fit the grid and keeps its measured flow.
            cells.extend(packed.cells[row.clone()].iter().cloned());
            continue;
        }
        let mut column = 0;
        for index in row.clone() {
            let word_width = i64::from(*packed.word_widths.get(index)?);
            let span = columns_of(advance(index)?, pitch).max(1);
            let left = packed.outer + column * pitch;
            let ordinal_left = left + packed.inset;
            let word_left = ordinal_left + ordinal + packed.label_gap;
            let word_right = word_left + word_width;
            cells.push(CellLayout {
                bounds: rect(left, 0, word_right + packed.inset, packed.row_height),
                ordinal: rect(ordinal_left, 0, ordinal_left + ordinal, packed.row_height),
                word: rect(word_left, 0, word_right, packed.row_height),
            });
            column += span;
        }
    }
    Some(cells)
}

#[derive(Clone)]
pub(crate) struct L1PageLayout {
    pub(crate) popup: PopupLayout,
    pub(crate) page: Range<usize>,
    pub(crate) chevron: Option<RECT>,
}

pub(crate) fn layout_measured_candidate_popup(
    packed: &L1Rows,
    page: Range<usize>,
    anchor: RECT,
    work: RECT,
) -> Option<L1PageLayout> {
    let (above, below) = packed.side_space(anchor, work)?;
    let first = packed
        .rows
        .binary_search_by_key(&page.start, |row| row.start)
        .ok()?;
    let last = packed
        .rows
        .binary_search_by_key(&page.end, |row| row.end)
        .ok()?;
    let rows = packed.rows.get(first..=last)?;
    if rows.is_empty() || rows.len() > packed.vertical_item_limit.unwrap_or(5) {
        return None;
    }
    let first_top = packed.outer + packed.header_space();
    let stride = packed.row_height + packed.gap;
    let height = first_top + (rows.len() as i64 - 1) * stride + packed.row_height + packed.outer;
    if height > above.max(below) || height > i64::from(i32::MAX) {
        return None;
    }
    let width = i64::from(packed.panel_width_px);
    let left = i64::from(anchor.left).clamp(i64::from(work.left), i64::from(work.right) - width);
    let y = if below >= height {
        i64::from(anchor.bottom.max(work.top)) + packed.gap
    } else {
        i64::from(anchor.top.min(work.bottom)) - packed.gap - height
    };
    let mut cells = Vec::with_capacity(page.len());
    // A page with several rows is laid out on uniform column starts; a single
    // row and the vertical layout keep the measured flow.
    let aligned = aligned_page_cells(packed, rows);
    let mut aligned_cursor = 0;
    for (index, row) in rows.iter().enumerate() {
        let top = first_top + index as i64 * stride;
        let at_row = |bounds: RECT| {
            rect(
                i64::from(bounds.left),
                top,
                i64::from(bounds.right),
                top + packed.row_height,
            )
        };
        let source: &[CellLayout] = match &aligned {
            Some(aligned) => {
                let start = aligned_cursor;
                aligned_cursor += row.len();
                &aligned[start..aligned_cursor]
            }
            None => &packed.cells[row.clone()],
        };
        cells.extend(source.iter().map(|cell| CellLayout {
            bounds: at_row(cell.bounds),
            ordinal: at_row(cell.ordinal),
            word: at_row(cell.word),
        }));
    }
    let header = (packed.header_height > 0).then(|| {
        rect(
            packed.outer + packed.inset,
            packed.outer,
            (width - packed.outer - packed.inset).max(packed.outer + packed.inset),
            packed.outer + packed.header_height,
        )
    });
    let chevron = (packed.chevron_width > 0).then(|| {
        rect(
            width - packed.outer - packed.chevron_width,
            first_top,
            width - packed.outer,
            first_top + packed.row_height,
        )
    });
    Some(L1PageLayout {
        popup: PopupLayout {
            bounds: rect(left, y, left + width, y + height),
            cells,
            header,
        },
        page,
        chevron,
    })
}

pub(crate) struct SupplementLayout {
    pub bounds: RECT,
    pub cells: Vec<CellLayout>,
    pub chevron: Option<RECT>,
}

// Overlay positions are relative to the popup, just like the immutable L1 cells.
// A measured supplement that cannot be shown does not change the L1 page.
pub(crate) fn layout_candidate_supplements(
    packed: &L1Rows,
    page: &L1PageLayout,
    measures: &[CellMeasure],
    anchor: RECT,
    work: RECT,
    expanded: bool,
) -> Option<SupplementLayout> {
    let (above, below) = packed.side_space(anchor, work)?;
    let screen_width = (i64::from(work.right) - i64::from(work.left)).min(i64::from(i32::MAX));
    let base = page.popup.bounds;
    let base_height = i64::from(base.bottom) - i64::from(base.top);
    let mut width = i64::from(packed.panel_width_px);
    let mut height = base_height;
    let mut cells = Vec::new();
    let inline = !expanded && packed.vertical_item_limit.is_none() && page.page.start == 0;
    let mut extra_row = !inline;
    let last = page.popup.cells.last()?.bounds;
    let mut x = if inline {
        i64::from(last.right) + packed.gap
    } else {
        packed.outer
    };
    let mut y = if inline {
        i64::from(last.top)
    } else {
        base_height - packed.outer + packed.gap
    };
    for measure in measures.iter().take(2) {
        if measure.ordinal_width <= 0
            || measure.word_width <= 0
            || measure.height <= 0
            || i64::from(measure.height) > packed.row_height
        {
            break;
        }
        let natural = 2 * packed.inset
            + i64::from(measure.ordinal_width)
            + packed.label_gap
            + i64::from(measure.word_width);
        if !extra_row && x + natural + packed.outer + packed.chevron_width > screen_width {
            extra_row = true;
            x = packed.outer;
            y = base_height - packed.outer + packed.gap;
        }
        let height_needed = y + packed.row_height + packed.outer;
        let width_needed =
            x + natural + packed.outer + if extra_row { 0 } else { packed.chevron_width };
        if width_needed > screen_width || height_needed > above.max(below).min(i64::from(i32::MAX))
        {
            break;
        }
        width = width.max(width_needed);
        height = height.max(height_needed);
        let mark_left = x + packed.inset;
        let mark_right = mark_left + i64::from(measure.ordinal_width);
        let word_left = mark_right + packed.label_gap;
        let right = x + natural;
        let bottom = y + packed.row_height;
        cells.push(CellLayout {
            bounds: rect(x, y, right, bottom),
            ordinal: rect(mark_left, y, mark_right, bottom),
            word: rect(word_left, y, right - packed.inset, bottom),
        });
        x = right + packed.gap;
    }
    if cells.is_empty() {
        return None;
    }
    let left = i64::from(base.left).min(i64::from(work.right) - width);
    let top = if height == base_height {
        i64::from(base.top)
    } else if below >= height {
        i64::from(anchor.bottom.max(work.top)) + packed.gap
    } else {
        i64::from(anchor.top.min(work.bottom)) - packed.gap - height
    };
    let chevron = page.chevron.map(|original| {
        let right = width - packed.outer;
        rect(
            right - packed.chevron_width,
            i64::from(original.top),
            right,
            i64::from(original.bottom),
        )
    });
    Some(SupplementLayout {
        bounds: rect(left, top, left + width, top + height),
        cells,
        chevron,
    })
}

/// The one pixel separator between the candidates and the expand control.
pub(crate) fn chevron_divider(chevron: Option<RECT>, cells: &[CellLayout]) -> Option<RECT> {
    let chevron = chevron?;
    let top = cells.iter().map(|cell| cell.bounds.top).min()?;
    let bottom = cells.iter().map(|cell| cell.bounds.bottom).max()?;
    if bottom <= top {
        return None;
    }
    Some(rect(
        i64::from(chevron.left),
        i64::from(top),
        i64::from(chevron.left) + 1,
        i64::from(bottom),
    ))
}

fn rect(left: i64, top: i64, right: i64, bottom: i64) -> RECT {
    RECT {
        left: left as i32,
        top: top as i32,
        right: right as i32,
        bottom: bottom as i32,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ELLIPSIS_WIDTH_PX: i32 = 12;

    fn measure(word_width: i32) -> CellMeasure {
        CellMeasure {
            ordinal_width: 8,
            word_width,
            height: 20,
        }
    }

    fn work(width: i32, height: i32) -> RECT {
        RECT {
            right: width,
            bottom: height,
            ..Default::default()
        }
    }

    #[test]
    fn supplements_grow_only_to_work_edge_and_never_repack_l1() {
        let anchor = RECT {
            left: 390,
            top: 80,
            right: 391,
            bottom: 100,
        };
        let area = work(470, 450);
        let rows = pack_l1_rows(
            &[measure(65), measure(65), measure(65)],
            area.right,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        let page = layout_measured_candidate_popup(&rows, 0..3, anchor, area).unwrap();
        let packed = layout_candidate_supplements(
            &rows,
            &page,
            &[measure(70), measure(70)],
            anchor,
            area,
            false,
        )
        .unwrap();
        assert_eq!(packed.cells.len(), 2);
        assert_eq!(packed.cells[0].bounds.top, page.popup.cells[0].bounds.top);
        assert!(packed.cells[0].bounds.left > page.popup.cells[2].bounds.right);
        assert!(packed.cells[1].bounds.top > packed.cells[0].bounds.bottom);
        assert_eq!(packed.bounds.right, area.right);
        assert!(packed.bounds.right - packed.bounds.left > rows.panel_width_px());
        assert!(packed.cells[0].bounds.right <= packed.chevron.unwrap().left);
        assert_eq!(page.page, 0..3);
        assert_eq!(
            page.popup.cells[2].word.right - page.popup.cells[2].word.left,
            65
        );
    }

    #[test]
    fn expanded_and_vertical_supplements_use_an_extra_row_or_disappear() {
        let anchor = work(0, 20);
        for vertical in [false, true] {
            let area = work(700, 450);
            let rows = pack_l1_rows(
                &[measure(75), measure(75)],
                area.right,
                96,
                Presentation {
                    vertical,
                    ..Default::default()
                },
                5,
                ELLIPSIS_WIDTH_PX,
            )
            .unwrap();
            let page = layout_measured_candidate_popup(&rows, 0..2, anchor, area).unwrap();
            let packed = layout_candidate_supplements(
                &rows,
                &page,
                &[measure(180), measure(180)],
                anchor,
                area,
                true,
            )
            .unwrap();
            assert_eq!(packed.cells.len(), 2);
            assert!(packed.cells[0].bounds.top > page.popup.cells[1].bounds.bottom);
            assert_eq!(packed.cells[0].bounds.top, packed.cells[1].bounds.top);
            assert!(packed.bounds.right - packed.bounds.left > rows.panel_width_px());
            let shallow = work(area.right, page.popup.bounds.bottom);
            assert!(layout_candidate_supplements(
                &rows,
                &page,
                &[measure(20)],
                anchor,
                shallow,
                true,
            )
            .is_none());
        }
    }

    #[test]
    fn collapsed_packs_a_measured_prefix_and_retains_every_overflow_index() {
        let cells = (0..8).map(|_| measure(45)).collect::<Vec<_>>();
        let rows = pack_l1_rows(
            &cells,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(rows.panel_width_px(), 398);
        assert_eq!(rows.rows(), &[0..5, 5..8]);
        let anchor = work(0, 20);
        let work = work(900, 600);
        let per_page = rows.rows_per_page(anchor, work, false).unwrap();
        assert_eq!(per_page, 1);
        let pages = rows.page_ranges(per_page);
        assert_eq!(pages, [0..5, 5..8]);
        for range in pages {
            let page = layout_measured_candidate_popup(&rows, range.clone(), anchor, work).unwrap();
            assert_eq!(page.page, range);
            assert_eq!(page.popup.cells.len(), range.len());
            assert_eq!(page.popup.bounds.right - page.popup.bounds.left, 398);
            let chevron = page.chevron.unwrap();
            for cell in page.popup.cells {
                assert_eq!(cell.bounds.top, chevron.top);
                assert!(cell.bounds.right <= chevron.left);
                assert_eq!(cell.word.right - cell.word.left, 45);
            }
        }
        assert!(layout_measured_candidate_popup(&rows, 1..5, anchor, work).is_none());
        let short = pack_l1_rows(
            &cells[..1],
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(short.panel_width_px(), 398);
        let configured = pack_l1_rows(
            &cells[..1],
            900,
            96,
            Presentation {
                max_width_dip: Some(280),
                ..Default::default()
            },
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(configured.panel_width_px(), 280);
        let capped = pack_l1_rows(
            &cells,
            900,
            96,
            Presentation::default(),
            3,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(capped.rows(), &[0..3, 3..6, 6..8]);
    }

    #[test]
    fn expanded_page_aligns_column_starts_across_rows() {
        let measures = [
            measure(40),
            measure(100),
            measure(40),
            measure(100),
            measure(40),
        ];
        let rows = pack_l1_rows(
            &measures,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(rows.rows(), &[0..3, 3..5]);
        let anchor = work(0, 20);
        let screen = work(900, 600);
        let page = layout_measured_candidate_popup(&rows, 0..5, anchor, screen).unwrap();
        let cells = &page.popup.cells;
        assert_eq!(cells.len(), 5);
        // Every row starts its first item on the same column.
        assert_eq!(cells[0].word.left, cells[3].word.left);
        assert_eq!(cells[0].bounds.left, cells[3].bounds.left);
        // The long word spans the next column and pushes the items behind it.
        assert!(cells[4].word.left > cells[1].word.left);
        // The measured text keeps its own width.
        assert_eq!(cells[1].word.right - cells[1].word.left, 100);
        assert_eq!(cells[4].word.right - cells[4].word.left, 40);
        // A single row keeps the measured flow geometry.
        let collapsed = layout_measured_candidate_popup(&rows, 0..3, anchor, screen).unwrap();
        assert_eq!(collapsed.popup.cells[1].word.left, 88);
    }

    #[test]
    fn aligned_columns_never_compress_a_word_that_the_flow_shows() {
        let measures = [
            measure(40),
            measure(40),
            measure(40),
            measure(260),
            measure(40),
            measure(40),
            measure(40),
            measure(40),
        ];
        let rows = pack_l1_rows(
            &measures,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(rows.rows(), &[0..3, 3..5, 5..8]);
        let anchor = work(0, 20);
        let screen = work(900, 600);
        let page = layout_measured_candidate_popup(&rows, 0..8, anchor, screen).unwrap();
        let cells = &page.popup.cells;
        assert_eq!(cells.len(), 8);
        // No candidate is compressed to make the columns line up.
        for (cell, measure) in cells.iter().zip(measures.iter()) {
            assert_eq!(cell.word.right - cell.word.left, measure.word_width);
        }
    }

    #[test]
    fn a_row_that_does_not_fit_the_grid_keeps_the_measured_flow() {
        let measures = [
            measure(40),
            measure(40),
            measure(40),
            measure(40),
            measure(400),
            measure(40),
        ];
        let rows = pack_l1_rows(
            &measures,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(rows.rows(), &[0..4, 4..5, 5..6]);
        let anchor = work(0, 20);
        let screen = work(900, 600);
        let page = layout_measured_candidate_popup(&rows, 0..6, anchor, screen).unwrap();
        let cells = &page.popup.cells;
        assert_eq!(cells.len(), 6);
        // The overwide word cannot fit the grid and keeps the measured flow.
        let clipped = &cells[4];
        assert!(clipped.word.right - clipped.word.left < 400);
        assert_eq!(clipped.word.right, rows.cells[4].word.right);
        assert_eq!(clipped.bounds.left, rows.cells[4].bounds.left);
        // The other rows stay on the grid and keep their own width.
        assert_eq!(cells[0].word.right - cells[0].word.left, 40);
        assert_eq!(cells[5].word.right - cells[5].word.left, 40);
        assert_eq!(cells[0].word.left, cells[5].word.left);
    }

    #[test]
    fn divider_separates_the_candidates_from_the_expand_control() {
        let measures = [measure(40), measure(100)];
        let rows = pack_l1_rows(
            &measures,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        let anchor = work(0, 20);
        let screen = work(900, 600);
        let page = layout_measured_candidate_popup(&rows, 0..2, anchor, screen).unwrap();
        let chevron = page.chevron.unwrap();
        let divider = chevron_divider(page.chevron, &page.popup.cells).unwrap();
        assert_eq!(divider.left, chevron.left);
        assert_eq!(divider.right - divider.left, 1);
        assert_eq!(divider.top, page.popup.cells[0].bounds.top);
        assert_eq!(divider.bottom, page.popup.cells[1].bounds.bottom);
        assert!(chevron_divider(None, &page.popup.cells).is_none());
    }

    #[test]
    fn annotation_exact_fit_overwide_and_vertical_have_stable_boundaries() {
        let anchor = work(0, 20);
        let screen = work(900, 600);
        // 398 = outer(8) + chevron(28) + gap(2) + 2 * cell chrome(24) + 153 + 159.
        let exact = pack_l1_rows(
            &[measure(153), measure(159)],
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(exact.rows(), &[0..2]);
        let exact_layout = layout_measured_candidate_popup(&exact, 0..2, anchor, screen).unwrap();
        assert_eq!(
            exact_layout.popup.cells[1].bounds.right,
            exact_layout.chevron.unwrap().left
        );
        let extra = pack_l1_rows(
            &[measure(153), measure(160)],
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(extra.rows(), &[0..1, 1..2]);
        let extra_layout = layout_measured_candidate_popup(&extra, 1..2, anchor, screen).unwrap();
        assert_eq!(
            extra_layout.popup.cells[0].word.right - extra_layout.popup.cells[0].word.left,
            160
        );

        let overwide = pack_l1_rows(
            &[measure(900), measure(10), measure(10)],
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        assert_eq!(overwide.rows(), &[0..1, 1..3]);
        let page = layout_measured_candidate_popup(&overwide, 0..1, anchor, screen).unwrap();
        let cell = &page.popup.cells[0];
        assert_eq!(cell.word.right - cell.word.left, 338);
        assert_eq!(cell.ordinal.right - cell.ordinal.left, 8);

        for word_width in [10, 900] {
            let cells = (0..7).map(|_| measure(word_width)).collect::<Vec<_>>();
            let vertical = pack_l1_rows(
                &cells,
                125,
                96,
                Presentation {
                    vertical: true,
                    ..Default::default()
                },
                3,
                ELLIPSIS_WIDTH_PX,
            )
            .unwrap();
            assert_eq!(vertical.rows(), &[0..1, 1..2, 2..3, 3..4, 4..5, 5..6, 6..7]);
            let capacity = vertical.rows_per_page(anchor, screen, true).unwrap();
            assert_eq!(capacity, 3);
            assert_eq!(vertical.page_ranges(capacity), [0..3, 3..6, 6..7]);
            assert!(
                layout_measured_candidate_popup(&vertical, 0..3, anchor, screen)
                    .unwrap()
                    .chevron
                    .is_none()
            );
        }
    }

    #[test]
    fn clipped_word_needs_ellipsis_room_but_unclipped_word_does_not() {
        let long_word = [measure(200)];
        let pack = |cells: &[CellMeasure], width| {
            pack_l1_rows(
                cells,
                width,
                96,
                Presentation::default(),
                8,
                ELLIPSIS_WIDTH_PX,
            )
        };
        // At 96 DPI, the 8 px ordinal and panel/cell chrome consume 60 px.
        assert!(pack(&long_word, 61).is_none());
        assert!(pack(&long_word, 71).is_none());
        let rows = pack(&long_word, 72).unwrap();
        let page =
            layout_measured_candidate_popup(&rows, 0..1, work(0, 20), work(72, 100)).unwrap();
        let word = page.popup.cells[0].word;
        assert_eq!(word.right - word.left, 12);

        let rows = pack(&[measure(1)], 61).unwrap();
        let page =
            layout_measured_candidate_popup(&rows, 0..1, work(0, 20), work(61, 100)).unwrap();
        let word = page.popup.cells[0].word;
        assert_eq!(word.right - word.left, 1);
    }

    #[test]
    fn measured_rows_scale_at_96_144_192_dpi_and_clamp_to_narrow_work_area() {
        for (dpi, fixed_width, narrow_width, ordinal, word, height) in [
            (96, 398, 176, 8, 45, 20),
            (144, 597, 265, 12, 68, 30),
            (192, 796, 352, 16, 90, 40),
        ] {
            let cells = (0..5)
                .map(|_| CellMeasure {
                    ordinal_width: ordinal,
                    word_width: word,
                    height,
                })
                .collect::<Vec<_>>();
            let wide = pack_l1_rows(
                &cells,
                1000,
                dpi,
                Presentation::default(),
                8,
                ELLIPSIS_WIDTH_PX,
            )
            .unwrap();
            assert_eq!(wide.panel_width_px(), fixed_width);
            assert_eq!(wide.rows(), &[0..5]);
            let narrow = pack_l1_rows(
                &cells,
                narrow_width,
                dpi,
                Presentation {
                    max_width_dip: Some(520),
                    ..Default::default()
                },
                8,
                ELLIPSIS_WIDTH_PX,
            )
            .unwrap();
            assert_eq!(narrow.panel_width_px(), narrow_width);
            assert_eq!(narrow.rows(), &[0..2, 2..4, 4..5]);
            assert!(pack_l1_rows(
                &cells,
                1,
                dpi,
                Presentation::default(),
                8,
                ELLIPSIS_WIDTH_PX
            )
            .is_none());
        }
    }

    #[test]
    fn expanded_pages_use_one_side_and_account_for_the_independent_header() {
        let cells = (0..12).map(|_| measure(900)).collect::<Vec<_>>();
        let plain = pack_l1_rows(
            &cells,
            900,
            96,
            Presentation::default(),
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        let header = pack_l1_rows(
            &cells,
            900,
            96,
            Presentation {
                header_height: 18,
                ..Default::default()
            },
            8,
            ELLIPSIS_WIDTH_PX,
        )
        .unwrap();
        let anchor = work(0, 20);
        let screen = work(900, 120);
        assert_eq!(plain.rows_per_page(anchor, screen, true), Some(3));
        let capacity = header.rows_per_page(anchor, screen, true).unwrap();
        assert_eq!(capacity, 2);
        let pages = header.page_ranges(capacity);
        assert_eq!(pages, [0..2, 2..4, 4..6, 6..8, 8..10, 10..12]);
        let page =
            layout_measured_candidate_popup(&header, pages[0].clone(), anchor, screen).unwrap();
        assert_eq!(page.popup.bounds.top, 22);
        assert_eq!(
            page.popup.header.unwrap().bottom + 2,
            page.popup.cells[0].bounds.top
        );
        assert!(layout_measured_candidate_popup(&header, 0..3, anchor, screen).is_none());
        assert!(layout_measured_candidate_popup(&header, 0..13, anchor, screen).is_none());
        assert_eq!(header.rows_per_page(anchor, work(900, 600), true), Some(5));
        assert_eq!(header.page_ranges(5), [0..5, 5..10, 10..12]);

        let near_bottom = RECT {
            top: 94,
            bottom: 120,
            ..anchor
        };
        let above = layout_measured_candidate_popup(&header, 0..2, near_bottom, screen).unwrap();
        assert_eq!(above.popup.bounds.bottom, 92);
        let neither = RECT {
            top: 40,
            bottom: 80,
            ..anchor
        };
        assert_eq!(header.rows_per_page(neither, screen, true), None);
        assert!(layout_measured_candidate_popup(&header, 0..1, neither, screen).is_none());
    }
}
