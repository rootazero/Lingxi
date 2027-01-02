mod ai_bridge;
mod voice_bridge;
mod library_dialog;
mod window_input;

// Each desktop target supplies construction and path policy from platform-only.
#[cfg(target_os = "windows")]
use lingxi_windows::desktop as platform;
#[cfg(not(target_os = "windows"))]
compile_error!("the NSH desktop platform adapter is currently implemented only for Windows");

use lingxi_windows::ai::{
    AiPreferencesView, AiResponseSpeed, AiSettingsUpdate, CloudConsentRecord, ProviderPreference, SecretUpdate,
};
use lingxi_windows::input::{InputMode, InputState};
use lingxi_windows::types::{
    OutputSnapshot, OutputSource, OutputSpan, PagingKeys, SupplementalSourceStatus, SupplementalSources,
};
use lingxi_windows::{
    DictionaryEntry, DictionaryLibrarySnapshot, DictionaryOperationResult, DictionaryRole,
    LearningOperationResult, LearningStatistics,
};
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
        "8".to_owned()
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

    /// Creates the user host using the platform's independent dictionary installation.
    pub fn create_user_host() -> DesktopHost {
        DesktopHost {
            host: platform::create_user_host(Path::new(env!("CARGO_MANIFEST_DIR"))),
            ai: ai_bridge::AiBridge::default(),
            voice: voice_bridge::VoiceBridge::default(),
            updates: platform::DictionaryUpdateSession::start(),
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum DictionaryRoleObject {
    Base,
    Extension,
    Auxiliary,
}

impl From<DictionaryRoleObject> for DictionaryRole {
    fn from(role: DictionaryRoleObject) -> Self {
        match role {
            DictionaryRoleObject::Base => Self::Base,
            DictionaryRoleObject::Extension => Self::Extension,
            DictionaryRoleObject::Auxiliary => Self::Auxiliary,
        }
    }
}

impl From<DictionaryRole> for DictionaryRoleObject {
    fn from(role: DictionaryRole) -> Self {
        match role {
            DictionaryRole::Base => Self::Base,
            DictionaryRole::Extension => Self::Extension,
            DictionaryRole::Auxiliary => Self::Auxiliary,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DictionaryEntryObject {
    pub id: String,
    pub role: DictionaryRoleObject,
    pub display_name: String,
    pub path: String,
    pub byte_length: u64,
    pub sha256: String,
    pub entry_count: u64,
    pub key_count: u64,
    pub auxiliary_options: Option<AuxiliaryImportOptionsObject>,
    pub bundled: bool,
    pub available: bool,
    pub error: Option<String>,
}

impl From<DictionaryEntry> for DictionaryEntryObject {
    fn from(entry: DictionaryEntry) -> Self {
        Self {
            id: entry.id,
            role: entry.role.into(),
            display_name: entry.display_name,
            path: entry.path.to_string_lossy().into_owned(),
            byte_length: entry.byte_length,
            sha256: entry.sha256,
            entry_count: entry.entry_count as u64,
            key_count: entry.key_count as u64,
            auxiliary_options: entry.auxiliary_options.map(Into::into),
            bundled: entry.bundled,
            available: entry.available,
            error: entry.error,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct ExtensionErrorObject {
    pub id: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DictionaryLibrarySnapshotObject {
    pub entries: Vec<DictionaryEntryObject>,
    pub effective_base_id: String,
    pub enabled_extension_ids: Vec<String>,
    pub effective_auxiliary_id: Option<String>,
    pub selected_auxiliary_id: Option<String>,
    /// Why the selected auxiliary table is off; the dictionaries themselves are unaffected.
    pub auxiliary_error: Option<String>,
    /// Why enabled optional extensions are off; they stay enabled.
    pub extension_errors: Vec<ExtensionErrorObject>,
    pub pending_desired_base_id: Option<String>,
    pub pending_enabled_extension_ids: Vec<String>,
    pub pending_message: Option<String>,
    pub library_error: Option<String>,
}

impl From<DictionaryLibrarySnapshot> for DictionaryLibrarySnapshotObject {
    fn from(snapshot: DictionaryLibrarySnapshot) -> Self {
        Self {
            entries: snapshot.entries.into_iter().map(Into::into).collect(),
            effective_base_id: snapshot.effective_base_id,
            enabled_extension_ids: snapshot.enabled_extension_ids,
            effective_auxiliary_id: snapshot.effective_auxiliary_id,
            pending_desired_base_id: snapshot.pending_desired_base_id,
            pending_enabled_extension_ids: snapshot.pending_enabled_extension_ids,
            pending_message: snapshot.pending_message,
            library_error: snapshot.library_error,
            selected_auxiliary_id: snapshot.selected_auxiliary_id,
            auxiliary_error: snapshot.auxiliary_error,
            extension_errors: snapshot
                .extension_errors
                .into_iter()
                .map(|(id, message)| ExtensionErrorObject { id, message })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DictionaryOperationResultObject {
    pub library: DictionaryLibrarySnapshotObject,
    pub snapshot: DesktopSnapshotObject,
    pub entry: Option<DictionaryEntryObject>,
    pub applied: bool,
    pub saved: bool,
    pub cancelled: bool,
    pub error: Option<String>,
}

impl From<DictionaryOperationResult> for DictionaryOperationResultObject {
    fn from(result: DictionaryOperationResult) -> Self {
        Self {
            library: result.library.into(),
            snapshot: result.snapshot.into(),
            entry: result.entry.map(Into::into),
            applied: result.applied,
            saved: result.saved,
            cancelled: result.cancelled,
            error: result.error,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct LearningStatisticsObject {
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

impl From<LearningStatistics> for LearningStatisticsObject {
    fn from(statistics: LearningStatistics) -> Self {
        Self {
            learning_enabled: statistics.learning_enabled,
            statistics_clear_pending: statistics.statistics_clear_pending,
            user_words: statistics.user_words,
            counts: statistics.counts,
            ngrams: statistics.ngrams,
            tick: statistics.tick,
            dropped_entries: statistics.dropped_entries,
            skipped_lines: statistics.skipped_lines,
            blocked_files: statistics.blocked_files,
            corrupt_files: statistics.corrupt_files,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct LearningOperationResultObject {
    pub statistics: LearningStatisticsObject,
    pub snapshot: DesktopSnapshotObject,
    pub applied: bool,
    pub error: Option<String>,
}

impl From<LearningOperationResult> for LearningOperationResultObject {
    fn from(result: LearningOperationResult) -> Self {
        Self {
            statistics: result.statistics.into(),
            snapshot: result.snapshot.into(),
            applied: result.applied,
            error: result.error,
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq, JsObject)]
pub struct OutputSpanObject {
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub source: String,
    pub trusted: bool,
    pub engine_epoch: u64,
    pub generation: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, JsObject)]
pub struct OutputSnapshotObject {
    pub text: String,
    pub revision: u64,
    pub digest: Vec<u8>,
    pub utf16_len: u32,
    pub can_undo: bool,
    pub spans: Vec<OutputSpanObject>,
}

#[derive(Debug, Clone, PartialEq, Eq, JsObject)]
pub struct OutputProofStatusObject {
    pub eligible: bool,
    pub readback: String,
    pub revision: u64,
    pub start_utf16: u32,
    pub end_utf16: u32,
    pub source: String,
}

fn output_source(source: OutputSource) -> String {
    match source {
        OutputSource::L1Candidate => "l1Candidate",
        OutputSource::UnverifiedCandidate => "unverifiedCandidate",
        OutputSource::Raw => "raw",
        OutputSource::Direct => "direct",
        OutputSource::Punctuation => "punctuation",
        OutputSource::Correction => "correction",
        OutputSource::Voice => "voice",
    }
    .to_owned()
}

impl From<OutputSpan> for OutputSpanObject {
    fn from(span: OutputSpan) -> Self {
        Self {
            start_utf16: span.start_utf16,
            end_utf16: span.end_utf16,
            source: output_source(span.source),
            trusted: span.trusted,
            engine_epoch: span.engine_epoch,
            generation: span.generation,
        }
    }
}

impl From<OutputSnapshot> for OutputSnapshotObject {
    fn from(snapshot: OutputSnapshot) -> Self {
        Self {
            text: snapshot.text,
            revision: snapshot.revision,
            digest: snapshot.digest.to_vec(),
            utf16_len: snapshot.utf16_len,
            can_undo: snapshot.can_undo,
            spans: snapshot.spans.into_iter().map(Into::into).collect(),
        }
    }
}

fn output_proof_source(source: lingxi_windows::OutputProofSource) -> String {
    match source {
        lingxi_windows::OutputProofSource::L1Candidate => "l1Candidate",
        lingxi_windows::OutputProofSource::L1WithPunctuation => "l1WithPunctuation",
    }
    .to_owned()
}

fn output_proof_status(host: &NativeHost) -> OutputProofStatusObject {
    let snapshot = host.output_snapshot();
    let Some(proof) = host.output_proof() else {
        return OutputProofStatusObject {
            eligible: false,
            readback: String::new(),
            revision: snapshot.revision,
            start_utf16: 0,
            end_utf16: 0,
            source: String::new(),
        };
    };
    let Some(readback) = host.read_output_proof(&proof) else {
        return OutputProofStatusObject {
            eligible: false,
            readback: String::new(),
            revision: snapshot.revision,
            start_utf16: 0,
            end_utf16: 0,
            source: String::new(),
        };
    };
    OutputProofStatusObject {
        eligible: true,
        readback,
        revision: proof.revision(),
        start_utf16: proof.start_utf16(),
        end_utf16: proof.end_utf16(),
        source: output_proof_source(proof.source()),
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum AuxiliaryRuleObject {
    None,
    FirstLast,
    Stroke,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct AuxiliaryImportOptionsObject {
    pub rule: AuxiliaryRuleObject,
}

impl From<lingxi_windows::AuxiliaryImportOptions> for AuxiliaryImportOptionsObject {
    fn from(options: lingxi_windows::AuxiliaryImportOptions) -> Self {
        use lingxi_windows::AuxiliaryRule;
        Self {
            rule: match options.rule {
                AuxiliaryRule::None => AuxiliaryRuleObject::None,
                AuxiliaryRule::FirstLast => AuxiliaryRuleObject::FirstLast,
                AuxiliaryRule::Stroke => AuxiliaryRuleObject::Stroke,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct AuxiliarySettingsObject {
    pub enabled: bool,
    pub trigger: String,
    pub show_annotations: bool,
    pub keep_empty: bool,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct VoicePreferencesObject {
    pub enabled: bool,
    pub overlay_dismiss_ms: u32,
    pub windows_preview_key: Option<String>,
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
    pub paging_keys: Option<PagingKeysObject>,
    pub spacing_han_latin: Option<bool>,
    pub spacing_han_digit: Option<bool>,
    pub date_time_candidates_enabled: Option<bool>,
    pub v_shortcuts_enabled: Option<bool>,
    pub selection_threshold: u32,
    pub learning_paused: bool,
    pub privacy_mode: Option<bool>,
    pub workbench_disable_ai: Option<bool>,
    pub workbench_disable_learning: Option<bool>,
    pub workbench_disable_history: Option<bool>,
    pub workbench_history: Option<WorkbenchHistorySettingsObject>,
    pub auxiliary: Option<AuxiliarySettingsObject>,
    pub voice: Option<VoicePreferencesObject>,
    pub english_candidates_enabled: bool,
    pub emoji_candidates_enabled: bool,
    pub candidate_orientation: String,
    pub candidate_horizontal_width: u32,
    pub show_pinyin_in_candidates: bool,
}

#[derive(Debug, Clone, JsObject)]
pub struct UsageCountsObject {
    pub hanzi: u64,
    pub chinese_words: u64,
    pub english_words: u64,
    pub commits: u64,
}

#[derive(Debug, Clone, JsObject)]
pub struct VocabularyLevelObject {
    pub level: String,
    pub total: u64,
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
}

#[derive(Debug, Clone, JsObject)]
pub struct WorkbenchStatisticsObject {
    pub today: UsageCountsObject,
    pub recent7_days: UsageCountsObject,
    pub total: UsageCountsObject,
    pub active_days: u64,
    pub first_day: u32,
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
    pub used: u64,
    pub new_this_week: u64,
    pub levels: Vec<VocabularyLevelObject>,
    pub data_directory: Option<String>,
    pub data_files: Option<u64>,
    pub data_bytes: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, JsObject)]
pub struct WorkbenchHistoryResultObject {
    pub record_count: u32,
    pub byte_count: u32,
    pub error: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, JsObject)]
pub struct WorkbenchHistorySettingsObject {
    pub enabled: bool,
    pub ttl_days: u32,
    pub max_records: u32,
    pub max_mib: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum PagingKeysObject {
    Both,
    MinusEquals,
    Brackets,
    ArrowsOnly,
}

impl From<PagingKeysObject> for PagingKeys {
    fn from(keys: PagingKeysObject) -> Self {
        match keys {
            PagingKeysObject::Both => Self::Both,
            PagingKeysObject::MinusEquals => Self::MinusEquals,
            PagingKeysObject::Brackets => Self::Brackets,
            PagingKeysObject::ArrowsOnly => Self::ArrowsOnly,
        }
    }
}

impl From<PagingKeys> for PagingKeysObject {
    fn from(keys: PagingKeys) -> Self {
        match keys {
            PagingKeys::Both => Self::Both,
            PagingKeys::MinusEquals => Self::MinusEquals,
            PagingKeys::Brackets => Self::Brackets,
            PagingKeys::ArrowsOnly => Self::ArrowsOnly,
        }
    }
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
    pub auxiliary_annotation: String,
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
pub struct UtilityToolItemObject {
    pub token: String,
    pub label: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct UtilityToolbarObject {
    pub kind: String,
    pub query: String,
    pub items: Vec<UtilityToolItemObject>,
    pub has_more: bool,
    pub notice: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopSnapshotObject {
    pub status: DesktopStatus,
    pub generation: u64,
    pub preedit: Vec<PreeditObject>,
    pub display_pinyin: String,
    pub raw_input: String,
    pub candidates: Vec<CandidateObject>,
    pub live_page_size: u32,
    pub window_start: u32,
    pub highlight: u32,
    pub has_more: bool,
    pub utility_toolbar: Option<UtilityToolbarObject>,
    pub auxiliary_code: String,
    pub auxiliary_active: bool,
    pub auxiliary_available: bool,
    pub commit: String,
    pub error: String,
}

#[derive(Clone, PartialEq, JsObject)]
pub struct ResolvedPreferencesLocation {
    pub path: String,
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct PreferencesLocationResult {
    pub opened: bool,
    pub error: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum OfflinePublicationStatus {
    Unavailable,
    Published,
    Failed,
}

impl From<lingxi_windows::offline_settings::OfflinePublication> for OfflinePublicationStatus {
    fn from(value: lingxi_windows::offline_settings::OfflinePublication) -> Self {
        use lingxi_windows::offline_settings::OfflinePublication;
        match value {
            OfflinePublication::Unavailable => Self::Unavailable,
            OfflinePublication::Published(_) => Self::Published,
            OfflinePublication::Failed => Self::Failed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct OfflinePublicationObject {
    pub status: OfflinePublicationStatus,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SettingsResultObject {
    pub settings: DesktopConfigObject,
    pub snapshot: DesktopSnapshotObject,
    pub persistence_error: String,
    pub offline_publication: OfflinePublicationStatus,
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

#[derive(Clone, PartialEq, JsObject)]
pub struct AiCloudConsentObject {
    pub origin: String,
    pub target: Option<String>,
    pub policy_revision: u64,
    pub field_scope: String,
    pub granted: bool,
}

impl std::fmt::Debug for AiCloudConsentObject {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiCloudConsentObject")
            .field("cloud_origin", &lingxi_windows::ai::cloud_origin(&self.origin))
            .finish_non_exhaustive()
    }
}

impl From<CloudConsentRecord> for AiCloudConsentObject {
    fn from(consent: CloudConsentRecord) -> Self {
        Self {
            origin: consent.origin,
            target: consent.target,
            policy_revision: consent.policy_revision,
            field_scope: consent.field_scope,
            granted: consent.granted,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum AiResponseSpeedObject {
    Fast,
    Balanced,
    Deep,
}

#[derive(Clone, PartialEq, JsObject)]
pub struct AiPreferencesObject {
    pub master_enabled: bool,
    pub l2_enabled: bool,
    pub l3_auto_consent: bool,
    pub provider: String,
    pub replacement_slots: u32,
    pub local_endpoint: String,
    pub local_model: String,
    pub cloud_endpoint: String,
    pub cloud_model: String,
    pub response_speed: AiResponseSpeedObject,
    pub has_cloud_key: bool,
    pub cloud_consent: Option<AiCloudConsentObject>,
}

impl std::fmt::Debug for AiPreferencesObject {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiPreferencesObject")
            .field("cloud_origin", &lingxi_windows::ai::cloud_origin(&self.cloud_endpoint))
            .finish_non_exhaustive()
    }
}

impl From<AiPreferencesView> for AiPreferencesObject {
    fn from(preferences: AiPreferencesView) -> Self {
        Self {
            master_enabled: preferences.master_enabled,
            l2_enabled: preferences.l2_enabled,
            l3_auto_consent: preferences.l3_auto_consent,
            provider: match preferences.provider {
                ProviderPreference::Local => "local".to_owned(),
                ProviderPreference::Cloud => "cloud".to_owned(),
            },
            replacement_slots: u32::from(preferences.replacement_slots),
            local_endpoint: preferences.local_endpoint,
            local_model: preferences.local_model,
            cloud_endpoint: preferences.cloud_endpoint,
            cloud_model: preferences.cloud_model,
            response_speed: match preferences.response_speed {
                AiResponseSpeed::Fast => AiResponseSpeedObject::Fast,
                AiResponseSpeed::Balanced => AiResponseSpeedObject::Balanced,
                AiResponseSpeed::Deep => AiResponseSpeedObject::Deep,
            },
            has_cloud_key: preferences.has_cloud_key,
            cloud_consent: preferences.cloud_consent.map(Into::into),
        }
    }
}

#[derive(Clone, PartialEq, JsObject)]
pub struct AiSettingsUpdateObject {
    pub master_enabled: bool,
    pub l2_enabled: bool,
    pub l3_auto_consent: bool,
    pub provider: String,
    pub replacement_slots: u32,
    pub local_endpoint: String,
    pub local_model: String,
    pub cloud_endpoint: String,
    pub cloud_model: String,
    pub response_speed: String,
    pub cloud_key_action: String,
    pub cloud_key: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct AiSettingsResultObject {
    pub preferences: AiPreferencesObject,
    pub saved: bool,
    pub error: String,
}

fn ai_settings_failure(host: &NativeHost, error: &str) -> AiSettingsResultObject {
    AiSettingsResultObject {
        preferences: host.ai_preferences().into(),
        saved: false,
        error: error.to_owned(),
    }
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
    ai: ai_bridge::AiBridge,
    voice: voice_bridge::VoiceBridge,
    updates: platform::DictionaryUpdateSession,
}

impl DesktopHost {
    fn revalidate_workbench_target(&mut self) {
        if !window_input::verified_workbench_target(None) {
            self.host.revoke_unverified_workbench_target();
        }
    }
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
            ai: ai_bridge::AiBridge::default(),
            voice: voice_bridge::VoiceBridge::default(),
            updates: platform::DictionaryUpdateSession::inactive(),
        }
    }

    /// Polls the worker and adopts complete resources at an idle input boundary.
    pub fn dictionary_updates(&mut self) -> String { self.updates.status(&mut self.host) }

    /// Enqueues an action; network and validation stay on the platform worker.
    pub fn dictionary_update_command(&mut self, action: String, checks: bool, install: bool) -> String {
        self.updates.command(&mut self.host, &action, checks, install)
    }

    /// Installs the offered update, dropping only the resources the user confirmed.
    pub fn dictionary_install(&mut self, confirmed_dropped: Vec<String>) -> String {
        self.updates
            .install(&mut self.host, &confirmed_dropped.into_iter().collect())
    }

    /// Downloads, stops or removes one optional resource by its release resource ID.
    pub fn dictionary_resource_command(&mut self, action: String, id: String) -> String {
        self.updates.resource_command(&mut self.host, &action, &id)
    }

    /// The license text of one optional resource, or why it cannot be shown.
    pub fn dictionary_license(&mut self, id: String) -> String {
        self.updates.license_text(&id)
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
        let verified = window_input::verified_workbench_target(Some(&input));
        match lingxi_windows::WindowInput::try_from(input) {
            Ok(input) if verified => {
                self.host.process_verified_workbench_input(input).into()
            }
            Ok(input) => self.host.process_input(input).into(),
            Err(_) => self.host.snapshot().into(),
        }
    }

    /// Routes a captured navigation or Space event to the current L2 token only.
    pub fn process_l2_key(
        &mut self,
        input: window_input::WindowInputObject,
        token: String,
        generation: u64,
    ) -> DesktopSnapshotObject {
        if !window_input::verified_workbench_target(Some(&input)) {
            self.host.revoke_unverified_workbench_target();
            return self.host.snapshot().into();
        }
        match (lingxi_windows::WindowInput::try_from(input), ai_bridge::current_token(&self.host, &token)) {
            (Ok(input), Some(token)) => self.host.process_verified_l2_key(input, token, generation).into(),
            _ => self.host.snapshot().into(),
        }
    }

    /// Classify decoded candidate shortcuts with the host's current input rules.
    pub fn candidate_text_key(&self, text: String) -> Option<String> {
        self.host.candidate_text_key(&text)
    }

    /// Consume the captured event identity when the visible grid handles the key itself.
    pub fn acknowledge_candidate_input(&mut self, input: window_input::WindowInputObject) -> bool {
        let verified = window_input::verified_workbench_target(Some(&input));
        if !verified { self.host.revoke_unverified_workbench_target(); }
        verified
    }

    /// Keep shortcut interception consistent with the focused preview.
    pub fn set_lookup_available(&self, available: bool) {
        window_input::set_lookup_available(available && self.host.manual_l2_available());
    }

    /// Retire the previous presentation's candidate identities.
    pub fn set_candidates_expanded(&mut self, generation: u64, expanded: bool) {
        self.host.set_candidates_expanded(generation, expanded);
    }

    /// Freeze late L2 updates after explicit local navigation.
    pub fn navigate_candidates(&mut self, generation: u64) {
        self.host.navigate_candidates(generation);
    }

    /// Read an owned, generation-checked slice in original local order.
    pub fn local_candidates(&self, generation: u64, start: u32, limit: u32) -> Option<DesktopSnapshotObject> {
        self.host.local_candidates(generation, start, limit).map(Into::into)
    }

    /// Select a visible local item, resolving its current display slot at commit time.
    pub fn select_local_candidate(&mut self, generation: u64, index: u32) -> DesktopSnapshotObject {
        self.host.select_local_candidate(generation, index, window_input::verified_workbench_target(None)).into()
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
        if self.host.l2_promotion_installed() && self.host.promoted_candidate_index().is_none_or(|primary| primary == index) { return self.host.snapshot().into(); }
        if window_input::verified_workbench_target(None) {
            self.host.select_verified_workbench_candidate(index).into()
        } else {
            self.host.select(index).into()
        }
    }

    /// Returns an owned snapshot of the last valid frame.
    pub fn snapshot(&mut self) -> DesktopSnapshotObject {
        self.host.preview_snapshot().into()
    }

    /// Applies runtime settings and persists them atomically.
    pub fn apply_settings(&mut self, settings: DesktopConfigObject) -> SettingsResultObject {
        let retained = self.host.settings();
        let inherit_privacy = settings.privacy_mode.is_none();
        let disable_ai = settings.workbench_disable_ai.unwrap_or(retained.workbench_disable_ai);
        let disable_learning = settings.workbench_disable_learning.unwrap_or(retained.workbench_disable_learning);
        let disable_history = settings.workbench_disable_history.unwrap_or(retained.workbench_disable_history);
        let inherit_history = settings.workbench_history.is_none();
        let inherit_auxiliary = settings.auxiliary.is_none();
        let inherit_voice = settings.voice.is_none();
        let mut next: DesktopConfig = settings.into();
        if inherit_voice { next.voice = retained.voice; }
        if inherit_auxiliary {
            next.auxiliary = retained.auxiliary;
        } else {
            next.auxiliary.extra = retained.auxiliary.extra;
        }
        if inherit_privacy { next.privacy_mode = retained.privacy_mode; }
        next.workbench_disable_ai = disable_ai;
        next.workbench_disable_learning = disable_learning;
        next.workbench_disable_history = disable_history;
        if inherit_history { next.workbench_history = retained.workbench_history; }
        let result = self.host.apply_settings(next);
        self.settings_result(result)
    }

    /// Reconciles retained UI settings with actual core settings.
    pub fn settings(&mut self) -> SettingsResultObject {
        let settings = self.host.settings();
        let snapshot = self.host.snapshot();
        SettingsResultObject {
            settings: settings.into(),
            snapshot: snapshot.into(),
            persistence_error: String::new(),
            offline_publication: self.host.offline_publication().into(),
        }
    }

    /// Reports publication only; does not attest that a system client adopted the snapshot.
    pub fn offline_publication(&self) -> OfflinePublicationObject {
        OfflinePublicationObject { status: self.host.offline_publication().into() }
    }

    /// Reconciles the latest durable settings without applying the editor's draft.
    pub fn retry_offline_publication(&mut self) -> OfflinePublicationObject {
        OfflinePublicationObject { status: self.host.refresh_offline_publication().into() }
    }

    fn settings_result(&self, result: SettingsResult) -> SettingsResultObject {
        let mut output: SettingsResultObject = result.into();
        output.offline_publication = self.host.offline_publication().into();
        output
    }

    /// Resolve a store-owned target without launching the platform shell.
    pub fn resolve_preferences_location(&self, target: String) -> ResolvedPreferencesLocation {
        match platform::resolve_preferences_location(&self.host, &target) {
            Ok(path) => ResolvedPreferencesLocation { path: path.to_string_lossy().into_owned(), error: String::new() },
            Err(error) => ResolvedPreferencesLocation { path: String::new(), error },
        }
    }

    /// Opens a location owned by the configuration store in the platform shell.
    pub fn open_preferences_location(&self, target: String) -> PreferencesLocationResult {
        let result = platform::open_preferences_location(&self.host, &target);
        PreferencesLocationResult {
            opened: result.is_ok(),
            error: result.err().unwrap_or_default(),
        }
    }

    /// Operates the local toolbar attached to the current Workbench input target.
    pub fn utility_toolbar_action(&mut self, action: String, value: String) -> DesktopSnapshotObject {
        #[cfg(windows)]
        return self.host.utility_toolbar_action(&action, &value).into();
        #[cfg(not(windows))]
        {
            let _ = (action, value);
            self.host.snapshot().into()
        }
    }

    /// Reloads settings from the configured store without saving them.
    pub fn reload_config(&mut self) -> SettingsResultObject {
        let result = self.host.reload_config();
        self.settings_result(result)
    }

    /// Returns AI settings without exposing the stored API key.
    pub fn ai_preferences(&self) -> AiPreferencesObject {
        self.host.ai_preferences().into()
    }

    /// Save only the candidate supplement limit, without submitting AI form edits.
    pub fn set_candidate_slots(&mut self, slots: u32) -> AiSettingsResultObject {
        ai_bridge::set_candidate_slots(&mut self.host, slots)
    }

    /// Resolve the destination with the same parser used by WinHTTP.
    pub fn cloud_check_target(&self, endpoint: String, models: bool) -> String {
        use lingxi_windows::ai::{cloud_completion_endpoint, cloud_models_endpoint};
        if models { cloud_models_endpoint(&endpoint) } else { cloud_completion_endpoint(&endpoint) }
            .unwrap_or_default()
    }
    /// Checks the explicitly requested provider endpoint without saving the draft.
    pub async fn check_cloud(this: Instance<Self>, input: ai_bridge::CloudCheckInput) -> ai_bridge::CloudCheckResult {
        ai_bridge::check_cloud(this, input).await
    }
    /// Cancels the outstanding endpoint check and retires its result.
    pub fn cancel_cloud_check(&mut self) {
        ai_bridge::cancel_check(self);
    }

    /// Saves AI settings through the native config store; the API key is write-only.
    pub fn configure_ai(&mut self, update: AiSettingsUpdateObject) -> AiSettingsResultObject {
        let provider = match update.provider.as_str() {
            "local" => ProviderPreference::Local,
            "cloud" => ProviderPreference::Cloud,
            _ => return ai_settings_failure(&self.host, "AI 设置无效"),
        };
        let cloud_key = match update.cloud_key_action.as_str() {
            "keep" => SecretUpdate::Keep,
            "replace" => SecretUpdate::Replace(update.cloud_key),
            "clear" => SecretUpdate::Clear,
            _ => return ai_settings_failure(&self.host, "API key 操作无效"),
        };
        if !(1..=2).contains(&update.replacement_slots) {
            return ai_settings_failure(&self.host, "AI 补充候选数无效");
        }
        let response_speed = match update.response_speed.as_str() {
            "fast" => AiResponseSpeed::Fast,
            "balanced" => AiResponseSpeed::Balanced,
            "deep" => AiResponseSpeed::Deep,
            _ => return ai_settings_failure(&self.host, "AI 响应速度无效"),
        };
        let current = self.host.ai_preferences();
        let native_update = AiSettingsUpdate {
            master_enabled: update.master_enabled,
            l2_enabled: update.l2_enabled,
            l3_auto_consent: update.l3_auto_consent,
            provider,
            replacement_slots: current.replacement_slots,
            local_endpoint: update.local_endpoint,
            local_model: update.local_model,
            cloud_endpoint: update.cloud_endpoint,
            cloud_model: update.cloud_model,
            response_speed,
            cloud_consent: current.cloud_consent,
            cloud_key,
        };
        match self.host.configure_ai(native_update) {
            Ok(preferences) => AiSettingsResultObject {
                preferences: preferences.into(),
                saved: true,
                error: String::new(),
            },
            Err(error) => ai_settings_failure(&self.host, &error),
        }
    }

    /// Grants only the saved endpoint and exact purpose, separately from key saving.
    pub fn set_cloud_consent(&mut self, scope: String, granted: bool, target: String) -> AiSettingsResultObject {
        ai_bridge::consent(&mut self.host, &scope, granted, &target)
    }
    /// Read-only service and native output preview projection.
    pub fn ai_state(&mut self) -> ai_bridge::AiStateObject {
        self.ai.snapshot(&self.host)
    }
    /// No host borrow or FFI handle crosses the await/worker boundary.
    pub async fn advance_ai(this: Instance<Self>) -> ai_bridge::AiStateObject {
        ai_bridge::advance(this, None).await
    }
    /// Resolve the native action synchronously before the UI presents feedback.
    pub fn begin_manual_l2(&mut self, generation: u64) -> Option<u32> {
        self.revalidate_workbench_target();
        self.ai.begin_manual_l2(&mut self.host, generation)
    }
    /// Only a fresh dispatch needs to start and await the shared provider path.
    pub async fn manual_l2(this: Instance<Self>, generation: u64, request: String) -> ai_bridge::AiStateObject {
        ai_bridge::advance(this, Some((generation, &request))).await
    }
    /// Reports the real candidate layout count, not a provider trust decision.
    pub fn set_ai_first_row(&mut self, generation: u64, count: u32) {
        let _ = self.host.set_l2_first_row_count(generation, count);
    }
    /// Confirm the published primary recommendation at its bound display position.
    pub fn select_promoted(&mut self, token: String, generation: u64) -> DesktopSnapshotObject {
        self.revalidate_workbench_target();
        self.host.select_promoted_candidate(&token, generation).into()
    }

    /// Selects the current native L2 token once, never a client L1 index.
    pub fn select_ai(&mut self, token: String, generation: u64) -> DesktopSnapshotObject {
        self.revalidate_workbench_target();
        if let Some(token) = ai_bridge::current_token(&self.host, &token) {
            let _ = self.host.select_l2_candidate(token, generation);
        }
        self.host.snapshot().into()
    }
    /// Explicit Polish intent produces preview only.
    pub async fn start_rewrite(this: Instance<Self>) -> ai_bridge::AiStateObject {
        ai_bridge::rewrite(this).await
    }
    /// Applies only a current native proposal following explicit user confirmation.
    pub fn confirm_rewrite(&mut self, field: String, request: String) -> ai_bridge::AiStateObject {
        self.revalidate_workbench_target();
        ai_bridge::confirm(self, &field, &request);
        self.ai.snapshot(&self.host)
    }
    /// Nonblocking cancellation of a pending request or native preview.
    pub fn cancel_rewrite(&mut self) -> ai_bridge::AiStateObject {
        ai_bridge::cancel(self);
        self.ai.snapshot(&self.host)
    }

    /// Opens a fixed system permission page; never requests microphone access.
    pub fn open_microphone_settings(&self) -> PreferencesLocationResult {
        let result = platform::open_microphone_settings();
        PreferencesLocationResult {
            opened: result.is_ok(),
            error: result.err().unwrap_or_default(),
        }
    }

    /// Independent native voice projection; it never modifies L1 or AI.
    pub fn voice_state(&mut self) -> voice_bridge::VoiceStateObject {
        if self.voice.has_session() && !window_input::verified_workbench_target(None) {
            return self.voice.without_foreground(&mut self.host);
        }
        self.voice.snapshot(&mut self.host)
    }
    /// Explicit user action, never started by navigation or rendering.
    pub fn start_voice(&mut self) -> voice_bridge::VoiceStateObject {
        if !window_input::verified_workbench_target(None) {
            return self.voice.without_foreground(&mut self.host);
        }
        self.voice.start(&mut self.host)
    }
    /// Stops capture and waits for its final native event.
    pub fn finish_voice(&mut self, session: String) -> voice_bridge::VoiceStateObject {
        if !window_input::verified_workbench_target(None) {
            return self.voice.without_foreground(&mut self.host);
        }
        self.voice.finish(&mut self.host, &session)
    }
    /// Cancels only the matching native voice session.
    pub fn cancel_voice(&mut self, session: String) -> voice_bridge::VoiceStateObject {
        self.voice.cancel(&mut self.host, &session)
    }
    /// Releases capture and wakes the pending wait on view teardown.
    pub fn close_voice(&mut self) -> voice_bridge::VoiceStateObject {
        self.voice.close(&mut self.host)
    }
    /// Awaits one native generation change without borrowing the host.
    pub async fn next_voice_event(
        this: Instance<Self>,
        session: String,
        generation: String,
    ) -> voice_bridge::VoiceStateObject {
        voice_bridge::next_event(this, session, generation).await
    }
    /// JS supplies an opaque ticket only, never a transcript.
    pub fn confirm_voice(&mut self, ticket: String) -> voice_bridge::VoiceStateObject {
        if !window_input::verified_workbench_target(None) {
            return self.voice.without_foreground(&mut self.host);
        }
        self.voice.confirm(&mut self.host, &ticket)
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

    /// Returns the current typed dictionary library snapshot.
    pub fn dictionary_library(&mut self) -> DictionaryLibrarySnapshotObject {
        self.host.dictionary_library().into()
    }

    /// Imports one dictionary selected by the native path dialog.
    pub fn import_dictionary(
        &mut self,
        role: DictionaryRoleObject,
        source: String,
    ) -> DictionaryOperationResultObject {
        self.host
            .import_dictionary(role.into(), Path::new(&source))
            .into()
    }

    /// Imports one auxiliary table using the selected parser rule.
    pub fn import_auxiliary_dictionary(&mut self, source: String, options: AuxiliaryImportOptionsObject) -> DictionaryOperationResultObject {
        use lingxi_windows::{AuxiliaryImportOptions, AuxiliaryRule};
        let rule = match options.rule {
            AuxiliaryRuleObject::None => AuxiliaryRule::None,
            AuxiliaryRuleObject::FirstLast => AuxiliaryRule::FirstLast,
            AuxiliaryRuleObject::Stroke => AuxiliaryRule::Stroke,
        };
        self.host
            .import_auxiliary_dictionary(Path::new(&source), AuxiliaryImportOptions { rule })
            .into()
    }

    /// Selects one verified auxiliary table, or clears the selection when the id is empty.
    pub fn select_auxiliary_dictionary(&mut self, id: String) -> DictionaryOperationResultObject {
        self.host.select_auxiliary_dictionary((!id.is_empty()).then_some(id.as_str())).into()
    }

    /// Removes a user-imported auxiliary table from the managed catalog.
    pub fn remove_auxiliary_dictionary(&mut self, id: String) -> DictionaryOperationResultObject {
        self.host.remove_auxiliary_dictionary(&id).into()
    }

    /// Requests a new effective base dictionary by stable library id.
    pub fn select_base_dictionary(&mut self, id: String) -> DictionaryOperationResultObject {
        self.host.select_base_dictionary(&id).into()
    }

    /// Enables or disables an extension by stable library id.
    pub fn set_extension_enabled(
        &mut self,
        id: String,
        enabled: bool,
    ) -> DictionaryOperationResultObject {
        self.host.set_extension_enabled(&id, enabled).into()
    }

    /// Exports a dictionary after the UI explicitly confirms overwrite when needed.
    pub fn export_dictionary(
        &mut self,
        id: String,
        destination: String,
        overwrite_confirmed: bool,
    ) -> DictionaryOperationResultObject {
        self.host
            .export_dictionary(&id, Path::new(&destination), overwrite_confirmed)
            .into()
    }

    /// Returns only aggregate history counts, never the text of past commits.
    pub fn workbench_statistics(&mut self) -> Option<WorkbenchStatisticsObject> {
        let summary = self.host.detailed_statistics()?;
        let usage = |hanzi, chinese_words, english_words, commits| UsageCountsObject {
            hanzi, chinese_words, english_words, commits,
        };
        let today = summary.usage.today;
        let recent = summary.usage.recent_7_days;
        let total = summary.usage.total;
        let vocabulary = summary.vocabulary;
        let levels = if summary.levels_available != 0 {
            vocabulary.levels.into_iter().map(|item| VocabularyLevelObject {
                level: String::from_utf8_lossy(&item.level).into_owned(),
                total: item.total,
                seen: item.seen,
                familiar: item.familiar,
                committed: item.committed,
            }).collect()
        } else {
            Vec::new()
        };
        let footprint = self.host.statistics_data_footprint().ok();
        Some(WorkbenchStatisticsObject {
            today: usage(today.hanzi, today.chinese_words, today.english_words, today.commits),
            recent7_days: usage(recent.hanzi, recent.chinese_words, recent.english_words, recent.commits),
            total: usage(total.hanzi, total.chinese_words, total.english_words, total.commits),
            active_days: summary.usage.active_days,
            first_day: summary.usage.first_day,
            seen: vocabulary.seen,
            familiar: vocabulary.familiar,
            committed: vocabulary.committed,
            used: vocabulary.used,
            new_this_week: vocabulary.new_this_week,
            levels,
            data_directory: self.host.statistics_data_directory().map(|path| path.display().to_string()),
            data_files: footprint.map(|(files, _)| files),
            data_bytes: footprint.map(|(_, bytes)| bytes),
        })
    }

    /// Returns the size and record count of Workbench history without reading its text into UI.
    pub fn workbench_history_status(&mut self) -> WorkbenchHistoryResultObject {
        match self.host.workbench_history_status() {
            Ok(status) => WorkbenchHistoryResultObject {
                record_count: status.record_count, byte_count: status.byte_count, error: String::new(),
            },
            Err(error) => WorkbenchHistoryResultObject { record_count: 0, byte_count: 0, error },
        }
    }

    /// Removes the local Workbench history independently of learning data.
    /// Clears the local Workbench history without modifying learning or usage statistics.
    pub fn clear_workbench_history(&mut self) -> WorkbenchHistoryResultObject {
        match self.host.clear_workbench_history() {
            Ok(()) => self.workbench_history_status(),
            Err(error) => WorkbenchHistoryResultObject { record_count: 0, byte_count: 0, error },
        }
    }

    /// Returns typed learning statistics and the current desktop snapshot.
    pub fn learning_statistics(&mut self) -> LearningOperationResultObject {
        self.host.learning_statistics().into()
    }

    /// Clears learning statistics through the serial host owner context.
    pub fn clear_learning_statistics(&mut self) -> LearningOperationResultObject {
        self.host.clear_learning_statistics().into()
    }

    /// Clears personal expressions through the serial host owner context.
    pub fn clear_personal_expressions(&mut self) -> LearningOperationResultObject {
        self.host.clear_personal_expressions().into()
    }

    /// Returns the native-owned output document projection.
    pub fn output_snapshot(&mut self) -> OutputSnapshotObject {
        self.host.output_snapshot().into()
    }

    /// Returns fail-closed proof and native readback status for the current output.
    pub fn output_proof(&mut self) -> OutputProofStatusObject {
        output_proof_status(&self.host)
    }

    /// Clears the native-owned output document.
    pub fn clear_output(&mut self) -> OutputSnapshotObject {
        self.host.clear_output().into()
    }

    /// Undoes the latest native-owned output append when its revision is current.
    pub fn undo_output(&mut self, expected_revision: u64) -> bool {
        self.host.undo_output(expected_revision)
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
            paging_keys: config.paging_keys.map(PagingKeys::from).unwrap_or_default(),
            spacing_han_latin: config.spacing_han_latin.unwrap_or(false),
            spacing_han_digit: config.spacing_han_digit.unwrap_or(false),
            date_time_candidates_enabled: config.date_time_candidates_enabled.unwrap_or(true),
            v_shortcuts_enabled: config.v_shortcuts_enabled.unwrap_or(true),
            selection_threshold: config.selection_threshold,
            learning_paused: config.learning_paused,
            privacy_mode: config.privacy_mode.unwrap_or(false),
            workbench_disable_ai: config.workbench_disable_ai.unwrap_or(false),
            workbench_disable_learning: config.workbench_disable_learning.unwrap_or(false),
            workbench_disable_history: config.workbench_disable_history.unwrap_or(false),
            workbench_history: config.workbench_history.map_or_else(Default::default, |history| lingxi_windows::WorkbenchHistorySettings {
                enabled: history.enabled,
                ttl_days: u16::try_from(history.ttl_days).unwrap_or(0),
                max_records: u16::try_from(history.max_records).unwrap_or(0),
                max_mib: u8::try_from(history.max_mib).unwrap_or(0),
            }),
            voice: config.voice.map_or_else(Default::default, |voice| lingxi_windows::VoicePreferences {
                enabled: voice.enabled,
                overlay_dismiss_ms: voice.overlay_dismiss_ms,
                windows_preview_key: voice.windows_preview_key.unwrap_or_else(|| "F8".into()),
                extra: Default::default(),
            }),
            auxiliary: config.auxiliary.map_or_else(Default::default, |auxiliary| lingxi_windows::AuxiliarySettings {
                enabled: auxiliary.enabled,
                trigger: auxiliary.trigger,
                show_annotations: auxiliary.show_annotations,
                keep_empty: auxiliary.keep_empty,
                ..Default::default()
            }),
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
            paging_keys: Some(config.paging_keys.into()),
            spacing_han_latin: Some(config.spacing_han_latin),
            spacing_han_digit: Some(config.spacing_han_digit),
            date_time_candidates_enabled: Some(config.date_time_candidates_enabled),
            v_shortcuts_enabled: Some(config.v_shortcuts_enabled),
            selection_threshold: config.selection_threshold,
            learning_paused: config.learning_paused,
            privacy_mode: Some(config.privacy_mode),
            workbench_disable_ai: Some(config.workbench_disable_ai),
            workbench_disable_learning: Some(config.workbench_disable_learning),
            workbench_disable_history: Some(config.workbench_disable_history),
            workbench_history: Some(WorkbenchHistorySettingsObject {
                enabled: config.workbench_history.enabled,
                ttl_days: u32::from(config.workbench_history.ttl_days),
                max_records: u32::from(config.workbench_history.max_records),
                max_mib: u32::from(config.workbench_history.max_mib),
            }),
            voice: Some(VoicePreferencesObject {
                enabled: config.voice.enabled,
                overlay_dismiss_ms: config.voice.overlay_dismiss_ms,
                windows_preview_key: Some(config.voice.windows_preview_key),
            }),
            auxiliary: Some(AuxiliarySettingsObject {
                enabled: config.auxiliary.enabled,
                trigger: config.auxiliary.trigger,
                show_annotations: config.auxiliary.show_annotations,
                keep_empty: config.auxiliary.keep_empty,
            }),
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
            if enabled {
                mask | (1 << bit)
            } else {
                mask
            }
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
                    auxiliary_annotation: candidate.auxiliary_annotation,
                    key_span: candidate.key_span,
                    kind: candidate.kind,
                    source: candidate.source,
                    flags: candidate.flags,
                })
                .collect(),
            live_page_size: u32::from(snapshot.live_page_size),
            window_start: snapshot.window_start,
            highlight: snapshot.highlight,
            has_more: snapshot.has_more,
            utility_toolbar: snapshot.utility_toolbar.map(|toolbar| UtilityToolbarObject {
                kind: toolbar.kind,
                query: toolbar.query,
                items: toolbar.items.into_iter().map(|item| UtilityToolItemObject {
                    token: item.token,
                    label: item.label,
                    text: item.text,
                }).collect(),
                has_more: toolbar.has_more,
                notice: toolbar.notice,
            }),
            auxiliary_code: snapshot.auxiliary_code,
            auxiliary_active: snapshot.auxiliary_active,
            auxiliary_available: snapshot.auxiliary_available,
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
            offline_publication: OfflinePublicationStatus::Unavailable,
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
        .register::<library_dialog::LibraryDialog>()
        .register::<window_input::OwnedWindowInput>();
}
