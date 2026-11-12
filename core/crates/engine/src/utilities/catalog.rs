//! Streamed catalogs retain identity and rank only; bodies live in the visible snapshot.
use std::collections::HashSet;

use super::{ToolItem, ToolKind};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CatalogItem {
    pub item: ToolItem,
    pub abbreviation: Option<String>,
    pub name: Option<String>,
}

#[derive(Debug)]
pub(super) struct CatalogSearch {
    pub search_id: u64,
    pub revision: u64,
    kind: ToolKind,
    query: String,
    seen: HashSet<String>,
    matches: Vec<(u8, String)>,
    pub complete: bool,
    offset: usize,
}

impl CatalogSearch {
    pub fn new(search_id: u64, revision: u64, kind: ToolKind, query: &str) -> Self {
        Self {
            search_id,
            revision,
            kind,
            query: query.to_lowercase(),
            seen: HashSet::new(),
            matches: Vec::new(),
            complete: false,
            offset: 0,
        }
    }

    pub fn append(&mut self, items: Vec<CatalogItem>, complete: bool) -> Result<(), ()> {
        let limit = if self.kind == ToolKind::Clipboard {
            20
        } else {
            1000
        };
        let mut batch_ids = HashSet::new();
        if self.complete
            || items.len() > 50
            || self.seen.len() + items.len() > limit
            || items.iter().any(|entry| {
                let item = &entry.item;
                item.kind != self.kind
                    || item.id.is_empty()
                    || item.id.len() > 1024
                    || item.label.chars().count() > 16 * 1024
                    || (self.kind == ToolKind::Phrase && item.text.chars().count() > 16 * 1024)
                    || (self.kind == ToolKind::Clipboard && item.text.len() > 64 * 1024)
                    || entry
                        .abbreviation
                        .as_ref()
                        .is_some_and(|s| s.chars().count() > 16 * 1024)
                    || entry
                        .name
                        .as_ref()
                        .is_some_and(|s| s.chars().count() > 16 * 1024)
                    || self.seen.contains(&item.id)
                    || !batch_ids.insert(item.id.clone())
            })
        {
            return Err(());
        }
        for entry in items {
            let rank = if self.query.is_empty()
                || entry
                    .abbreviation
                    .as_ref()
                    .is_some_and(|s| !s.is_empty() && s.to_lowercase().contains(&self.query))
            {
                Some(0)
            } else if entry
                .name
                .as_deref()
                .unwrap_or(&entry.item.label)
                .to_lowercase()
                .contains(&self.query)
            {
                Some(1)
            } else if entry.item.text.to_lowercase().contains(&self.query) {
                Some(2)
            } else {
                None
            };
            self.seen.insert(entry.item.id.clone());
            if let Some(rank) = rank {
                self.matches.push((rank, entry.item.id));
            }
        }
        self.complete = complete;
        if complete {
            self.matches.sort_by_key(|(rank, _)| *rank);
        }
        Ok(())
    }

    pub fn page(&mut self, delta: i32) {
        if !self.complete {
            return;
        }
        let last = self.matches.len().saturating_sub(1) / 50 * 50;
        self.offset = self
            .offset
            .saturating_add_signed((delta as isize).saturating_mul(50))
            .min(last);
    }

    pub fn requested(&self) -> Vec<String> {
        if !self.complete {
            return Vec::new();
        }
        self.matches
            .iter()
            .skip(self.offset)
            .take(50)
            .map(|(_, id)| id.clone())
            .collect()
    }
    pub fn has_more(&self) -> bool {
        self.complete && self.offset + 50 < self.matches.len()
    }
}
