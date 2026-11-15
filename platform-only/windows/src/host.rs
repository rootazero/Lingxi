#![forbid(unsafe_code)]

use crate::config::ConfigStore;
use crate::ffi_host::{FfiHost, HostEvent};
use crate::input::{InputMode, InputPhase, InputState, PunctuationState, WindowInput};
use crate::resources::ResourcePaths;
use crate::types::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSettings, DesktopSnapshot, SettingsResult,
    SupplementalSources,
};
use ffi::{LX_SELECTION_INTENT_EXPLICIT, LX_SELECTION_INTENT_PASSIVE};
use std::collections::BTreeMap;
use std::error::Error;
use std::fmt;
use std::path::PathBuf;

#[derive(Debug, Clone)]
pub struct HostPaths {
    pub resources: ResourcePaths,
    pub learning_dir: PathBuf,
    pub config: ConfigStore,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostError {
    pub message: String,
}

impl fmt::Display for HostError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl Error for HostError {}

struct PendingSources {
    english: bool,
    emoji: bool,
    save: bool,
}

struct ModifierPress {
    combined: bool,
    repeated: bool,
}

pub struct WindowsHost {
    paths: Option<HostPaths>,
    sources: SupplementalSources,
    pending_sources: Option<PendingSources>,
    engine_epoch: u64,
    engine: Option<FfiHost>,
    config_store: Option<ConfigStore>,
    config: DesktopConfig,
    learning_enabled: bool,
    learning_write_disabled: bool,
    frame: DesktopSnapshot,
    pending_commit: String,
    selection_navigated: bool,
    error: Option<String>,
    error_status: &'static str,
    input_mode: InputMode,
    modifier_presses: BTreeMap<String, ModifierPress>,
    punctuation: PunctuationState,
    last_candidate_repeat: Option<String>,
}

impl WindowsHost {
    pub fn create(mut config: DesktopConfig, paths: HostPaths) -> Self {
        let sources = FfiHost::supplemental_sources(&config, &paths.resources);
        config.english_candidates_enabled = sources.english.enabled;
        config.emoji_candidates_enabled = sources.emoji.enabled;
        let learning_enabled = !config.learning_paused;
        match FfiHost::create(&config, &paths.resources, &paths.learning_dir) {
            Ok((mut engine, frame)) => {
                engine.set_learning_write_disabled(false);
                Self {
                    paths: Some(paths.clone()),
                    sources,
                    pending_sources: None,
                    engine_epoch: 0,
                    engine: Some(engine),
                    config_store: Some(paths.config),
                    config,
                    learning_enabled,
                    learning_write_disabled: false,
                    frame,
                    pending_commit: String::new(),
                    selection_navigated: false,
                    error: None,
                    error_status: "engineError",
                    input_mode: InputMode::Chinese,
                    modifier_presses: BTreeMap::new(),
                    punctuation: PunctuationState::default(),
                    last_candidate_repeat: None,
                }
            }
            Err(error) => Self {
                paths: Some(paths.clone()),
                sources,
                pending_sources: None,
                engine_epoch: 0,
                engine: None,
                config_store: Some(paths.config),
                config,
                learning_enabled,
                learning_write_disabled: false,
                frame: DesktopSnapshot::default(),
                pending_commit: String::new(),
                selection_navigated: false,
                error: Some(error.message),
                error_status: error.status,
                input_mode: InputMode::Chinese,
                modifier_presses: BTreeMap::new(),
                punctuation: PunctuationState::default(),
                last_candidate_repeat: None,
            },
        }
    }

    pub fn failed(
        config: DesktopConfig,
        config_store: Option<ConfigStore>,
        status: &'static str,
        message: String,
    ) -> Self {
        Self {
            paths: None,
            sources: SupplementalSources::default(),
            pending_sources: None,
            engine_epoch: 0,
            engine: None,
            config_store,
            learning_enabled: !config.learning_paused,
            learning_write_disabled: true,
            config,
            frame: DesktopSnapshot::default(),
            pending_commit: String::new(),
            selection_navigated: false,
            error: Some(message),
            error_status: status,
            input_mode: InputMode::Chinese,
            modifier_presses: BTreeMap::new(),
            punctuation: PunctuationState::default(),
            last_candidate_repeat: None,
        }
    }

