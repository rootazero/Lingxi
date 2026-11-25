use windows::Win32::Foundation::RECT;

pub(crate) struct CellMeasure {
    pub ordinal_width: i32,
    pub word_width: i32,
    pub height: i32,
}

pub(crate) struct CellLayout {
    pub bounds: RECT,
    pub ordinal: RECT,
    pub word: RECT,
}

pub(crate) struct PopupLayout {
    pub bounds: RECT,
    pub cells: Vec<CellLayout>,
    pub header: Option<RECT>,
}

#[derive(Default)]
pub(crate) struct Presentation {
    pub vertical: bool,
    pub max_width_dip: Option<u32>,
    pub header_height: i32,
}

pub(crate) fn layout_candidate_popup(
    cells: &[CellMeasure],
    anchor: RECT,
    work: RECT,
    dpi: u32,
    presentation: Presentation,
) -> Option<PopupLayout> {
    if cells.is_empty()
        || dpi == 0
        || cells
            .iter()
            .any(|cell| cell.ordinal_width <= 0 || cell.word_width < 0 || cell.height <= 0)
    {
        return None;
    }

    // Bounds and intermediate sums use i64 so even an extreme screen origin or
    // text measurement cannot wrap. RECTs and window dimensions remain i32.
    let scaled = |points| (points * i64::from(dpi) + 48) / 96;
    let outer = scaled(4);
    let inset = scaled(6);
    let gap = scaled(2);
    let label_gap = scaled(4);
    let available_width = (i64::from(work.right) - i64::from(work.left)).min(i32::MAX.into());
    let available_height = (i64::from(work.bottom) - i64::from(work.top)).min(i32::MAX.into());
    let available_width = match presentation.max_width_dip {
        Some(width) => available_width.min(scaled(i64::from(width))),
        None => available_width,
    };
    let inner_width = available_width - 2 * outer;
    let header_height = i64::from(presentation.header_height.max(0));
    let header_space = if header_height > 0 {
        header_height + gap
    } else {
        0
    };
    let row_height = i64::from(cells.iter().map(|cell| cell.height).max()?) + 2 * scaled(4);
    let min_width = |cell: &CellMeasure| 2 * inset + i64::from(cell.ordinal_width) + label_gap;
    let row_fixed_width =
        |row: &[CellMeasure]| row.iter().map(min_width).sum::<i64>() + (row.len() as i64 - 1) * gap;
    let row_word_width = |row: &[CellMeasure]| {
        row.iter()
            .map(|cell| i64::from(cell.word_width))
            .sum::<i64>()
    };

    // Prefer the fewest rows that keep every word at full width. If none
    // fit, keep every ordinal and maximize the worst row's retained text share.
    let mut columns = None;
    let mut best_share = -1;
    let maximum_columns = if presentation.vertical {
        1
    } else {
        cells.len()
    };
    for count in (1..=maximum_columns).rev() {
        let rows = cells.len().div_ceil(count) as i64;
        if 2 * outer + header_space + rows * row_height + (rows - 1) * gap > available_height {
            break;
        }
        const FULL_SHARE: i64 = 1_000_000;
        let mut share = FULL_SHARE;
        for row in cells.chunks(count) {
            let room = inner_width - row_fixed_width(row);
            if room < 0 {
                share = -1;
                break;
            }
            let words = row_word_width(row);
            if words > room {
                share = share.min(room * FULL_SHARE / words);
            }
        }
        if share > best_share {
            best_share = share;
            columns = Some(count);
        }
        if share == FULL_SHARE {
            break;
        }
    }
    let columns = columns?;

    let local_rect = |left: i64, top: i64, right: i64, bottom: i64| RECT {
        left: left as i32,
        top: top as i32,
        right: right as i32,
        bottom: bottom as i32,
    };
    let mut positions = Vec::with_capacity(cells.len());
    let mut width = 0;
    let mut top = outer + header_space;
    for row in cells.chunks(columns) {
        let mut natural_words = row_word_width(row);
        let mut allocated_words = natural_words.min(inner_width - row_fixed_width(row));
        let mut left = outer;
        let bottom = top + row_height;
        for cell in row {
            let natural_word = i64::from(cell.word_width);
            let word_width = if natural_words == 0 {
                0
            } else {
                allocated_words * natural_word / natural_words
            };
            natural_words -= natural_word;
            allocated_words -= word_width;
            let ordinal_left = left + inset;
            let ordinal_right = ordinal_left + i64::from(cell.ordinal_width);
            let word_left = ordinal_right + label_gap;
            let word_right = word_left + word_width;
            let right = word_right + inset;
            positions.push(CellLayout {
                bounds: local_rect(left, top, right, bottom),
                ordinal: local_rect(ordinal_left, top, ordinal_right, bottom),
                word: local_rect(word_left, top, word_right, bottom),
            });
            width = width.max(right + outer);
            left = right + gap;
        }
        top = bottom + gap;
    }
    let height = top - gap + outer;

    let left = i64::from(anchor.left).clamp(i64::from(work.left), i64::from(work.right) - width);
    let above = i64::from(anchor.top) - gap;
    let below = i64::from(anchor.bottom) + gap;
    let room_below = i64::from(work.bottom) - below;
    let room_above = above - i64::from(work.top);
    let y = if room_below >= height || (room_above < height && room_below >= room_above) {
        below
    } else {
        above - height
    };
    let y = y.clamp(i64::from(work.top), i64::from(work.bottom) - height);
    Some(PopupLayout {
        bounds: local_rect(left, y, left + width, y + height),
        cells: positions,
        header: (header_height > 0).then(|| {
            local_rect(
                outer + inset,
                outer,
                (width - outer - inset).max(outer + inset),
                outer + header_height,
            )
        }),
    })
}
