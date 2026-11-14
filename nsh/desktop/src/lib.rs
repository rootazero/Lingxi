mod window_input;

// Each desktop target supplies construction and path policy from platform-only.
#[cfg(target_os = "windows")]
use lingxi_windows::desktop as platform;
#[cfg(not(target_os = "windows"))]
compile_error!("the NSH desktop platform adapter is currently implemented only for Windows");

use lingxi_windows::input::{InputMode, InputState};
use lingxi_windows::types::{SupplementalSourceStatus, SupplementalSources};
use nsh_core::prelude::*;
use platform::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSnapshot, FuzzyConfig, NativeHost,
    SettingsResult,
};
use std::path::Path;

thread_local! {
    static CANDIDATE_TEXT_MEASURER: std::cell::RefCell<Option<Box<dyn Fn(&str, &str) -> nsh_core::Points>>> = const { std::cell::RefCell::new(None) };
}

#[module]
struct Native;

#[module(flat)]
impl Native {
    /// Returns the desktop native contract version.
    pub fn contract_version() -> String {
        "4".to_owned()
    }

    /// Measures candidate text with the measurer captured by the component.
    pub fn measure_candidate_text(text: String) -> f64 {
        CANDIDATE_TEXT_MEASURER.with(|measurer| {
            measurer
                .borrow()
                .as_ref()
                .expect("candidate text measurement requires component preparation")(
                "16px sans-serif",
                &text,
            )
            .0 as f64
        })
    }

    /// Creates the user host; asset URLs keep dictionaries in the package.
    pub fn create_user_host(
        _base_dictionary_url: String,
        _domain_dictionary_url: String,
    ) -> DesktopHost {
        DesktopHost {
            host: platform::create_user_host(Path::new(env!("CARGO_MANIFEST_DIR"))),
        }
    }

    /// Returns absolute dictionary paths for this development checkout.
    pub fn development_dictionary_paths() -> DictionaryPathsObject {
        let (base, domain, app) =
            platform::development_dictionary_paths(Path::new(env!("CARGO_MANIFEST_DIR")));
        DictionaryPathsObject {
            base_path: base.to_string_lossy().into_owned(),
            domain_path: domain.to_string_lossy().into_owned(),
            app_path: app.to_string_lossy().into_owned(),
        }
    }
}

