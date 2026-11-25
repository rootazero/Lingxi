use crate::{
    candidate_layout::{layout_measured_candidate_popup, L1PageLayout, L1Rows},
    keys::{Draft, Key},
};
use std::{ops::Range, rc::Rc};
use windows::Win32::Foundation::RECT;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Selection {
    pub index: usize,
    pub expanded: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CandidateHit {
    pub view_id: u64,
    pub action: CandidateHitAction,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CandidateHitAction {
    Select(usize),
    ToggleExpanded,
}

pub(crate) struct CandidateView {
    pub view_id: u64,
    pub draft: Rc<Draft>,
    pub selection: Selection,
    pub layout: L1PageLayout,
    pub active_numbers: Range<usize>,
    pub current_page: usize,
    pages: Vec<Range<usize>>,
    rows: Rc<L1Rows>,
    anchor: RECT,
    work: RECT,
}

impl CandidateView {
    pub fn new(
        view_id: u64,
        draft: Rc<Draft>,
        rows: Rc<L1Rows>,
        selection: Selection,
        anchor: RECT,
        work: RECT,
    ) -> Option<Self> {
        let pages = rows.page_ranges(rows.rows_per_page(anchor, work, selection.expanded)?);
        let current_page = pages
            .iter()
            .position(|page| page.contains(&selection.index))?;
        let page = pages[current_page].clone();
        let active_numbers = if draft.vertical {
            page.clone()
        } else {
            rows.rows()
                .iter()
                .find(|row| row.contains(&selection.index))?
                .clone()
        };
        let mut layout = layout_measured_candidate_popup(&rows, page, anchor, work)?;
        if rows.rows().len() < 2
            || (!selection.expanded && rows.rows_per_page(anchor, work, true) == Some(1))
        {
            layout.chevron = None;
        }
        Some(Self {
            view_id,
            draft,
            selection,
            layout,
            active_numbers,
            current_page,
            pages,
            rows,
            anchor,
            work,
        })
    }

    pub fn matches(
        &self,
        draft: &Rc<Draft>,
        rows: &Rc<L1Rows>,
        selection: Selection,
        anchor: RECT,
        work: RECT,
    ) -> bool {
        Rc::ptr_eq(&self.draft, draft)
            && Rc::ptr_eq(&self.rows, rows)
            && self.selection == selection
            && self.anchor == anchor
            && self.work == work
    }

    pub fn at_anchor(&self, anchor: RECT) -> bool {
        self.anchor == anchor
    }

    pub fn number_target(&self, ordinal: usize) -> Option<usize> {
        let index = self
            .active_numbers
            .start
            .checked_add(ordinal.checked_sub(1)?)?;
        self.active_numbers.contains(&index).then_some(index)
    }

    pub fn page_starts(&self) -> Vec<u32> {
        self.pages.iter().map(|page| page.start as u32).collect()
    }

    pub fn navigate(&self, key: Key) -> Option<Selection> {
        let Selection { index, expanded } = self.selection;
        let count = self.draft.candidates.len();
        let page = match key {
            Key::Expand if !expanded => return self.toggle_expanded(),
            Key::Collapse if expanded => return self.toggle_expanded(),
            Key::PageForward | Key::Expand => self.current_page + 1,
            Key::PageBackward | Key::Collapse => self.current_page.checked_sub(1)?,
            Key::Next if count > 1 => {
                return Some(Selection {
                    index: (index + 1) % count,
                    expanded,
                })
            }
            Key::Previous if count > 1 => {
                return Some(Selection {
                    index: (index + count - 1) % count,
                    expanded,
                })
            }
            _ => return None,
        };
        Some(Selection {
            index: self.pages.get(page)?.start,
            expanded,
        })
    }

    pub fn toggle_expanded(&self) -> Option<Selection> {
        self.layout.chevron?;
        Some(Selection {
            expanded: !self.selection.expanded,
            ..self.selection
        })
    }

    pub fn hit_test(&self, x: i32, y: i32) -> Option<CandidateHit> {
        let contains = |r: RECT| r.left <= x && x < r.right && r.top <= y && y < r.bottom;
        let action = if self.layout.chevron.is_some_and(contains) {
            CandidateHitAction::ToggleExpanded
        } else {
            let offset = self
                .layout
                .popup
                .cells
                .iter()
                .position(|cell| contains(cell.bounds))?;
            CandidateHitAction::Select(self.layout.page.start + offset)
        };
        Some(CandidateHit {
            view_id: self.view_id,
            action,
        })
    }

    pub fn validate_hit(&self, hit: CandidateHit) -> Option<CandidateHitAction> {
        if self.view_id != hit.view_id {
            return None;
        }
        match hit.action {
            CandidateHitAction::Select(index) if self.layout.page.contains(&index) => {
                Some(hit.action)
            }
            CandidateHitAction::ToggleExpanded if self.layout.chevron.is_some() => Some(hit.action),
            _ => None,
        }
    }
}