    pub fn process_key(&mut self, key: DesktopKey) -> DesktopSnapshot {
        self.process_input(WindowInput {
            phase: InputPhase::KeyDown,
            logical_key: key.key,
            decoded_text: key.text,
            shift: key.shift,
            ctrl: key.ctrl,
            alt: key.alt,
            meta: false,
            caps_lock: false,
            alt_gr: false,
            repeat: false,
        })
    }

    pub fn process_input(&mut self, input: WindowInput) -> DesktopSnapshot {
        match input.phase {
            InputPhase::FocusLost => {
                self.modifier_presses.clear();
                self.punctuation.reset_session();
                self.last_candidate_repeat = None;
                self.snapshot()
            }
            InputPhase::KeyDown => {
                if !input.repeat || input.logical_key != "Unidentified" {
                    self.last_candidate_repeat = None;
                }
                self.process_key_down(input)
            }
            InputPhase::KeyUp => {
                self.last_candidate_repeat = None;
                self.process_key_up(input)
            }
            InputPhase::Text => {
                if input.repeat
                    && self.last_candidate_repeat.as_deref() == Some(input.decoded_text.as_str())
                {
                    return self.snapshot();
                }
                if !input.repeat {
                    self.last_candidate_repeat = None;
                }
                self.mark_combined(&input.logical_key, !input.decoded_text.is_empty());
                if input.meta || (input.ctrl && !input.alt_gr) || (input.alt && !input.alt_gr) {
                    self.snapshot()
                } else if self.input_mode == InputMode::Chinese
                    && !input.alt_gr
                    && input.decoded_text.chars().count() == 1
                    && !self.frame.candidates.is_empty()
                {
                    match input.decoded_text.as_str() {
                        value
                            if value
                                .as_bytes()
                                .first()
                                .is_some_and(|digit| (b'1'..=b'9').contains(digit)) =>
                        {
                            if let Some(event) = digit_event(
                                &input.decoded_text,
                                self.frame.window_start,
                                self.frame.candidates.len(),
                            ) {
                                self.last_candidate_repeat = Some(input.decoded_text.clone());
                                self.process_event(event)
                            } else {
                                self.process_decoded_text(&input.decoded_text, input.shift)
                            }
                        }
                        "-" => {
                            let delta = -1;
                            self.process_event(HostEvent::MovePage(delta))
                        }
                        "[" => self.process_event(HostEvent::MovePage(-1)),
                        "=" | "]" => self.process_event(HostEvent::MovePage(1)),
                        " " => {
                            self.last_candidate_repeat = Some(input.decoded_text.clone());
                            self.process_event(HostEvent::Space)
                        }
                        _ => self.process_decoded_text(&input.decoded_text, input.shift),
                    }
                } else {
                    self.process_decoded_text(&input.decoded_text, input.shift)
                }
            }
        }
    }

    pub fn input_state(&self) -> InputState {
        InputState {
            mode: self.input_mode,
            punctuation_mode: self.punctuation_mode().to_owned(),
        }
    }

    pub fn set_input_mode(&mut self, mode: InputMode) -> DesktopSnapshot {
        if self.input_mode == mode {
            return self.snapshot();
        }
        let committed = if !self.frame.raw_input.is_empty() {
            let committed = self.process_event(HostEvent::Enter);
            if committed.status == "engineError" {
                return committed;
            }
            Some(committed)
        } else {
            None
        };
        self.input_mode = mode;
        committed.unwrap_or_else(|| self.snapshot())
    }

