#![forbid(unsafe_code)]

use crate::config::ConfigStore;
use crate::ffi_host::{FfiHost, HostEvent};
use crate::resources::ResourcePaths;
use crate::types::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSettings, DesktopSnapshot, SettingsResult,
    SupplementalSources,
};
use ffi::{LX_SELECTION_INTENT_EXPLICIT, LX_SELECTION_INTENT_PASSIVE};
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
        }
    }

    pub fn process_key(&mut self, key: DesktopKey) -> DesktopSnapshot {
        if key.ctrl || key.alt {
            return self.snapshot();
        }
        let event = match key.key.as_str() {
            "Backspace" => Some(HostEvent::Backspace),
            " " => Some(HostEvent::Space),
            "Enter" => Some(HostEvent::Enter),
            "Escape" => Some(HostEvent::Escape),
            "ArrowLeft" => Some(HostEvent::MoveSelection(-1)),
            "ArrowRight" => Some(HostEvent::MoveSelection(1)),
            "ArrowUp" | "PageUp" => Some(HostEvent::MovePage(-1)),
            "ArrowDown" | "PageDown" => Some(HostEvent::MovePage(1)),
            "Tab" if key.shift => Some(HostEvent::MoveSelection(-1)),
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
            value if value.len() == 1 && value.as_bytes()[0].is_ascii_digit() => {
                if self.frame.candidates.is_empty() {
                    Some(HostEvent::Char(value.as_bytes()[0]))
                } else {
                    None
                }
            }
            _ if key.text.len() == 1 && key.text.as_bytes()[0].is_ascii_graphic() => {
                Some(HostEvent::Char(key.text.as_bytes()[0]))
            }
            _ => None,
        };
        match event {
            Some(event) => self.process_event(event),
            None => self.snapshot(),
        }
    }

    pub fn select(&mut self, index: u32) -> DesktopSnapshot {
        self.process_event(HostEvent::Select(index))
    }

    pub fn move_selection(&mut self, delta: i16) -> DesktopSnapshot {
        self.process_event(HostEvent::MoveSelection(delta))
    }

    pub fn move_page(&mut self, delta: i16) -> DesktopSnapshot {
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
