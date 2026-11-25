use super::translation::{DraftEdit, TranslationDraft, TranslationSourceMode};
use super::{CommitOrigin, CommitPlan, FormatPolicy, UtilityMode, UtilitySession, UtilityUpdate};
use crate::{Engine, Frame};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TranslationCommand {
    Enter,
    Edit(DraftEdit),
    ChangeSource(TranslationSourceMode),
    ConfirmPinyin(crate::KeyEvent, crate::SelectionIntent),
    Language(String),
    Dismiss,
    Resume,
    Discard,
    Commit(bool),
    ConfigurationChanged,
    Wake,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TranslationSnapshot {
    pub draft: TranslationDraft,
    pub target_language: String,
    pub status: String,
    pub result: Option<String>,
    pub can_commit: bool,
}
impl Default for TranslationSnapshot {
    fn default() -> Self {
        Self {
            draft: TranslationDraft::default(),
            target_language: "en".into(),
            status: "editing".into(),
            result: None,
            can_commit: false,
        }
    }
}
impl UtilitySession {
    pub fn translation_snapshot(&self) -> Option<&TranslationSnapshot> {
        self.translation.as_ref()
    }
    pub fn set_translation_state(&mut self, status: &str, result: Option<String>) {
        if let Some(snapshot) = &mut self.translation {
            snapshot.status = status.into();
            snapshot.can_commit = status == "ready" && result.is_some();
            snapshot.result = result;
        }
    }
    pub fn translation_active(&self) -> bool {
        self.mode == UtilityMode::Translation
    }
    pub(super) fn translation_command(
        &mut self,
        engine: &mut Engine,
        command: TranslationCommand,
    ) -> UtilityUpdate {
        let mut frame = Frame::default();
        let mut commit = None;
        if matches!(command, TranslationCommand::Enter) {
            if !engine.keys().is_empty() {
                self.notice = Some("finish the current composition first".into());
            } else {
                self.mode = UtilityMode::Translation;
                if self.translation.is_none() {
                    self.translation = match self.suspended_translations.remove(&self.target_token)
                    {
                        Some(snapshot) => {
                            if let Some(composition) = self.suspended_composition.take() {
                                engine.restore_draft_composition(composition);
                            }
                            Some(snapshot)
                        }
                        None => Some(TranslationSnapshot::default()),
                    };
                }
            }
        } else if matches!(command, TranslationCommand::Dismiss)
            && engine.active_scheme() == &crate::EngineScheme::Wubi86
        {
            // A dismissed draft must not retain ownership of ordinary Wubi composition.
            if let Some(mut snapshot) = self.translation.take() {
                snapshot.draft.suspended = true;
                snapshot.status = "suspended".into();
                snapshot.result = None;
                snapshot.can_commit = false;
                self.suspended_translations.clear();
                self.suspended_translations
                    .insert(self.target_token, snapshot);
                self.suspended_composition = Some(engine.draft_composition());
                engine.handle_for_draft(crate::KeyEvent::Escape, crate::SelectionIntent::Passive);
                self.close();
            }
        } else if let Some(snapshot) = &mut self.translation {
            let mut changed = false;
            match command {
                TranslationCommand::Edit(edit) => {
                    let was_suspended = snapshot.draft.suspended;
                    changed = snapshot.draft.apply_edit(edit).is_ok();
                    if changed && was_suspended {
                        snapshot.draft.suspended = false;
                    }
                    if !changed {
                        self.notice = Some("draft edit rejected".into());
                    }
                }
                TranslationCommand::ChangeSource(mode) => {
                    changed = mode != snapshot.draft.source_mode
                        && snapshot.draft.change_source_mode(mode).is_ok();
                    if !changed && mode != snapshot.draft.source_mode {
                        self.notice = Some("confirm unfinished pinyin first".into());
                    }
                }
                TranslationCommand::ConfirmPinyin(event, intent) => {
                    let draft_frame = engine.handle_for_draft(event, intent);
                    frame = draft_frame.frame;
                    if let Some(text) = draft_frame.accepted {
                        let at = snapshot.draft.cursor_scalar;
                        changed = snapshot
                            .draft
                            .apply_edit(DraftEdit {
                                expected_source_revision: snapshot.draft.source_revision,
                                start_scalar: at,
                                end_scalar: at,
                                replacement: text,
                            })
                            .is_ok();
                    }
                    let pending = String::from_utf8_lossy(engine.keys()).into_owned();
                    if pending != snapshot.draft.pending_pinyin {
                        snapshot.draft.pending_pinyin = pending;
                        snapshot.draft.source_revision =
                            snapshot.draft.source_revision.wrapping_add(1);
                        changed = true;
                    }
                }
                TranslationCommand::Language(language) => {
                    if snapshot.target_language != language {
                        snapshot.target_language = language;
                        changed = true;
                    }
                }
                TranslationCommand::Dismiss => {
                    snapshot.draft.suspended = true;
                    snapshot.status = "suspended".into();
                    snapshot.result = None;
                    snapshot.can_commit = false;
                }
                TranslationCommand::Resume => {
                    snapshot.draft.suspended = false;
                    self.mode = UtilityMode::Translation;
                    changed = true;
                }
                TranslationCommand::Discard => {
                    engine
                        .handle_for_draft(crate::KeyEvent::Escape, crate::SelectionIntent::Passive);
                    self.translation = None;
                    self.mode = UtilityMode::Closed;
                }
                TranslationCommand::Commit(source) => {
                    let text = if source {
                        snapshot.draft.request_text(None)
                    } else if snapshot.can_commit {
                        snapshot.result.clone()
                    } else {
                        None
                    };
                    if self.pending_plan.is_none() {
                        if let Some(text) = text {
                            let plan = CommitPlan {
                                id: self.next_plan,
                                target_token: self.target_token,
                                text,
                                origin: CommitOrigin::Translation,
                                format: FormatPolicy::PreserveRaw,
                            };
                            self.next_plan = self.next_plan.wrapping_add(1);
                            self.pending_plan = Some(plan.clone());
                            commit = Some(plan);
                            snapshot.can_commit = false;
                            snapshot.draft.suspended = true;
                            snapshot.status = "suspended".into();
                        } else {
                            self.notice = Some("translation is not ready".into());
                        }
                    }
                }
                TranslationCommand::ConfigurationChanged => changed = true,
                TranslationCommand::Enter | TranslationCommand::Wake => {}
            }
            if changed {
                if let Some(snapshot) = &mut self.translation {
                    snapshot.result = None;
                    snapshot.can_commit = false;
                    snapshot.status = "editing".into();
                }
                self.revision = self.revision.wrapping_add(1);
            }
        }
        UtilityUpdate {
            frame,
            utility: self.frame(),
            commit,
        }
    }
}

impl UtilitySession {
    pub(super) fn frame(&self) -> super::UtilityFrame {
        super::UtilityFrame {
            revision: self.revision,
            mode: self.mode,
            query: self.query.clone(),
            items: self.items.clone(),
            selected_index: self.selected_index,
            has_more: self.has_more,
            notice: self.notice.clone(),
            requested_item_ids: self.requested_item_ids.clone(),
            translation: self.translation.clone(),
            formatted: self.formatted.clone(),
        }
    }
}