    fn process_key_down(&mut self, input: WindowInput) -> DesktopSnapshot {
        if is_modifier_key(&input.logical_key) {
            if !self.modifier_presses.is_empty() {
                for press in self.modifier_presses.values_mut() {
                    press.combined = true;
                }
            }
            let entry = self
                .modifier_presses
                .entry(input.logical_key.clone())
                .or_insert(ModifierPress {
                    combined: false,
                    repeated: false,
                });
            entry.repeated |= input.repeat;
            if input.repeat {
                entry.combined = true;
            }
            return self.snapshot();
        }
        self.mark_combined(&input.logical_key, !input.decoded_text.is_empty());
        if input.meta || (input.ctrl && !input.alt_gr) || (input.alt && !input.alt_gr) {
            return self.snapshot();
        }
        if input.alt_gr && !input.decoded_text.is_empty() {
            return self.process_decoded_text(&input.decoded_text, input.shift);
        }
        let event = match input.logical_key.as_str() {
            "Backspace" => Some(HostEvent::Backspace),
            " " | "Space" => Some(HostEvent::Space),
            "Enter" => Some(HostEvent::Enter),
            "Escape" => Some(HostEvent::Escape),
            "ArrowLeft" => Some(HostEvent::MoveSelection(-1)),
            "ArrowRight" => Some(HostEvent::MoveSelection(1)),
            "ArrowUp" | "PageUp" => Some(HostEvent::MovePage(-1)),
            "ArrowDown" | "PageDown" => Some(HostEvent::MovePage(1)),
            "Tab" if input.shift => Some(HostEvent::MoveSelection(-1)),
            "Tab" => Some(HostEvent::MoveSelection(1)),
            "-" | "[" => Some(HostEvent::MovePage(-1)),
            "=" | "]" => Some(HostEvent::MovePage(1)),
            value
                if value.len() == 1
                    && (b'1'..=b'9').contains(&value.as_bytes()[0])
                    && !self.frame.candidates.is_empty() =>
            {
                digit_event(value, self.frame.window_start, self.frame.candidates.len())
            }
            _ => None,
        };
        if let Some(event) = event {
            self.process_event(event)
        } else if !input.decoded_text.is_empty() {
            self.process_decoded_text(&input.decoded_text, input.shift)
        } else {
            self.snapshot()
        }
    }

    fn process_key_up(&mut self, input: WindowInput) -> DesktopSnapshot {
        if !is_modifier_key(&input.logical_key) {
            return self.snapshot();
        }
        let press = self.modifier_presses.remove(&input.logical_key);
        let isolated = press
            .is_some_and(|press| !press.combined && !press.repeated && !input.repeat)
            && self.modifier_presses.is_empty();
        if isolated && self.config.input_mode_switch_key == modifier_config_name(&input.logical_key)
        {
            let mode = if self.input_mode == InputMode::Chinese {
                InputMode::English
            } else {
                InputMode::Chinese
            };
            return self.set_input_mode(mode);
        }
        self.snapshot()
    }

    fn mark_combined(&mut self, logical_key: &str, has_text: bool) {
        if !has_text && is_modifier_key(logical_key) {
            return;
        }
        if !self.modifier_presses.is_empty() {
            for press in self.modifier_presses.values_mut() {
                press.combined = true;
            }
        }
    }

    fn process_decoded_text(&mut self, text: &str, temporary_shift: bool) -> DesktopSnapshot {
        for character in text.chars() {
            if self.input_mode == InputMode::English || temporary_shift || !character.is_ascii() {
                if temporary_shift
                    && self.input_mode == InputMode::Chinese
                    && !self.frame.raw_input.is_empty()
                {
                    let committed = self.process_event(HostEvent::Enter);
                    if committed.status == "engineError" {
                        return committed;
                    }
                    self.punctuation.did_commit(&committed.commit);
                }
                if self.is_punctuation(character) {
                    if !self.process_punctuation(&character.to_string()) {
                        return self.current_snapshot();
                    }
                } else if !self.append_direct(&character.to_string()) {
                    return self.current_snapshot();
                }
            } else if (character.is_ascii_alphanumeric() || character == '\'')
                && self
                    .punctuation
                    .is_structured_ascii_continuation(self.config.smart_punctuation_enabled)
            {
                if !self.append_direct(&character.to_string()) {
                    return self.current_snapshot();
                }
            } else if character.is_ascii_digit() && self.frame.raw_input.is_empty() {
                if !self.append_direct(&character.to_string()) {
                    return self.current_snapshot();
                }
            } else if character.is_ascii_alphanumeric() || character == '\'' {
                let event = if character.is_ascii() {
                    HostEvent::Char(character as u8)
                } else {
                    continue;
                };
                if self.process_event(event).status == "engineError" {
                    return self.current_snapshot();
                }
            } else if self.is_punctuation(character) {
                if !self.process_punctuation(&character.to_string()) {
                    return self.current_snapshot();
                }
            } else if !self.append_direct(&character.to_string()) {
                return self.current_snapshot();
            }
        }
        self.current_snapshot()
    }

