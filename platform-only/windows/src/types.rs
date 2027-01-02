#![forbid(unsafe_code)]

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

fn default_version() -> u32 {
    1
}

fn default_input_scheme() -> String {
    "quanpin".to_owned()
}

fn default_input_mode_switch_key() -> String {
    "shift".to_owned()
}

fn default_chinese_punctuation_mode() -> String {
    "fullwidth".to_owned()
}

fn default_english_punctuation_mode() -> String {
    "halfwidth".to_owned()
}

fn normalize_input_mode_switch_key<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "shift" | "control" | "capsLock" | "disabled" => value,
        _ => default_input_mode_switch_key(),
    })
}

fn normalize_punctuation_mode<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "fullwidth" | "halfwidth" => value,
        _ => default_chinese_punctuation_mode(),
    })
}

fn normalize_english_punctuation_mode<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = String::deserialize(deserializer)?;
    Ok(match value.as_str() {
        "fullwidth" | "halfwidth" => value,
        _ => default_english_punctuation_mode(),
    })
}

fn default_true() -> bool {
    true
}

fn default_page_size() -> u8 {
    8
}

/// Explicit picks before a candidate becomes the stable first choice; 0 is off.
pub(crate) fn default_selection_threshold() -> u32 {
    2
}

fn deserialize_selection_threshold<'de, D: serde::Deserializer<'de>>(input: D) -> Result<u32, D::Error> {
    Ok(Value::deserialize(input)?
        .as_u64()
        .filter(|value| *value <= 4)
        .map_or_else(default_selection_threshold, |value| value as u32))
}

fn default_candidate_orientation() -> String {
    "horizontal".to_owned()
}

