use crate::{
    candidate_layout::{
        layout_candidate_supplements, layout_measured_candidate_popup, CellMeasure, L1PageLayout,
        L1Rows, SupplementLayout,
    },
    keys::{Draft, Key},
};
use std::{ops::Range, rc::Rc};
use windows::Win32::Foundation::RECT;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Selection {
    pub index: usize,
    pub expanded: bool,
    pub top_row: usize,
    pub supplement: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CandidateHit {
    pub view_id: u64,
    pub action: CandidateHitAction,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CandidateHitAction {
    Select(usize),
    SelectSupplement(u64),
    ToggleExpanded,
}

// Opaque identity supplied by the validated L2 publication, never derived from text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SupplementCandidate {
    pub token: u64,
    pub local_count: usize,
    pub text: String,
}

pub(crate) struct VisibleSupplements {
    pub layout: SupplementLayout,
    pub candidates: Vec<SupplementCandidate>,
}

pub(crate) struct CandidateView {
    pub view_id: u64,
    pub draft: Rc<Draft>,
    pub selection: Selection,
    pub layout: L1PageLayout,
    pub supplements: Option<VisibleSupplements>,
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
        let limit = rows.rows_per_page(anchor, work, selection.expanded)?;
        let pages = if selection.expanded && !draft.vertical {
            let all = rows.rows();
            let row = all.partition_point(|r| r.end <= selection.index);
            let first = selection
                .top_row
                .min(row)
                .max((row + 1).saturating_sub(limit));
            let before = all.get(..first)?;
            before
                .chunks(limit)
                .chain(all[first..].chunks(limit))
                .map(|chunk| chunk[0].start..chunk[chunk.len() - 1].end)
                .collect()
        } else {
            rows.page_ranges(limit)
        };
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
            supplements: None,
            active_numbers,
            current_page,
            pages,
            rows,
            anchor,
            work,
        })
    }

    pub fn attach_supplements(&mut self, measured: Vec<(SupplementCandidate, CellMeasure)>) {
        self.supplements = None;
        if self.selection.expanded || self.current_page != 0 {
            return;
        }
        let first_row = self.active_numbers.clone();
        let mut accepted = Vec::new();
        let mut measures = Vec::new();
        for (candidate, measure) in measured {
            if candidate.local_count != self.active_numbers.len()
                || candidate.text.is_empty()
                || self.draft.candidates[first_row.clone()].contains(&candidate.text)
                || accepted.iter().any(|other: &SupplementCandidate| {
                    other.token == candidate.token || other.text == candidate.text
                })
            {
                continue;
            }
            accepted.push(candidate);
            measures.push(measure);
            if accepted.len() == 2 {
                break;
            }
        }
        let Some(layout) = layout_candidate_supplements(
            &self.rows,
            &self.layout,
            &measures,
            self.anchor,
            self.work,
            self.selection.expanded,
        ) else {
            return;
        };
        accepted.truncate(layout.cells.len());
        self.supplements = Some(VisibleSupplements {
            layout,
            candidates: accepted,
        });
    }

    pub fn chevron(&self) -> Option<RECT> {
        self.supplements
            .as_ref()
            .map_or(self.layout.chevron, |overlay| overlay.layout.chevron)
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

    pub fn supplement_number(&self, number: usize) -> Option<u64> {
        let offset = number.checked_sub(self.active_numbers.len() + 1)?;
        Some(self.supplements.as_ref()?.candidates.get(offset)?.token)
    }

    pub fn number_target(&self, ordinal: usize) -> Option<usize> {
        let index = self
            .active_numbers
            .start
            .checked_add(ordinal.checked_sub(1)?)?;
        self.active_numbers.contains(&index).then_some(index)
    }

    pub fn page_starts(&self) -> Vec<u32> {
        let extra = self.supplements.as_ref().map_or(0, |o| o.candidates.len());
        self.pages
            .iter()
            .map(|page| {
                if page.start == 0 {
                    0
                } else {
                    (page.start + extra) as u32
                }
            })
            .collect()
    }

    pub fn navigate(&self, key: Key) -> Option<Selection> {
        let Selection {
            index,
            expanded,
            supplement,
            ..
        } = self.selection;
        let count = self.draft.candidates.len();
        let rows = self.rows.rows();
        let top_row = if expanded {
            rows.partition_point(|r| r.end <= self.layout.page.start)
        } else {
            0
        };
        let local = |index| Selection {
            index,
            expanded,
            top_row,
            supplement: None,
        };
        if let Some(overlay) = &self.supplements {
            let words = &overlay.candidates;
            let select = |offset: usize| {
                Some(Selection {
                    supplement: Some(words.get(offset)?.token),
                    ..self.selection
                })
            };
            if let Some(token) = supplement {
                let offset = words.iter().position(|word| word.token == token)?;
                match key {
                    Key::Next if offset + 1 < words.len() => return select(offset + 1),
                    Key::Next => return Some(local(self.active_numbers.end % count)),
                    Key::Previous if offset > 0 => return select(offset - 1),
                    Key::Previous => return Some(local(self.active_numbers.end - 1)),
                    _ => {}
                }
            } else if matches!(key, Key::Next) && index + 1 == self.active_numbers.end {
                return select(0);
            }
        }
        let page = match key {
            Key::Down if !expanded && !self.draft.vertical => return self.toggle_expanded(),
            Key::Up if !expanded && !self.draft.vertical => self.current_page.checked_sub(1)?,
            Key::Expand if !expanded => return self.toggle_expanded(),
            Key::Collapse if expanded => return self.toggle_expanded(),
            Key::Down | Key::Up if expanded && !self.draft.vertical => {
                let row = rows.partition_point(|r| r.end <= index);
                let target = if matches!(key, Key::Down) {
                    row + 1
                } else if row == 0 {
                    return self.toggle_expanded();
                } else {
                    row - 1
                };
                let next = rows.get(target)?;
                let index = (next.start + index - rows[row].start).min(next.end - 1);
                return Some(Selection {
                    top_row: top_row.min(target),
                    ..local(index)
                });
            }
            Key::PageForward | Key::Expand => self.current_page + 1,
            Key::PageBackward | Key::Collapse => self.current_page.checked_sub(1)?,
            Key::Next if count > 1 => return Some(local((index + 1) % count)),
            Key::Previous if count > 1 => return Some(local((index + count - 1) % count)),
            _ => return None,
        };
        let mut target = local(self.pages.get(page)?.start);
        if expanded {
            target.top_row = rows.partition_point(|r| r.end <= target.index);
        }
        Some(target)
    }

    pub fn toggle_expanded(&self) -> Option<Selection> {
        self.chevron()?;
        Some(Selection {
            expanded: !self.selection.expanded,
            index: self.selection.index,
            // Each collapsed horizontal page is one measured local row.
            top_row: if self.selection.expanded {
                0
            } else {
                self.current_page
            },
            supplement: None,
        })
    }

    pub fn selected_index(&self) -> usize {
        self.supplements
            .as_ref()
            .and_then(|o| {
                o.candidates
                    .iter()
                    .position(|w| Some(w.token) == self.selection.supplement)
            })
            .map_or(self.selection.index, |offset| {
                self.active_numbers.end + offset
            })
    }

    pub fn hit_test(&self, x: i32, y: i32) -> Option<CandidateHit> {
        let contains = |r: RECT| r.left <= x && x < r.right && r.top <= y && y < r.bottom;
        let supplement = self.supplements.as_ref().and_then(|overlay| {
            let index = overlay
                .layout
                .cells
                .iter()
                .position(|cell| contains(cell.bounds))?;
            Some(overlay.candidates.get(index)?.token)
        });
        let action = if self.chevron().is_some_and(contains) {
            CandidateHitAction::ToggleExpanded
        } else if let Some(token) = supplement {
            CandidateHitAction::SelectSupplement(token)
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
            CandidateHitAction::SelectSupplement(token)
                if self.supplements.as_ref().is_some_and(|overlay| {
                    overlay
                        .candidates
                        .iter()
                        .any(|candidate| candidate.token == token)
                }) =>
            {
                Some(hit.action)
            }
            CandidateHitAction::ToggleExpanded if self.chevron().is_some() => Some(hit.action),
            _ => None,
        }
    }
}