    fn process_punctuation(&mut self, text: &str) -> bool {
        if self.engine.is_none() {
            return false;
        }
        let mut raw_structure_start = false;
        if !self.frame.raw_input.is_empty() {
            raw_structure_start = self.punctuation.is_structure_start(
                text,
                &self.frame.raw_input,
                self.config.smart_punctuation_enabled,
            );
            let committed = self.process_event(if raw_structure_start {
                HostEvent::Enter
            } else {
                HostEvent::Space
            });
            if committed.status == "engineError" || committed.commit.is_empty() {
                return false;
            }
            self.punctuation.did_commit(&committed.commit);
        }
        let (converted, next) = if raw_structure_start {
            let mut next = self.punctuation.clone();
            next.did_commit(text);
            (text.to_owned(), next)
        } else {
            self.punctuation.punctuation(
                text,
                self.punctuation_mode(),
                self.config.smart_punctuation_enabled,
            )
        };
        if !self.append_direct(&converted) {
            return false;
        }
        self.punctuation = next;
        true
    }

    fn append_direct(&mut self, text: &str) -> bool {
        if self.engine.is_none() {
            return false;
        }
        if self.frame.commit.is_empty() && !self.pending_commit.is_empty() {
            self.frame.commit = self.pending_commit.clone();
        }
        self.frame.commit.push_str(text);
        self.pending_commit.push_str(text);
        self.punctuation.did_commit(text);
        self.error = None;
        true
    }

    fn is_punctuation(&self, character: char) -> bool {
        ",.!?;:()[]{}@#$%^&*_+|~<>\\-=/'\"`，。！？；：（）【】「」＠＃％＆＊＿＋｜～《》－＝／"
            .contains(character)
    }

    fn punctuation_mode(&self) -> &str {
        match self.input_mode {
            InputMode::Chinese => &self.config.chinese_punctuation_mode,
            InputMode::English => &self.config.english_punctuation_mode,
        }
    }

    pub fn select(&mut self, index: u32) -> DesktopSnapshot {
        self.last_candidate_repeat = None;
        self.process_event(HostEvent::Select(index))
    }

    pub fn move_selection(&mut self, delta: i16) -> DesktopSnapshot {
        self.last_candidate_repeat = None;
        self.process_event(HostEvent::MoveSelection(delta))
    }

    pub fn move_page(&mut self, delta: i16) -> DesktopSnapshot {
        self.last_candidate_repeat = None;
        self.process_event(HostEvent::MovePage(delta))
    }

    pub fn consume_commit(&mut self) -> String {
        self.frame.commit.clear();
        std::mem::take(&mut self.pending_commit)
    }

    pub fn persist(&mut self) -> Result<(), HostError> {
        match self.engine.as_mut() {
            Some(engine) if self.learning_enabled && !self.learning_write_disabled => {
                engine.persist().map_err(host_error)
            }
            _ => Ok(()),
        }
    }

    pub fn apply_settings(&mut self, mut next: DesktopSettings) -> SettingsResult {
        next.clamp_limits();
        for (key, value) in &self.config.extra {
            next.extra
                .entry(key.clone())
                .or_insert_with(|| value.clone());
        }
        self.apply_settings_inner(next, true)
    }

    pub fn settings(&mut self) -> DesktopSettings {
        if let Some(engine) = self.engine.as_ref() {
            match engine.reconcile_settings(&self.config) {
                Ok(settings) => self.config = settings,
                Err(message) => {
                    self.error = Some(message);
                    self.error_status = "engineError";
                }
            }
        }
        self.config.clone()
    }

    pub fn reload_config(&mut self) -> SettingsResult {
        let result = match self.config_store.as_ref() {
            Some(store) => store.reload().map_err(|error| error.to_string()),
            None => Err("configuration path is unavailable".to_owned()),
        };
        match result {
            Ok(config) => self.apply_settings_inner(config, false),
            Err(error) => SettingsResult {
                settings: self.settings(),
                snapshot: self.current_snapshot(),
                persistence_error: format!("配置加载失败：{error}"),
            },
        }
    }

    pub fn info(&mut self) -> Result<DesktopInfo, HostError> {
        match self.engine.as_ref() {
            Some(engine) => engine.info().map_err(host_error),
            None => Err(host_error(
                self.error
                    .clone()
                    .unwrap_or_else(|| "engine is unavailable".to_owned()),
            )),
        }
    }

    pub fn supplemental_sources(&self) -> SupplementalSources {
        let mut sources = self.sources.clone();
        sources.pending = self.pending_sources.is_some();
        sources
    }

    pub fn engine_epoch(&self) -> u64 {
        self.engine_epoch
    }

