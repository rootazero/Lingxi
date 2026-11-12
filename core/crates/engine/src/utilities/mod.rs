use pinyin::InputScheme;
use std::collections::HashMap;

use crate::{Engine, Frame, KeyEvent, SelectionIntent};

mod calculator;
mod date_time;
mod numerals;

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
    pub translation: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UtilityEvent {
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
    ReplaceItems(Vec<ToolItem>),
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
    tokens: HashMap<ToolToken, TokenRecord>,
    next_token: u64,
    next_plan: u64,
    target_token: u64,
    pending_plan: Option<CommitPlan>,
    frozen: bool,
    snapshot: Option<DateTimeSnapshot>,
}

impl UtilitySession {
    pub fn new() -> Self {
        Self {
            next_token: 1,
            next_plan: 1,
            ..Self::default()
        }
    }

    pub fn process(
        &mut self,
        engine: &mut Engine,
        event: UtilityEvent,
        context: UtilityContext,
    ) -> UtilityUpdate {
        if self.target_token != context.target_token {
            self.close();
            self.target_token = context.target_token;
        }
        if context.secure {
            self.close();
            self.notice = Some("tools are unavailable in secure input".to_owned());
            return UtilityUpdate {
                utility: self.frame(),
                ..UtilityUpdate::default()
            };
        }
        let mut frame = Frame::default();
        let mut commit = None;
        match event {
            UtilityEvent::Configure(config) => self.config = config,
            UtilityEvent::Input {
                event,
                selection_intent,
            } => {
                if self.is_toolbar_shortcut(engine, event) {
                    frame = engine.handle(KeyEvent::Escape);
                    self.mode = UtilityMode::Tool;
                    self.tool_kind = None;
                    self.query.clear();
                    self.notice = None;
                    self.revision = self.revision.wrapping_add(1);
                    self.invalidate_items();
                } else {
                    frame = engine.handle_with_all_candidates(event, selection_intent);
                    self.invalidate_items();
                }
            }
            UtilityEvent::Open(kind) => {
                if !engine.keys().is_empty() {
                    self.notice = Some("finish the current composition first".to_owned());
                } else if context.secure {
                    self.notice = Some("tools are unavailable in secure input".to_owned());
                } else {
                    self.mode = UtilityMode::Tool;
                    self.tool_kind = Some(kind);
                    self.query.clear();
                    self.notice = None;
                    self.revision = self.revision.wrapping_add(1);
                    self.invalidate_items();
                }
            }
            UtilityEvent::Close => self.close(),
            UtilityEvent::Search(query) => {
                if self.query != query {
                    self.query = query;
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
                self.move_selection(delta.saturating_mul(50));
            }
            UtilityEvent::Freeze => self.frozen = true,
            UtilityEvent::Refresh => {
                self.frozen = false;
                self.revision = self.revision.wrapping_add(1);
                self.refresh_items();
            }
            UtilityEvent::DateTime(snapshot) => {
                if !self.frozen && self.snapshot.as_ref() != Some(&snapshot) {
                    self.snapshot = Some(snapshot);
                    self.revision = self.revision.wrapping_add(1);
                    self.refresh_items();
                }
            }
            UtilityEvent::ReplaceItems(items) => self.replace_items(items),
            UtilityEvent::Select(token) => commit = self.select(token),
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
                self.target_token = target_token;
                self.invalidate_items();
            }
            UtilityEvent::PrivacyChanged(secure) => {
                if secure {
                    self.close();
                    self.notice = Some("tools are unavailable in secure input".to_owned());
                }
            }
        }
        UtilityUpdate {
            frame,
            utility: self.frame(),
            commit,
        }
    }

    pub fn is_toolbar_shortcut(&self, engine: &Engine, event: KeyEvent) -> bool {
        self.config.v_shortcuts_enabled
            && matches!(event, KeyEvent::Space)
            && engine.config().scheme == InputScheme::QuanPin
            && engine.keys() == b"v"
    }

    /// Synchronize utilities after the FFI host has performed its normal input
    /// transaction (including L2 target mapping). The engine must not run twice.
    pub fn input_processed(&mut self, context: UtilityContext) -> UtilityFrame {
        self.close();
        self.target_token = context.target_token;
        self.frame()
    }

    pub fn config(&self) -> UtilityConfig {
        self.config
    }

    fn close(&mut self) {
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
        let Some(kind) = self.tool_kind else { return };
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
            .take(50)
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

    fn frame(&self) -> UtilityFrame {
        UtilityFrame {
            revision: self.revision,
            mode: self.mode,
            query: self.query.clone(),
            items: self.items.clone(),
            selected_index: self.selected_index,
            has_more: self.has_more,
            notice: self.notice.clone(),
            requested_item_ids: self.requested_item_ids.clone(),
            translation: None,
        }
    }
}