/// Absolute base and domain dictionary paths.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DictionaryPathsObject {
    pub base_path: String,
    pub domain_path: String,
    pub app_path: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopConfigObject {
    pub input_mode_switch_key: String,
    pub chinese_punctuation_mode: String,
    pub english_punctuation_mode: String,
    pub smart_punctuation_enabled: bool,
    pub input_scheme: String,
    pub jianpin_enabled: bool,
    pub fuzzy_mask: u32,
    pub page_size: u32,
    pub selection_threshold: u32,
    pub learning_paused: bool,
    pub english_candidates_enabled: bool,
    pub emoji_candidates_enabled: bool,
    pub candidate_orientation: String,
    pub candidate_horizontal_width: u32,
    pub show_pinyin_in_candidates: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum InputModeObject {
    Chinese,
    English,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct InputStateObject {
    pub mode: InputModeObject,
    pub punctuation_mode: String,
}

impl From<InputModeObject> for InputMode {
    fn from(mode: InputModeObject) -> Self {
        match mode {
            InputModeObject::Chinese => Self::Chinese,
            InputModeObject::English => Self::English,
        }
    }
}

impl From<InputMode> for InputModeObject {
    fn from(mode: InputMode) -> Self {
        match mode {
            InputMode::Chinese => Self::Chinese,
            InputMode::English => Self::English,
        }
    }
}

impl From<InputState> for InputStateObject {
    fn from(state: InputState) -> Self {
        Self {
            mode: state.mode.into(),
            punctuation_mode: state.punctuation_mode,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopKeyObject {
    pub key: String,
    pub text: String,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct PreeditObject {
    pub text: String,
    pub kind: u32,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct CandidateObject {
    pub text: String,
    pub key_span: u32,
    pub kind: u32,
    pub source: u32,
    pub flags: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum DesktopStatus {
    Ready,
    ResourceError,
    ConfigError,
    EngineError,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopSnapshotObject {
    pub status: DesktopStatus,
    pub generation: u64,
    pub preedit: Vec<PreeditObject>,
    pub display_pinyin: String,
    pub raw_input: String,
    pub candidates: Vec<CandidateObject>,
    pub window_start: u32,
    pub highlight: u32,
    pub has_more: bool,
    pub commit: String,
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SettingsResultObject {
    pub settings: DesktopConfigObject,
    pub snapshot: DesktopSnapshotObject,
    pub persistence_error: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SupplementalSourceStatusObject {
    pub available: bool,
    pub enabled: bool,
    pub path: String,
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SupplementalSourcesObject {
    pub english: SupplementalSourceStatusObject,
    pub emoji: SupplementalSourceStatusObject,
    pub pending: bool,
    pub pending_message: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopInfoObject {
    pub dictionary_path: String,
    pub entry_count: u32,
    pub key_count: u32,
    pub has_language_model: bool,
    pub has_learner: bool,
    pub scheme: String,
    pub scheme_code: u32,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct InfoResultObject {
    pub info: DesktopInfoObject,
    pub error: String,
}

/// A serial, owned Lingxi L1 engine host.
#[class]
pub struct DesktopHost {
    host: NativeHost,
}

#[class]
impl DesktopHost {
    /// Creates a host; failures are returned through its snapshot status.
    pub fn new(
        config: DesktopConfigObject,
        base_path: String,
        domain_path: String,
        learning_dir: String,
        config_path: String,
    ) -> Self {
        Self {
            host: platform::create_host(
                config.into(),
                base_path,
                domain_path,
                learning_dir,
                config_path,
            ),
        }
    }

    /// Processes one normalized desktop key.
    pub fn process_key(&mut self, key: DesktopKeyObject) -> DesktopSnapshotObject {
        self.host.process_key(key.into()).into()
    }

    /// Processes one normalized native window input event.
    pub fn process_input(
        &mut self,
        input: window_input::WindowInputObject,
    ) -> DesktopSnapshotObject {
        match lingxi_windows::WindowInput::try_from(input) {
            Ok(input) => self.host.process_input(input).into(),
            Err(_) => self.host.snapshot().into(),
        }
    }

    /// Returns the native mode and effective punctuation policy.
    pub fn input_state(&mut self) -> InputStateObject {
        self.host.input_state().into()
    }

    /// Changes the native input mode using the host's raw-input commit boundary.
    pub fn set_input_mode(&mut self, mode: InputModeObject) -> DesktopSnapshotObject {
        self.host.set_input_mode(mode.into()).into()
    }

    /// Selects an absolute candidate index.
    pub fn select(&mut self, index: u32) -> DesktopSnapshotObject {
        self.host.select(index).into()
    }

    /// Returns an owned snapshot of the last valid frame.
    pub fn snapshot(&mut self) -> DesktopSnapshotObject {
        self.host.snapshot().into()
    }

    /// Applies runtime settings and persists them atomically.
    pub fn apply_settings(&mut self, settings: DesktopConfigObject) -> SettingsResultObject {
        self.host.apply_settings(settings.into()).into()
    }

    /// Reconciles retained UI settings with actual core settings.
    pub fn settings(&mut self) -> SettingsResultObject {
        let settings = self.host.settings();
        let snapshot = self.host.snapshot();
        SettingsResultObject {
            settings: settings.into(),
            snapshot: snapshot.into(),
            persistence_error: String::new(),
        }
    }

    /// Reloads settings from the configured store without saving them.
    pub fn reload_config(&mut self) -> SettingsResultObject {
        self.host.reload_config().into()
    }

    /// Returns the current supplemental source availability and replacement state.
    pub fn supplemental_sources(&mut self) -> SupplementalSourcesObject {
        self.host.supplemental_sources().into()
    }

    /// Returns real dictionary and input-scheme information without throwing.
    pub fn info(&mut self) -> InfoResultObject {
        match self.host.info() {
            Ok(info) => InfoResultObject {
                info: info.into(),
                error: String::new(),
            },
            Err(error) => InfoResultObject {
                info: empty_info(),
                error: error.to_string(),
            },
        }
    }

    /// Consumes the pending commit at most once.
    pub fn consume_commit(&mut self) -> String {
        self.host.consume_commit()
    }

    /// Persists learning and returns an error string on failure.
    pub fn persist(&mut self) -> String {
        self.host
            .persist()
            .err()
            .map(|error| error.to_string())
            .unwrap_or_default()
    }
}

impl From<DesktopConfigObject> for DesktopConfig {
    fn from(config: DesktopConfigObject) -> Self {
        Self {
            input_mode_switch_key: config.input_mode_switch_key,
            chinese_punctuation_mode: config.chinese_punctuation_mode,
            english_punctuation_mode: config.english_punctuation_mode,
            smart_punctuation_enabled: config.smart_punctuation_enabled,
            input_scheme: config.input_scheme,
            jianpin_enabled: config.jianpin_enabled,
            fuzzy: fuzzy_config(config.fuzzy_mask),
            page_size: u8::try_from(config.page_size).unwrap_or(u8::MAX),
            selection_threshold: config.selection_threshold,
            learning_paused: config.learning_paused,
            english_candidates_enabled: config.english_candidates_enabled,
            emoji_candidates_enabled: config.emoji_candidates_enabled,
            candidate_orientation: config.candidate_orientation,
            candidate_horizontal_width: config.candidate_horizontal_width,
            show_pinyin_in_candidates: config.show_pinyin_in_candidates,
            ..Self::default()
        }
    }
}

impl From<DesktopConfig> for DesktopConfigObject {
    fn from(config: DesktopConfig) -> Self {
        Self {
            input_mode_switch_key: config.input_mode_switch_key,
            chinese_punctuation_mode: config.chinese_punctuation_mode,
            english_punctuation_mode: config.english_punctuation_mode,
            smart_punctuation_enabled: config.smart_punctuation_enabled,
            input_scheme: config.input_scheme,
            jianpin_enabled: config.jianpin_enabled,
            fuzzy_mask: fuzzy_mask(&config.fuzzy),
            page_size: u32::from(config.page_size),
            selection_threshold: config.selection_threshold,
            learning_paused: config.learning_paused,
            english_candidates_enabled: config.english_candidates_enabled,
            emoji_candidates_enabled: config.emoji_candidates_enabled,
            candidate_orientation: config.candidate_orientation,
            candidate_horizontal_width: config.candidate_horizontal_width,
            show_pinyin_in_candidates: config.show_pinyin_in_candidates,
        }
    }
}

fn fuzzy_mask(fuzzy: &FuzzyConfig) -> u32 {
    [
        fuzzy.fuzzy_z_zh,
        fuzzy.fuzzy_c_ch,
        fuzzy.fuzzy_s_sh,
        fuzzy.fuzzy_n_l,
        fuzzy.fuzzy_f_h,
        fuzzy.fuzzy_r_l,
        fuzzy.fuzzy_an_ang,
        fuzzy.fuzzy_en_eng,
        fuzzy.fuzzy_in_ing,
        fuzzy.fuzzy_ian_iang,
        fuzzy.fuzzy_uan_uang,
    ]
    .into_iter()
    .enumerate()
    .fold(
        0,
        |mask, (bit, enabled)| {
            if enabled { mask | (1 << bit) } else { mask }
        },
    )
}

fn fuzzy_config(mask: u32) -> FuzzyConfig {
    FuzzyConfig {
        fuzzy_z_zh: mask & (1 << 0) != 0,
        fuzzy_c_ch: mask & (1 << 1) != 0,
        fuzzy_s_sh: mask & (1 << 2) != 0,
        fuzzy_n_l: mask & (1 << 3) != 0,
        fuzzy_f_h: mask & (1 << 4) != 0,
        fuzzy_r_l: mask & (1 << 5) != 0,
        fuzzy_an_ang: mask & (1 << 6) != 0,
        fuzzy_en_eng: mask & (1 << 7) != 0,
        fuzzy_in_ing: mask & (1 << 8) != 0,
        fuzzy_ian_iang: mask & (1 << 9) != 0,
        fuzzy_uan_uang: mask & (1 << 10) != 0,
    }
}

impl From<DesktopKeyObject> for DesktopKey {
    fn from(key: DesktopKeyObject) -> Self {
        Self {
            key: key.key,
            text: key.text,
            shift: key.shift,
            ctrl: key.ctrl,
            alt: key.alt,
        }
    }
}

fn desktop_status(status: &str) -> DesktopStatus {
    match status {
        "ready" => DesktopStatus::Ready,
        "resourceError" => DesktopStatus::ResourceError,
        "configError" => DesktopStatus::ConfigError,
        _ => DesktopStatus::EngineError,
    }
}

impl From<DesktopSnapshot> for DesktopSnapshotObject {
    fn from(snapshot: DesktopSnapshot) -> Self {
        Self {
            status: desktop_status(&snapshot.status),
            generation: snapshot.generation,
            preedit: snapshot
                .preedit
                .into_iter()
                .map(|item| PreeditObject {
                    text: item.text,
                    kind: item.kind,
                })
                .collect(),
            display_pinyin: snapshot.display_pinyin,
            raw_input: snapshot.raw_input,
            candidates: snapshot
                .candidates
                .into_iter()
                .map(|candidate| CandidateObject {
                    text: candidate.text,
                    key_span: candidate.key_span,
                    kind: candidate.kind,
                    source: candidate.source,
                    flags: candidate.flags,
                })
                .collect(),
            window_start: snapshot.window_start,
            highlight: snapshot.highlight,
            has_more: snapshot.has_more,
            commit: snapshot.commit,
            error: snapshot.error,
        }
    }
}

impl From<SupplementalSourceStatus> for SupplementalSourceStatusObject {
    fn from(status: SupplementalSourceStatus) -> Self {
        Self {
            available: status.available,
            enabled: status.enabled,
            path: status.path,
            error: status.error,
        }
    }
}

impl From<SupplementalSources> for SupplementalSourcesObject {
    fn from(sources: SupplementalSources) -> Self {
        Self {
            english: sources.english.into(),
            emoji: sources.emoji.into(),
            pending: sources.pending,
            pending_message: sources.pending_message,
        }
    }
}

impl From<SettingsResult> for SettingsResultObject {
    fn from(result: SettingsResult) -> Self {
        Self {
            settings: result.settings.into(),
            snapshot: result.snapshot.into(),
            persistence_error: result.persistence_error,
        }
    }
}

impl From<DesktopInfo> for DesktopInfoObject {
    fn from(info: DesktopInfo) -> Self {
        Self {
            dictionary_path: info.dictionary_path,
            entry_count: info.entry_count,
            key_count: info.key_count,
            has_language_model: info.has_language_model,
            has_learner: info.has_learner,
            scheme: info.scheme,
            scheme_code: info.scheme_code,
        }
    }
}

fn empty_info() -> DesktopInfoObject {
    DesktopInfoObject {
        dictionary_path: String::new(),
        entry_count: 0,
        key_count: 0,
        has_language_model: false,
        has_learner: false,
        scheme: String::new(),
        scheme_code: 0,
    }
}

/// Captures the platform text measurer inside the Rust component runtime.
#[component]
pub fn CandidateTextMeasurement() -> impl IntoElement {
    CANDIDATE_TEXT_MEASURER.with(|measurer| {
        *measurer.borrow_mut() = Some(Box::new(nsh_core::element::text_measurer()));
    });
    view()
}

#[native_module("lingxi-desktop/native")]
fn native(registry: &mut Registry) {
    registry
        .module::<Native>()
        .class::<DesktopHost>()
        .register::<CandidateTextMeasurement>()
        .register::<window_input::OwnedWindowInput>();
}