    fn apply_settings_inner(&mut self, mut next: DesktopSettings, save: bool) -> SettingsResult {
        let previous = self.config.clone();
        if self.engine.is_none() {
            return SettingsResult {
                settings: previous,
                snapshot: self.current_snapshot(),
                persistence_error: self
                    .error
                    .clone()
                    .unwrap_or_else(|| "engine is unavailable".to_owned()),
            };
        }
        if let Err(error) = FfiHost::validate_settings(&next) {
            self.error = Some(error.message);
            self.error_status = error.status;
            return SettingsResult {
                settings: previous,
                snapshot: self.current_snapshot(),
                persistence_error: String::new(),
            };
        }
        let source_change = next.english_candidates_enabled != previous.english_candidates_enabled
            || next.emoji_candidates_enabled != previous.emoji_candidates_enabled;
        let deferred = source_change && !self.frame.raw_input.is_empty();
        if deferred {
            self.pending_sources = Some(PendingSources {
                english: next.english_candidates_enabled,
                emoji: next.emoji_candidates_enabled,
                save,
            });
            self.sources.pending_message = "补充来源将在当前组合结束后生效".to_owned();
            next.english_candidates_enabled = previous.english_candidates_enabled;
            next.emoji_candidates_enabled = previous.emoji_candidates_enabled;
        } else {
            // An unrelated settings update must not cancel a queued source pair.
            if source_change || self.pending_sources.is_none() {
                self.pending_sources = None;
                self.sources.pending_message.clear();
            }
        }
        let applied = if source_change && !deferred {
            self.replace_sources(&mut next)
        } else {
            self.engine
                .as_mut()
                .expect("checked live engine")
                .apply_settings(&next)
                .map(|frame| {
                    if let Some(frame) = frame {
                        self.frame = frame;
                        self.selection_navigated = false;
                    }
                })
                .map_err(|error| error.message)
        };
        if let Err(error) = applied {
            self.sources.pending_message = format!("未生效且未保存：{error}");
            return SettingsResult {
                settings: previous,
                snapshot: self.current_snapshot(),
                persistence_error: self.sources.pending_message.clone(),
            };
        }
        self.config = next;
        self.learning_enabled = !self.config.learning_paused;
        self.error = None;
        // A source-only deferred request has applied nothing yet. Saving now could
        // disable learning writes and prevent the eventual safe replacement.
        let persistence_error = if save && (!deferred || self.config != previous) {
            self.save_settings()
        } else {
            String::new()
        };
        if !persistence_error.is_empty() {
            self.sources.pending_message = persistence_error.clone();
        }
        SettingsResult {
            settings: self.config.clone(),
            snapshot: self.current_snapshot(),
            persistence_error,
        }
    }

    fn replace_sources(&mut self, next: &mut DesktopConfig) -> Result<(), String> {
        let paths = self
            .paths
            .as_ref()
            .ok_or_else(|| "host construction paths are unavailable".to_owned())?;
        let sources = FfiHost::supplemental_sources(next, &paths.resources);
        next.english_candidates_enabled = sources.english.enabled;
        next.emoji_candidates_enabled = sources.emoji.enabled;
        if self.learning_write_disabled {
            return Err("learning writes are disabled until configuration is saved".to_owned());
        }
        // Persist even when learning is paused: the replacement must load all retained state.
        self.engine
            .as_mut()
            .expect("checked live engine")
            .persist()?;
        let (mut replacement, mut frame) =
            FfiHost::create(next, &paths.resources, &paths.learning_dir)
                .map_err(|error| error.message)?;
        replacement.set_learning_write_disabled(self.learning_write_disabled);
        // Retire the previous writer before its Drop can publish a stale snapshot.
        let mut old = self
            .engine
            .replace(replacement)
            .expect("checked live engine");
        old.set_learning_write_disabled(true);
        drop(old);
        frame.commit = self.frame.commit.clone();
        self.frame = frame;
        self.selection_navigated = false;
        self.sources = sources;
        self.engine_epoch += 1;
        Ok(())
    }

    fn save_settings(&mut self) -> String {
        let result = match self.config_store.as_ref() {
            Some(store) => store.save(&self.config).map_err(|error| error.to_string()),
            None => Err("configuration path is unavailable".to_owned()),
        };
        self.learning_write_disabled = result.is_err();
        if let Some(engine) = self.engine.as_mut() {
            engine.set_learning_write_disabled(self.learning_write_disabled);
        }
        match result {
            Ok(()) => String::new(),
            Err(error) => format!("已生效但未保存：{error}"),
        }
    }

