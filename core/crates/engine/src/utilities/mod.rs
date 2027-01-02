use pinyin::InputScheme;
use std::collections::HashMap;

use crate::{Engine, Frame, KeyEvent, SelectionIntent};

mod calculator;
mod catalog;
pub use catalog::CatalogItem;
mod date_time;
mod numerals;
pub mod translation;
mod translation_session;
pub use translation_session::{TranslationCommand, TranslationSnapshot};

pub use calculator::{Calculation, CalculatorError, evaluate};
pub use date_time::{DateTimeSnapshot, date_candidates};
pub use numerals::numeral_candidates;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct UtilityConfig {
    pub dates_enabled: bool,
    pub v_shortcuts_enabled: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum UtilityMode {
    #[default]
    Closed,
    Tool,
    Translation,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToolKind {
    Emoji,
    Symbol,
    Clipboard,
    Phrase,
    Calculator,
    DateTime,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToolItem {
    pub id: String,
    pub label: String,
    pub text: String,
    pub kind: ToolKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ToolToken(u64);

impl ToolToken {
    pub fn from_raw(value: u64) -> Self {
        Self(value)
    }

    pub fn get(self) -> u64 {
        self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CommitOrigin {
    L1,
    L2,
    EnglishDirect,
    Emoji,
    Symbol,
    DateTime,
    Calculator,
    Number,
    Phrase,
    Clipboard,
    Translation,
    Raw,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FormatPolicy {
    Eligible,
    PreserveRaw,
    PreserveAsciiStructure,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CommitPlan {
    pub id: u64,
    pub target_token: u64,
    pub text: String,
    pub origin: CommitOrigin,
    pub format: FormatPolicy,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UtilityItem {
    pub item: ToolItem,
    pub token: ToolToken,
    pub snapshot_revision: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UtilityFrame {
    pub revision: u64,
    pub mode: UtilityMode,
    pub query: String,
    pub items: Vec<UtilityItem>,
    pub selected_index: Option<usize>,
    pub has_more: bool,
    pub notice: Option<String>,
    pub requested_item_ids: Vec<String>,
    pub translation: Option<TranslationSnapshot>,
    pub formatted: Option<crate::commit_format::FormattedCommit>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UtilityEvent {
    Translation(TranslationCommand),
    Configure(UtilityConfig),
    Input {
        event: KeyEvent,
        selection_intent: SelectionIntent,
    },
    Open(ToolKind),
    Close,
    Search(String),
    Move(i32),
    Page(i32),
    Freeze,
    Refresh,
    DateTime(DateTimeSnapshot),
    FormatCommit {
        text: String,
        han_latin: bool,
        han_digit: bool,
        left: Option<String>,
        right: Option<String>,
        policy: FormatPolicy,
    },
    LoadEmojiSearch(String),
    ReplaceItems(Vec<ToolItem>),
    BeginCatalogSearch {
        search_id: u64,
        catalog_revision: u64,
        query: String,
    },
    SearchCatalogBatch {
        search_id: u64,
        items: Vec<CatalogItem>,
        complete: bool,
    },
    ReplaceCatalogItems {
        search_id: u64,
        catalog_revision: u64,
        items: Vec<ToolItem>,
    },

    Select(ToolToken),
    CommitApplied {
        plan_id: u64,
        applied: bool,
    },
    TargetChanged(u64),
    PrivacyChanged(bool),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct UtilityContext {
    pub now_ms: u64,
    pub target_token: u64,
    pub secure: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UtilityUpdate {
    pub frame: Frame,
    pub utility: UtilityFrame,
    pub commit: Option<CommitPlan>,
}

#[derive(Clone, Debug)]
struct TokenRecord {
    target_token: u64,
    kind: ToolKind,
    revision: u64,
    item_id: String,
    text: String,
}

#[derive(Default)]
pub struct UtilitySession {
    translation: Option<TranslationSnapshot>,
    suspended_translations: HashMap<u64, TranslationSnapshot>,
    suspended_composition: Option<crate::composition::Composition>,
    config: UtilityConfig,
    mode: UtilityMode,
    tool_kind: Option<ToolKind>,
    revision: u64,
    query: String,
    items: Vec<UtilityItem>,
    selected_index: Option<usize>,
    has_more: bool,
    notice: Option<String>,
    requested_item_ids: Vec<String>,
    formatted: Option<crate::commit_format::FormattedCommit>,
    tokens: HashMap<ToolToken, TokenRecord>,
    next_token: u64,
    next_plan: u64,
    target_token: u64,
    pending_plan: Option<CommitPlan>,
    frozen: bool,
    snapshot: Option<DateTimeSnapshot>,
    inline: bool,
    calculator_raw: Option<String>,
    deferred_snapshot: Option<DateTimeSnapshot>,
    secure: bool,
    emoji_search: Option<crate::EmojiSearchIndex>,
    search_offset: usize,
    search_total: usize,
    search_words: Vec<String>,
    catalog: Option<catalog::CatalogSearch>,
    catalog_mode: bool,
    last_catalog_search: Option<u64>,
    phrase_revision: Option<u64>,
    clipboard_revision: Option<u64>,
}

impl UtilitySession {
    /// Drop modal state and suspended drafts without losing installed resources or preferences.
    pub fn invalidate_input_mode(&mut self) {
        let mut next = Self::new();
        next.config = self.config;
        next.emoji_search = self.emoji_search.take();
        next.last_catalog_search = self.last_catalog_search;
        next.phrase_revision = self.phrase_revision;
        next.clipboard_revision = self.clipboard_revision;
        next.next_token = self.next_token;
        next.next_plan = self.next_plan;
        next.secure = self.secure;
        *self = next;
    }
    pub fn new() -> Self {
        Self {
            next_token: 1,
            next_plan: 1,
            ..Self::default()
        }
    }

    /// A same-target, non-secure clock update can only affect the inline overlay.
    /// Some reports whether the host needs a new frame. None requires full processing.
    pub fn process_host_clock(
        &mut self,
        engine: &mut Engine,
        snapshot: &DateTimeSnapshot,
        context: UtilityContext,
    ) -> Option<bool> {
        if context.secure || self.target_token != context.target_token {
            return None;
        }
        self.formatted = None;
        self.update_clock(snapshot);
        Some(self.publish_inline(engine))
    }

    fn update_clock(&mut self, snapshot: &DateTimeSnapshot) {
        if self.frozen {
            self.deferred_snapshot = Some(snapshot.clone());
        } else if self.snapshot.as_ref() != Some(snapshot) {
            self.snapshot = Some(snapshot.clone());
            self.revision = self.revision.wrapping_add(1);
            self.refresh_items();
        }
    }

    pub fn process(
        &mut self,
        engine: &mut Engine,
        event: UtilityEvent,
        context: UtilityContext,
    ) -> UtilityUpdate {
        // Formatting observes neither focus nor input state: the host uses it after
        // a candidate has already committed and may have a different utility target.
        if let UtilityEvent::FormatCommit {
            text,
            han_latin,
            han_digit,
            left,
            right,
            policy,
        } = &event
        {
            let mut utility = self.frame();
            utility.formatted = Some(crate::commit_format::format_commit(
                text,
                crate::commit_format::SpacingOptions {
                    han_latin: *han_latin,
                    han_digit: *han_digit,
                },
                &crate::commit_format::AdjacentText {
                    left: left.clone(),
                    right: right.clone(),
                },
                *policy,
            ));
            return UtilityUpdate {
                utility,
                ..UtilityUpdate::default()
            };
        }
        self.formatted = None;
        if self.target_token != context.target_token {
            if let Some(mut snapshot) = self.translation.take() {
                snapshot.draft.suspended = true;
                snapshot.result = None;
                snapshot.can_commit = false;
                snapshot.status = "suspended".into();
                if !snapshot.draft.text.is_empty() || !snapshot.draft.pending_pinyin.is_empty() {
                    self.suspended_translations.clear();
                    self.suspended_translations
                        .insert(self.target_token, snapshot);
                    self.suspended_composition = Some(engine.draft_composition());
                }
            }
            engine.handle_for_draft(KeyEvent::Escape, SelectionIntent::Passive);
            self.close();
            self.target_token = context.target_token;
        }
        if context.secure {
            self.translation = None;
            self.suspended_translations.clear();
            self.suspended_composition = None;
            engine.handle_for_draft(KeyEvent::Escape, SelectionIntent::Passive);
            self.close();
            self.notice = Some("tools are unavailable in secure input".to_owned());
            return UtilityUpdate {
                utility: self.frame(),
                ..UtilityUpdate::default()
            };
        }
        if let UtilityEvent::Translation(command) = event {
            return self.translation_command(engine, command);
        }
        let mut frame = Frame::default();
        let mut commit = None;
        match event {
            UtilityEvent::Translation(_) => {}
            UtilityEvent::Configure(config) => {
                self.config = config;
                if self.inline {
                    self.refresh_items();
                }
            }
            UtilityEvent::Input {
                event,
                selection_intent,
            } => {
                if self.is_toolbar_shortcut(engine, event) {
                    frame = engine.handle(KeyEvent::Escape);
                    self.close();
                    self.mode = UtilityMode::Tool;
                } else if self.handles_calculator_input(engine, event) {
                    commit = self.calculator_input(engine, event);
                    frame = engine.frame();
                } else {
                    frame = engine.handle_with_all_candidates(event, selection_intent);
                    commit = self.finish_input(engine, context);
                    if commit.is_none() {
                        frame.candidates = engine.candidates(0, usize::MAX);
                    }
                }
            }
            UtilityEvent::Open(kind) => {
                if !engine.keys().is_empty() {
                    self.notice = Some("finish the current composition first".to_owned());
                } else if context.secure {
                    self.notice = Some("tools are unavailable in secure input".to_owned());
                } else {
                    self.catalog = None;
                    self.catalog_mode = false;
                    self.mode = UtilityMode::Tool;
                    self.tool_kind = Some(kind);
                    self.query.clear();
                    self.search_offset = 0;
                    self.search_words.clear();
                    self.notice = None;
                    self.refresh_items();
                }
            }
            UtilityEvent::Close => self.close(),
            UtilityEvent::Search(query) => {
                if self.query != query {
                    self.catalog = None;
                    self.search_words = engine.search_pinyin_words(&query, 8);
                    self.query = query;
                    self.search_offset = 0;
                    self.frozen = false;
                    self.refresh_items();
                }
            }
            UtilityEvent::Move(delta) => {
                self.frozen = true;
                self.move_selection(delta);
            }
            UtilityEvent::Page(delta) => {
                self.frozen = true;
                if let Some(catalog) = &mut self.catalog {
                    catalog.page(delta);
                    self.refresh_items();
                } else if matches!(self.tool_kind, Some(ToolKind::Emoji | ToolKind::Symbol)) {
                    let last = self.search_total.saturating_sub(1) / 50 * 50;
                    self.search_offset = self
                        .search_offset
                        .saturating_add_signed((delta as isize).saturating_mul(50))
                        .min(last);
                    self.refresh_items();
                } else {
                    self.move_selection(delta.saturating_mul(50));
                }
            }
            UtilityEvent::LoadEmojiSearch(resource) => {
                match crate::EmojiSearchIndex::parse(&resource) {
                    Ok(index) => {
                        self.emoji_search = Some(index);
                        self.search_offset = 0;
                        self.notice = None;
                        self.refresh_items();
                    }
                    Err(_) => {
                        self.emoji_search = None;
                        self.invalidate_items();
                        self.notice = Some("Emoji resource is unavailable".into());
                    }
                }
            }
            UtilityEvent::Freeze => self.frozen = true,
            UtilityEvent::Refresh => {
                self.frozen = false;
                if let Some(snapshot) = self.deferred_snapshot.take() {
                    self.snapshot = Some(snapshot);
                }
                self.revision = self.revision.wrapping_add(1);
                self.refresh_items();
            }
            UtilityEvent::DateTime(snapshot) => self.update_clock(&snapshot),
            UtilityEvent::FormatCommit {
                text,
                han_latin,
                han_digit,
                left,
                right,
                policy,
            } => {
                self.formatted = Some(crate::commit_format::format_commit(
                    &text,
                    crate::commit_format::SpacingOptions {
                        han_latin,
                        han_digit,
                    },
                    &crate::commit_format::AdjacentText { left, right },
                    policy,
                ));
            }
            UtilityEvent::BeginCatalogSearch {
                search_id,
                catalog_revision,
                query,
            } => {
                if let Some(kind @ (ToolKind::Clipboard | ToolKind::Phrase)) =
                    self.tool_kind.filter(|_| self.mode == UtilityMode::Tool)
                {
                    let revision = if self.tool_kind == Some(ToolKind::Phrase) {
                        &mut self.phrase_revision
                    } else {
                        &mut self.clipboard_revision
                    };
                    if self.last_catalog_search.is_none_or(|id| search_id > id)
                        && revision.is_none_or(|old| catalog_revision >= old)
                    {
                        *revision = Some(catalog_revision);
                        self.last_catalog_search = Some(search_id);
                        self.query = query;
                        self.catalog_mode = true;
                        self.catalog = Some(catalog::CatalogSearch::new(
                            search_id,
                            catalog_revision,
                            kind,
                            &self.query,
                        ));
                        self.notice = None;
                        self.refresh_items();
                    }
                }
            }
            UtilityEvent::SearchCatalogBatch {
                search_id,
                items,
                complete,
            } => {
                if let Some(catalog) = &mut self.catalog
                    && catalog.search_id == search_id
                    && !catalog.complete
                {
                    if catalog.append(items, complete).is_ok() {
                        self.refresh_items();
                    } else {
                        self.catalog = None;
                        self.invalidate_items();
                        self.notice = Some("invalid catalog batch".into());
                    }
                }
            }
            UtilityEvent::ReplaceCatalogItems {
                search_id,
                catalog_revision,
                items,
            } => {
                if self.catalog.as_ref().is_some_and(|c| {
                    c.complete && c.search_id == search_id && c.revision == catalog_revision
                }) {
                    self.fill_catalog_items(items);
                }
            }
            UtilityEvent::ReplaceItems(items) => {
                if !self.catalog_mode
                    && self.mode == UtilityMode::Tool
                    && items.iter().all(|item| Some(item.kind) == self.tool_kind)
                {
                    self.replace_items(items);
                }
            }

            UtilityEvent::Select(token) => {
                commit = self.select(token);
                if commit.is_some() && self.inline {
                    engine.handle(KeyEvent::Escape);
                }
            }
            UtilityEvent::CommitApplied {
                plan_id,
                applied: _,
            } => {
                if self
                    .pending_plan
                    .as_ref()
                    .is_some_and(|plan| plan.id == plan_id)
                {
                    self.pending_plan = None;
                }
            }
            UtilityEvent::TargetChanged(target_token) => {
                self.close();
                self.target_token = target_token;
            }
            UtilityEvent::PrivacyChanged(secure) => {
                if secure {
                    self.close();
                    self.notice = Some("tools are unavailable in secure input".to_owned());
                }
            }
        }
        self.publish_inline(engine);
        if self.inline {
            frame = engine.frame();
        }
        UtilityUpdate {
            frame,
            utility: self.frame(),
            commit,
        }
    }

    pub fn is_toolbar_shortcut(&self, engine: &Engine, event: KeyEvent) -> bool {
        self.calculator_raw.is_none()
            && self.config.v_shortcuts_enabled
            && matches!(event, KeyEvent::Space)
            && engine.config().scheme == InputScheme::QuanPin
            && engine.keys() == b"v"
    }

    /// Finish the same engine transaction; never process the key twice.
    pub fn finish_input(
        &mut self,
        engine: &mut Engine,
        context: UtilityContext,
    ) -> Option<CommitPlan> {
        self.target_token = context.target_token;
        if let Some(token) = engine.take_selected_utility() {
            let plan = self.select(ToolToken(token));
            self.inline = false;
            engine.set_utility_candidates(Vec::new(), None);
            return plan;
        }
        self.frozen = false;
        if let Some(snapshot) = self.deferred_snapshot.take() {
            self.snapshot = Some(snapshot);
        }
        self.calculator_raw = None;
        if self.secure {
            self.close();
            engine.set_utility_candidates(Vec::new(), None);
            return None;
        }
        self.inline = true;
        self.mode = UtilityMode::Closed;
        self.tool_kind = Some(ToolKind::DateTime);
        self.query = String::from_utf8_lossy(engine.keys()).into_owned();
        self.refresh_items();
        self.publish_inline(engine);
        None
    }

    pub fn freeze_inline(&mut self) {
        if self.inline {
            self.frozen = true;
        }
    }

    pub fn handles_calculator_input(&self, engine: &Engine, event: KeyEvent) -> bool {
        self.calculator_raw.is_some()
            || self.config.v_shortcuts_enabled
                && engine.config().scheme == InputScheme::QuanPin
                && engine.keys() == b"v"
                && matches!(event, KeyEvent::Char(ch) if ch.is_ascii_digit() || matches!(ch, b'(' | b'+' | b'-' | b'.'))
    }

    fn calculator_input(&mut self, engine: &mut Engine, event: KeyEvent) -> Option<CommitPlan> {
        let mut raw = self.calculator_raw.take().unwrap_or_else(|| "v".to_owned());
        match event {
            KeyEvent::Digit(_) | KeyEvent::SelectPinyin(_) => {}
            KeyEvent::Char(ch) => {
                if raw.len() < 258 {
                    raw.push(char::from(ch));
                }
            }
            KeyEvent::Backspace => {
                raw.pop();
            }
            KeyEvent::Enter => {
                engine.handle(KeyEvent::Escape);
                self.close();
                let plan = CommitPlan {
                    id: self.next_plan,
                    target_token: self.target_token,
                    text: raw,
                    origin: CommitOrigin::Raw,
                    format: FormatPolicy::PreserveRaw,
                };
                self.next_plan = self.next_plan.wrapping_add(1);
                self.pending_plan = Some(plan.clone());
                return Some(plan);
            }
            KeyEvent::Space | KeyEvent::Select(_) => {
                let index = match event {
                    KeyEvent::Select(index) => index as usize,
                    _ => 0,
                };
                let plan = self
                    .items
                    .get(index)
                    .map(|item| item.token)
                    .and_then(|token| self.select(token));
                self.calculator_raw = Some(raw);
                if plan.is_some() {
                    self.calculator_raw = None;
                    self.inline = false;
                    engine.set_utility_candidates(Vec::new(), None);
                    engine.handle(KeyEvent::Escape);
                }
                return plan;
            }
            KeyEvent::Escape => {
                engine.handle(KeyEvent::Escape);
                self.close();
                return None;
            }
        }
        if raw == "v" || raw.is_empty() {
            self.close();
            engine.set_utility_candidates(Vec::new(), None);
            if raw.is_empty() {
                engine.handle(KeyEvent::Escape);
            }
            return None;
        }
        self.inline = true;
        self.tool_kind = Some(ToolKind::Calculator);
        self.query = raw[1..].to_owned();
        self.calculator_raw = Some(raw);
        self.frozen = false;
        self.refresh_items();
        self.publish_inline(engine);
        None
    }

    pub fn apply_inline_candidates(&self, frame: &mut Frame) {
        frame
            .candidates
            .retain(|candidate| !matches!(candidate.kind, crate::CandidateKind::Utility { .. }));
        if self.inline {
            let span = self.query.len() as u16;
            let at = frame.candidates.len().min(1);
            frame.candidates.splice(
                at..at,
                self.items.iter().map(|item| crate::Candidate {
                    text: crate::TextRef::Owned(item.item.text.clone()),
                    key_span: span,
                    kind: crate::CandidateKind::Utility {
                        token: item.token.get(),
                    },
                }),
            );
        }
    }

    fn publish_inline(&self, engine: &mut Engine) -> bool {
        use crate::{Candidate, CandidateKind, TextRef};
        let candidates = if self.inline {
            self.items
                .iter()
                .map(|item| Candidate {
                    text: TextRef::Owned(item.item.text.clone()),
                    key_span: engine.keys().len() as u16,
                    kind: CandidateKind::Utility {
                        token: item.token.get(),
                    },
                })
                .collect()
        } else {
            Vec::new()
        };
        engine.replace_utility_candidates(candidates, self.calculator_raw.clone())
    }

    pub fn frame_snapshot(&self) -> UtilityFrame {
        self.frame()
    }

    pub fn pending_plan(&self) -> Option<&CommitPlan> {
        self.pending_plan.as_ref()
    }

    pub fn is_inline(&self) -> bool {
        self.inline
    }

    pub fn target_token(&self) -> u64 {
        self.target_token
    }

    pub fn set_context(&mut self, context: UtilityContext) {
        if self.target_token != context.target_token || context.secure {
            self.close();
        }
        self.target_token = context.target_token;
        self.secure = context.secure;
    }

    pub fn config(&self) -> UtilityConfig {
        self.config
    }

    fn close(&mut self) {
        self.catalog = None;
        self.catalog_mode = false;
        self.inline = false;
        self.calculator_raw = None;
        self.mode = UtilityMode::Closed;
        self.tool_kind = None;
        self.frozen = false;
        self.query.clear();
        self.invalidate_items();
        self.notice = None;
    }

    fn invalidate_items(&mut self) {
        self.revision = self.revision.wrapping_add(1);
        self.items.clear();
        self.selected_index = None;
        self.has_more = false;
        self.requested_item_ids.clear();
        self.tokens.clear();
        self.pending_plan = None;
    }

    fn refresh_items(&mut self) {
        self.invalidate_items();
        if let Some(catalog) = &self.catalog {
            self.requested_item_ids = catalog.requested();
            self.has_more = catalog.has_more();
            return;
        }
        let Some(kind) = self.tool_kind else { return };
        if matches!(kind, ToolKind::Emoji | ToolKind::Symbol) {
            let Some(index) = &self.emoji_search else {
                self.notice = Some("Emoji resource is unavailable".into());
                return;
            };
            let page = index.search_category(
                &self.query,
                &self.search_words,
                self.search_offset,
                50,
                Some(kind == ToolKind::Symbol),
            );
            self.search_total = page.total;
            self.has_more = page.has_more;
            self.replace_items(
                page.items
                    .into_iter()
                    .map(|item| ToolItem {
                        id: item.id,
                        label: item.label,
                        text: item.text,
                        kind,
                    })
                    .collect(),
            );
            return;
        }
        let texts = match kind {
            ToolKind::DateTime if self.config.dates_enabled => self
                .snapshot
                .as_ref()
                .map(|snapshot| date_candidates(&self.query, snapshot))
                .unwrap_or_default(),
            ToolKind::Calculator if self.config.v_shortcuts_enabled => evaluate(&self.query)
                .ok()
                .map(|result| {
                    let mut values = vec![result.text];
                    if let Some(financial) = result.financial {
                        values.push(financial);
                    }
                    if let Some(chinese) = result.chinese {
                        values.push(chinese);
                    }
                    values
                })
                .unwrap_or_default(),
            _ => Vec::new(),
        };
        self.replace_items(
            texts
                .into_iter()
                .enumerate()
                .map(|(index, text)| ToolItem {
                    id: format!("{:?}-{index}", kind),
                    label: text.clone(),
                    text,
                    kind,
                })
                .collect(),
        );
    }

    fn replace_items(&mut self, items: Vec<ToolItem>) {
        self.tokens.clear();
        self.items = items
            .into_iter()
            .take(if self.tool_kind == Some(ToolKind::Clipboard) {
                20
            } else {
                50
            })
            .map(|item| {
                let token = ToolToken(self.next_token);
                self.next_token = self.next_token.wrapping_add(1);
                self.tokens.insert(
                    token,
                    TokenRecord {
                        target_token: self.target_token,
                        kind: item.kind,
                        revision: self.revision,
                        item_id: item.id.clone(),
                        text: item.text.clone(),
                    },
                );
                UtilityItem {
                    item,
                    token,
                    snapshot_revision: self.revision,
                }
            })
            .collect();
        self.selected_index = self.items.first().map(|_| 0);
        self.requested_item_ids = self.items.iter().map(|item| item.item.id.clone()).collect();
    }

    fn fill_catalog_items(&mut self, items: Vec<ToolItem>) {
        if !self.items.is_empty()
            || items.len() != self.requested_item_ids.len()
            || items.len() > 50
        {
            return;
        }
        let mut by_id = HashMap::new();
        for item in items {
            if Some(item.kind) != self.tool_kind
                || item.id.len() > 1024
                || item.label.chars().count() > 16 * 1024
                || !self.requested_item_ids.contains(&item.id)
                || (item.kind == ToolKind::Phrase && item.text.chars().count() > 16 * 1024)
                || (item.kind == ToolKind::Clipboard && item.text.len() > 64 * 1024)
                || by_id.insert(item.id.clone(), item).is_some()
            {
                return;
            }
        }
        let ordered = self
            .requested_item_ids
            .iter()
            .filter_map(|id| by_id.remove(id))
            .collect();
        self.revision = self.revision.wrapping_add(1);
        self.pending_plan = None;
        self.replace_items(ordered);
    }

    fn move_selection(&mut self, delta: i32) {
        let Some(index) = self.selected_index else {
            return;
        };
        if self.items.is_empty() {
            return;
        }
        let next = (index as i32 + delta).clamp(0, self.items.len() as i32 - 1);
        self.selected_index = Some(next as usize);
    }

    fn select(&mut self, token: ToolToken) -> Option<CommitPlan> {
        if self.pending_plan.is_some() {
            return None;
        }
        let record = self.tokens.get(&token)?.clone();
        if record.target_token != self.target_token
            || record.revision != self.revision
            || record.kind != self.tool_kind?
            || !self
                .items
                .iter()
                .any(|item| item.token == token && item.item.id == record.item_id)
        {
            self.notice = Some("selection expired".to_owned());
            return None;
        }
        let plan = CommitPlan {
            id: self.next_plan,
            target_token: record.target_token,
            text: record.text,
            origin: match record.kind {
                ToolKind::Emoji => CommitOrigin::Emoji,
                ToolKind::Symbol => CommitOrigin::Symbol,
                ToolKind::Clipboard => CommitOrigin::Clipboard,
                ToolKind::Phrase => CommitOrigin::Phrase,
                ToolKind::Calculator => CommitOrigin::Calculator,
                ToolKind::DateTime => CommitOrigin::DateTime,
            },
            format: FormatPolicy::Eligible,
        };
        self.tokens.clear();
        self.next_plan = self.next_plan.wrapping_add(1);
        self.pending_plan = Some(plan.clone());
        Some(plan)
    }
}

#[cfg(test)]
mod mode_boundary_tests {
    use super::*;
    #[test]
    fn invalidation_preserves_preferences_and_drops_modal_drafts_under_secure_gate() {
        let mut session = UtilitySession::new();
        session.config = UtilityConfig {
            dates_enabled: true,
            v_shortcuts_enabled: true,
        };
        session.secure = true;
        session.mode = UtilityMode::Translation;
        session.translation = Some(TranslationSnapshot::default());
        session
            .suspended_translations
            .insert(7, TranslationSnapshot::default());
        session.catalog = Some(catalog::CatalogSearch::new(7, 4, ToolKind::Phrase, "key"));
        session.last_catalog_search = Some(7);
        session.phrase_revision = Some(4);
        session.invalidate_input_mode();
        assert!(session.config.dates_enabled && session.config.v_shortcuts_enabled);
        assert!(session.secure);
        assert!(session.catalog.is_none());
        assert_eq!(session.last_catalog_search, Some(7));
        assert_eq!(session.phrase_revision, Some(4));
        assert_eq!(session.mode, UtilityMode::Closed);
        assert!(session.translation.is_none());
        assert!(session.suspended_translations.is_empty());
        assert!(session.suspended_composition.is_none());
    }
}
