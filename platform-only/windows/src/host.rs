#![forbid(unsafe_code)]

use crate::ffi_host::{FfiHost, HostEvent};
use crate::resources::ResourcePaths;
use crate::types::{DesktopConfig, DesktopKey, DesktopSnapshot};
use std::error::Error;
use std::fmt;
use std::path::PathBuf;

#[derive(Debug, Clone)]
pub struct HostPaths {
    pub resources: ResourcePaths,
    pub learning_dir: PathBuf,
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

pub struct WindowsHost {
    engine: Option<FfiHost>,
    learning_enabled: bool,
    frame: DesktopSnapshot,
    pending_commit: String,
    error: Option<String>,
    error_status: &'static str,
}

impl WindowsHost {
    pub fn create(config: DesktopConfig, paths: HostPaths) -> Self {
        let learning_enabled = !config.learning_paused;
        match FfiHost::create(&config, &paths.resources, &paths.learning_dir) {
            Ok((engine, frame)) => Self {
                engine: Some(engine),
                learning_enabled,
                frame,
                pending_commit: String::new(),
                error: None,
                error_status: "engineError",
            },
            Err(error) => Self {
                engine: None,
                learning_enabled,
                frame: DesktopSnapshot::default(),
                pending_commit: String::new(),
                error: Some(error.message),
                error_status: error.status,
            },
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
                let index = self.frame.window_start + u32::from(value.as_bytes()[0] - b'1');
                Some(HostEvent::Select(index))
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
            Some(engine) if self.learning_enabled => engine.persist().map_err(host_error),
            _ => Ok(()),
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
        let result = match self.engine.as_mut() {
            Some(engine) => engine.process(event),
            None => return self.current_snapshot(),
        };
        match result {
            Ok(frame) => {
                if !frame.commit.is_empty() {
                    self.pending_commit = frame.commit.clone();
                }
                self.frame = frame;
                self.error = None;
            }
            Err(message) => {
                self.error = Some(message);
                self.error_status = "engineError";
            }
        }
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

fn host_error(message: String) -> HostError {
    HostError { message }
}