    fn drain_pending_sources(&mut self) {
        if !self.frame.raw_input.is_empty() {
            return;
        }
        if let Some(pending) = self.pending_sources.take() {
            let mut next = self.config.clone();
            next.english_candidates_enabled = pending.english;
            next.emoji_candidates_enabled = pending.emoji;
            self.apply_settings_inner(next, pending.save);
        }
    }

    pub fn snapshot(&mut self) -> DesktopSnapshot {
        if let Some(engine) = self.engine.as_ref() {
            match engine.current_frame() {
                Ok(mut frame) => {
                    frame.commit.clear();
                    self.frame = frame;
                }
                Err(message) => {
                    self.error = Some(message);
                    self.error_status = "engineError";
                }
            }
        }
        self.current_snapshot()
    }

    fn process_event(&mut self, event: HostEvent) -> DesktopSnapshot {
        self.frame.commit.clear();
        let selection_intent = match &event {
            HostEvent::Select(_) => LX_SELECTION_INTENT_EXPLICIT,
            HostEvent::Space if self.selection_navigated => LX_SELECTION_INTENT_EXPLICIT,
            _ => LX_SELECTION_INTENT_PASSIVE,
        };
        let is_navigation = matches!(event, HostEvent::MoveSelection(_) | HostEvent::MovePage(_));
        let clears_navigation = matches!(
            event,
            HostEvent::Char(_)
                | HostEvent::Backspace
                | HostEvent::Escape
                | HostEvent::Enter
                | HostEvent::Select(_)
                | HostEvent::Space
        );
        let had_candidates = !self.frame.candidates.is_empty();
        if clears_navigation || (is_navigation && !had_candidates) {
            self.selection_navigated = false;
        }
        let result = match self.engine.as_mut() {
            Some(engine) => engine.process(event, selection_intent),
            None => return self.current_snapshot(),
        };
        match result {
            Ok(frame) => {
                if is_navigation {
                    self.selection_navigated = had_candidates && !frame.candidates.is_empty();
                }
                if !frame.commit.is_empty() {
                    self.pending_commit = frame.commit.clone();
                }
                self.frame = frame;
                self.error = None;
            }
            Err(message) => {
                if is_navigation {
                    self.selection_navigated = false;
                }
                self.error = Some(message);
                self.error_status = "engineError";
            }
        }
        self.drain_pending_sources();
        self.current_snapshot()
    }

    fn current_snapshot(&self) -> DesktopSnapshot {
        let mut snapshot = self.frame.clone();
        if let Some(message) = &self.error {
            snapshot.status = self.error_status.to_owned();
            snapshot.error = message.clone();
        }
        snapshot
    }
}

fn is_modifier_key(key: &str) -> bool {
    matches!(
        key,
        "Shift"
            | "ShiftLeft"
            | "ShiftRight"
            | "Control"
            | "ControlLeft"
            | "ControlRight"
            | "CapsLock"
    )
}

fn modifier_config_name(key: &str) -> &'static str {
    match key {
        "Control" | "ControlLeft" | "ControlRight" => "control",
        "CapsLock" => "capsLock",
        _ => "shift",
    }
}

fn digit_event(value: &str, window_start: u32, candidate_count: usize) -> Option<HostEvent> {
    let offset = u32::from(value.as_bytes()[0] - b'1');
    let index = window_start.checked_add(offset)?;
    ((offset as usize) < candidate_count).then_some(HostEvent::Select(index))
}

#[cfg(test)]
mod tests {
    use super::digit_event;

    #[test]
    fn numeric_selection_uses_page_local_candidate_count_with_absolute_indices() {
        assert!(matches!(
            digit_event("1", 8, 2),
            Some(super::HostEvent::Select(8))
        ));
        assert!(matches!(
            digit_event("2", 8, 2),
            Some(super::HostEvent::Select(9))
        ));
        assert!(digit_event("3", 8, 2).is_none());
    }

    #[test]
    fn unavailable_digit_is_not_an_engine_event() {
        assert!(digit_event("9", 0, 2).is_none());
        assert!(digit_event("2", 0, 2).is_some());
        assert!(digit_event("2", 8, 1).is_none());
    }
}

fn host_error(message: String) -> HostError {
    HostError { message }
}