fn default_candidate_horizontal_width() -> u32 {
    398
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PagingKeys {
    #[default]
    Both,
    MinusEquals,
    Brackets,
    ArrowsOnly,
}

impl PagingKeys {
    pub fn punctuation_delta(self, key: &str) -> Option<i16> {
        match (self, key) {
            (Self::Both | Self::MinusEquals, "-") | (Self::Both | Self::Brackets, "[") => Some(-1),
            (Self::Both | Self::MinusEquals, "=") | (Self::Both | Self::Brackets, "]") => Some(1),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct DesktopConfig {
    #[serde(default = "default_version")]
    pub version: u32,
    #[serde(rename = "inputScheme", default = "default_input_scheme")]
    pub input_scheme: String,
    #[serde(
        rename = "inputModeSwitchKey",
        default = "default_input_mode_switch_key",
        deserialize_with = "normalize_input_mode_switch_key"
    )]
    pub input_mode_switch_key: String,
    #[serde(
        rename = "chinesePunctuationMode",
        default = "default_chinese_punctuation_mode",
        deserialize_with = "normalize_punctuation_mode"
    )]
    pub chinese_punctuation_mode: String,
    #[serde(
        rename = "englishPunctuationMode",
        default = "default_english_punctuation_mode",
        deserialize_with = "normalize_english_punctuation_mode"
    )]
    pub english_punctuation_mode: String,
    #[serde(rename = "jianpinEnabled", default = "default_true")]
    pub jianpin_enabled: bool,
    #[serde(rename = "smartPunctuationEnabled", default = "default_true")]
    pub smart_punctuation_enabled: bool,
    #[serde(default = "default_page_size")]
    pub page_size: u8,
    #[serde(rename = "pagingKeys")]
    pub paging_keys: PagingKeys,
    #[serde(rename = "spacingHanLatin")]
    pub spacing_han_latin: bool,
    #[serde(rename = "spacingHanDigit")]
    pub spacing_han_digit: bool,
    #[serde(rename = "dateTimeCandidatesEnabled")]
    pub date_time_candidates_enabled: bool,
    #[serde(rename = "vShortcutsEnabled")]
    pub v_shortcuts_enabled: bool,
    pub auxiliary: AuxiliarySettings,
    pub voice: VoicePreferences,
    #[serde(default = "default_selection_threshold", deserialize_with = "deserialize_selection_threshold")]
    pub selection_threshold: u32,
    pub learning_paused: bool,
    #[serde(rename = "privacyMode")]
    pub privacy_mode: bool,
    #[serde(rename = "workbenchDisableAI")]
    pub workbench_disable_ai: bool,
    #[serde(rename = "workbenchDisableLearning")]
    pub workbench_disable_learning: bool,
    #[serde(rename = "workbenchDisableHistory")]
    pub workbench_disable_history: bool,
    #[serde(rename = "workbenchHistory")]
    pub workbench_history: crate::WorkbenchHistorySettings,
    #[serde(default = "default_true")]
    pub english_candidates_enabled: bool,
    #[serde(default = "default_true")]
    pub emoji_candidates_enabled: bool,
    #[serde(rename = "showPinyinInCandidates")]
    pub show_pinyin_in_candidates: bool,
    #[serde(
        rename = "candidateOrientation",
        default = "default_candidate_orientation"
    )]
    pub candidate_orientation: String,
    #[serde(
        rename = "candidateHorizontalWidth",
        default = "default_candidate_horizontal_width"
    )]
    pub candidate_horizontal_width: u32,
    #[serde(flatten)]
    pub fuzzy: FuzzyConfig,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AuxiliarySettings {
    pub enabled: bool,
    pub trigger: String,
    pub show_annotations: bool,
    pub keep_empty: bool,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

impl Default for AuxiliarySettings {
    fn default() -> Self {
        Self {
            enabled: false,
            trigger: ";".to_owned(),
            show_annotations: false,
            keep_empty: true,
            extra: BTreeMap::new(),
        }
    }
}

/// Preferences for local, foreground-only Workbench dictation.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct VoicePreferences {
    pub enabled: bool,
    pub overlay_dismiss_ms: u32,
    pub windows_preview_key: String,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

impl Default for VoicePreferences {
    fn default() -> Self {
        Self { enabled: true, overlay_dismiss_ms: 15_000, windows_preview_key: "F8".into(), extra: BTreeMap::new() }
    }
}

impl AuxiliarySettings {
    pub(crate) fn trigger_byte(&self) -> u8 {
        match self.trigger.as_bytes() {
            [byte] if byte.is_ascii_punctuation() && *byte != b'\'' => *byte,
            _ => b';',
        }
    }
}

impl DesktopConfig {
    pub(crate) fn workbench_learning_enabled(&self) -> bool {
        !self.learning_paused && !self.privacy_mode && !self.workbench_disable_learning
    }
}

impl Default for DesktopConfig {
    fn default() -> Self {
        Self {
            version: default_version(),
            input_scheme: default_input_scheme(),
            input_mode_switch_key: default_input_mode_switch_key(),
            chinese_punctuation_mode: default_chinese_punctuation_mode(),
            english_punctuation_mode: default_english_punctuation_mode(),
            smart_punctuation_enabled: true,
            jianpin_enabled: true,
            page_size: default_page_size(),
            paging_keys: PagingKeys::default(),
            spacing_han_latin: false,
            spacing_han_digit: false,
            date_time_candidates_enabled: true,
            v_shortcuts_enabled: true,
            auxiliary: AuxiliarySettings::default(),
            voice: VoicePreferences::default(),
            selection_threshold: default_selection_threshold(),
            learning_paused: false,
            privacy_mode: false,
            workbench_disable_ai: false,
            workbench_disable_learning: false,
            workbench_disable_history: false,
            workbench_history: crate::WorkbenchHistorySettings::default(),
            english_candidates_enabled: true,
            emoji_candidates_enabled: true,
            show_pinyin_in_candidates: false,
            candidate_orientation: default_candidate_orientation(),
            candidate_horizontal_width: default_candidate_horizontal_width(),
            fuzzy: FuzzyConfig::default(),
            extra: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SupplementalSourceStatus {
    pub available: bool,
    pub enabled: bool,
    pub path: String,
    pub error: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SupplementalSources {
    pub english: SupplementalSourceStatus,
    pub emoji: SupplementalSourceStatus,
    pub pending: bool,
    pub pending_message: String,
}

pub type DesktopSettings = DesktopConfig;

#[derive(Debug, Clone, PartialEq)]
pub struct SettingsResult {
    pub settings: DesktopSettings,
    pub snapshot: DesktopSnapshot,
    pub persistence_error: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LearningStatistics {
    pub learning_enabled: bool,
    pub statistics_clear_pending: bool,
    pub user_words: u32,
    pub counts: u32,
    pub ngrams: u32,
    pub tick: u32,
    pub dropped_entries: u32,
    pub skipped_lines: u32,
    pub blocked_files: u32,
    pub corrupt_files: u32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DictionaryOperationResult {
    pub library: crate::dictionary_library::DictionaryLibrarySnapshot,
    pub snapshot: DesktopSnapshot,
    pub entry: Option<crate::dictionary_library::DictionaryEntry>,
    pub applied: bool,
    pub saved: bool,
    pub cancelled: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct LearningOperationResult {
    pub statistics: LearningStatistics,
    pub snapshot: DesktopSnapshot,
    pub applied: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DesktopInfo {
    pub dictionary_path: String,
    pub entry_count: u32,
    pub key_count: u32,
    pub has_language_model: bool,
    pub has_learner: bool,
    pub scheme: String,
    pub scheme_code: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct FuzzyConfig {
    pub fuzzy_z_zh: bool,
    pub fuzzy_c_ch: bool,
    pub fuzzy_s_sh: bool,
    pub fuzzy_n_l: bool,
    pub fuzzy_f_h: bool,
    pub fuzzy_r_l: bool,
    pub fuzzy_an_ang: bool,
    pub fuzzy_en_eng: bool,
    pub fuzzy_in_ing: bool,
    pub fuzzy_ian_iang: bool,
    pub fuzzy_uan_uang: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DesktopKey {
    pub key: String,
    pub text: String,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreeditItem {
    pub text: String,
    pub kind: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutputSource {
    L1Candidate,
    UnverifiedCandidate,
    Raw,
    Direct,
    Punctuation,
    Correction,
    Voice,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutputSpan {
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub source: OutputSource,
    pub trusted: bool,
    pub engine_epoch: u64,
    pub generation: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutputSnapshot {
    pub text: String,
    pub revision: u64,
    pub digest: [u8; 32],
    pub utf16_len: u32,
    pub can_undo: bool,
    pub spans: Vec<OutputSpan>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateItem {
    pub text: String,
    pub auxiliary_annotation: String,
    pub key_span: u32,
    pub kind: u32,
    pub source: u32,
    pub flags: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UtilityToolItem {
    pub token: String,
    pub label: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UtilityToolbar {
    pub kind: String,
    pub query: String,
    pub items: Vec<UtilityToolItem>,
    pub has_more: bool,
    pub notice: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DesktopSnapshot {
    pub auxiliary_code: String,
    pub auxiliary_active: bool,
    pub auxiliary_available: bool,
    pub status: String,
    pub generation: u64,
    pub preedit: Vec<PreeditItem>,
    pub display_pinyin: String,
    pub raw_input: String,
    pub candidates: Vec<CandidateItem>,
    /// Engine capacity for this frame, including while a saved change is pending.
    pub live_page_size: u8,
    pub window_start: u32,
    pub highlight: u32,
    pub has_more: bool,
    pub utility_toolbar: Option<UtilityToolbar>,
    pub commit: String,
    pub error: String,
}

impl Default for DesktopSnapshot {
    fn default() -> Self {
        Self {
            status: "ready".to_owned(),
            generation: 0,
            preedit: Vec::new(),
            display_pinyin: String::new(),
            raw_input: String::new(),
            candidates: Vec::new(),
            live_page_size: default_page_size(),
            window_start: 0,
            highlight: 0,
            has_more: false,
            utility_toolbar: None,
            auxiliary_code: String::new(),
            auxiliary_active: false,
            auxiliary_available: false,
            commit: String::new(),
            error: String::new(),
        }
    }
}
