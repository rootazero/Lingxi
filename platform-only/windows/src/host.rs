#![forbid(unsafe_code)]

use crate::ai::{
    AdmissionIdentity, AdmissionPermit, AdmissionRequest, AiPreferences, AiPreferencesView,
    AiRequestCancellation, AiSettingsUpdate, DenialReason, L3AutomaticAdmissionRequest,
    L3AutomaticDenialReason, PrivacyFact, CLOUD_L3_AUTO_SCOPE,
};
use crate::config::{ConfigError, ConfigStore};
use crate::dictionary_library::{
    DictionaryCatalog, DictionaryEntry, DictionaryLibrary, DictionaryLibraryError,
    DictionaryLibrarySnapshot, DictionaryRole, AUXILIARY_REIMPORT_WAITS,
};
use crate::ffi_host::{FfiHost, HostEvent, DELETE_INPUT_KIND, KEY_INPUT_KIND};
use crate::input::{InputMode, InputPhase, InputState, PunctuationState, WindowInput};
use crate::output::{OutputDocument, OutputProof};
use crate::resources::{ResourcePaths, AUXILIARY_DAMAGED, RELEASED_EXTENSION_PREFIX};
use crate::offline_settings::OfflinePublication;
use crate::types::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSettings, DesktopSnapshot,
    DictionaryOperationResult, LearningOperationResult, OutputSnapshot, OutputSource,
    SettingsResult, SupplementalSources,
};
use ai::l3_contract::{CorrectionKind, L3ProviderRequest, L3ProviderScope};
use ffi::{LX_SELECTION_INTENT_EXPLICIT, LX_SELECTION_INTENT_PASSIVE};
use format::ai_contract::digest as contract_digest;
use format::constants::AI_CONTRACT_SCHEMA;
use std::collections::BTreeMap;
use std::error::Error;
use std::fmt;
use std::path::{Path, PathBuf};
use std::time::{Instant, SystemTime, UNIX_EPOCH};
use crate::workbench_history::{WorkbenchHistory, WorkbenchHistoryStatus};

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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct L3AutomaticAdmissionPermit {
    proof: OutputProof,
    config_revision: u64,
    host_epoch: u64,
    output_epoch: u64,
    deadline: Instant,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum L3ProviderRequestError {
    AdmissionClosed,
    Expired,
    StaleIdentity,
    NoEligibleProof,
    ReadbackMismatch,
    InvalidProofSource,
    InvalidContract,
}

impl L3AutomaticAdmissionPermit {
    pub fn proof(&self) -> &OutputProof {
        &self.proof
    }

    pub fn identity(&self) -> (u64, u64, u64) {
        (self.config_revision, self.host_epoch, self.output_epoch)
    }
}

#[derive(Clone, Copy)]
struct PendingSources {
    english: bool,
    emoji: bool,
    save: bool,
}

struct ModifierPress {
    combined: bool,
    repeated: bool,
}

fn store_ai_preferences(store: &ConfigStore) -> (AiPreferences, Option<String>) {
    match store.load_ai() {
        Ok(preferences) => (preferences, None),
        Err(ConfigError::Json(_)) => (
            AiPreferences::default(),
            Some("AI configuration is invalid".to_owned()),
        ),
        Err(_) => (
            AiPreferences::default(),
            Some("AI configuration could not be loaded".to_owned()),
        ),
    }
}

pub struct WindowsHost {
    paths: Option<HostPaths>,
    sources: SupplementalSources,
    pending_sources: Option<PendingSources>,
    dictionary_library: Option<DictionaryLibrary>,
    active_base_id: String,
    active_extension_ids: Vec<String>,
    pending_catalog: Option<(String, Vec<String>)>,
    pending_adoption_failed: bool,
    // The FFI page-size setter clears the current highlight. Keep the live size until idle.
    deferred_live_page_size: Option<u8>,
    engine_epoch: u64,
    library_write_disabled: bool,
    library_save_pending: bool,
    engine: Option<FfiHost>,
    config_store: Option<ConfigStore>,
    offline_publication: Option<OfflinePublication>,
    offline_dirty: bool,
    config: DesktopConfig,
    ai_preferences: AiPreferences,
    ai_config_revision: u64,
    ai_output_epoch: u64,
    ai_admission_open: bool,
    // Transient input and engine changes cannot recover a failed cloud settings save.
    ai_cloud_save_failed: bool,
    // Local-only providers can keep admitting input while cloud settings checks are paused.
    cloud_check_paused: bool,
    ai_cancellations: Vec<(u64, Box<dyn AiRequestCancellation>, bool)>,
    next_ai_request_id: u64,
    #[cfg(windows)]
    local_provider: crate::provider::LocalProviderState,
    #[cfg(windows)]
    voice: Option<crate::voice::VoiceOwner>,
    learning_enabled: bool,
    learning_write_disabled: bool,
    frame: DesktopSnapshot,
    pending_commit: String,
    output: OutputDocument,
    history: Option<WorkbenchHistory>,
    require_verified_workbench: bool,
    verified_workbench_event: bool,
    candidate_view_epoch: u64,
    expanded_generation: Option<u64>,
    navigated_generation: Option<u64>,
    workbench_target_verified: bool,
    composition_verified: bool,
    history_composition_verified: bool,
    partial_output_trusted: bool,
    partial_expression_admitted: bool,
    selection_navigated: bool,
    /// The engine rejected the selected auxiliary table that the library accepted.
    auxiliary_load_failed: bool,
    error: Option<String>,
    error_status: &'static str,
    input_mode: InputMode,
    modifier_presses: BTreeMap<String, ModifierPress>,
    punctuation: PunctuationState,
    last_candidate_repeat: Option<String>,
}

/// Shown on the dictionary page until the first release is loaded.
const LIBRARY_UNAVAILABLE: &str = "词库尚未就绪";

/// Loads the selected table. A table that cannot be used leaves the engine without one; the
/// flag reports a table that passed the library checks and that the engine then rejected.
fn load_selected_auxiliary(
    engine: &mut FfiHost,
    library: &DictionaryLibrary,
) -> (Option<DesktopSnapshot>, bool) {
    let Ok(Some(path)) = library.selected_auxiliary_path() else {
        return (None, false);
    };
    match engine.load_auxiliary(Some(&path), library.selected_auxiliary_rule()) {
        Ok(snapshot) => (Some(snapshot), false),
        Err(error) => {
            eprintln!("Auxiliary table disabled: {error}");
            (None, true)
        }
    }
}

fn history_time() -> Result<u64, String> {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|time| time.as_secs())
        .map_err(|_| "系统时间不可用".to_owned())
}

impl WindowsHost {
    pub fn dictionary_is_idle(&self) -> bool {
        self.frame.raw_input.is_empty() && self.pending_commit.is_empty()
    }

    pub fn replacement_for_dictionary(
        &mut self,
        release: &crate::distribution::InstalledRelease,
    ) -> Result<Self, HostError> {
        if !self.dictionary_is_idle() {
            return Err(host_error(
                "Dictionary activation waits for idle input".to_owned(),
            ));
        }
        let store = self
            .config_store
            .clone()
            .ok_or_else(|| host_error("Missing configuration store".to_owned()))?;
        self.persist()?;
        self.engine_epoch
            .checked_add(1)
            .ok_or_else(|| host_error("engine epoch exhausted".to_owned()))?;
        lingxi_dictionaries::validation::validate_dictionary_release(release).map_err(host_error)?;
        let resources = ResourcePaths::from_installed(release).map_err(host_error)?;
        let mut replacement = Self::create(
            self.config.clone(),
            HostPaths {
                resources,
                learning_dir: store.learning_dir(),
                config: store,
            },
        );
        // A prepared engine must not persist if activation fails or it is discarded.
        if let Some(engine) = replacement.engine.as_mut() {
            engine.set_learning_write_disabled(true);
            engine
                .configure_l2(
                    self.ai_config_revision,
                    self.ai_preferences.master_enabled && self.ai_preferences.l2_enabled,
                    &self.ai_preferences,
                )
                .map_err(host_error)?;
        }
        if let Some(message) = replacement.error.as_ref() {
            return Err(host_error(message.clone()));
        }
        Ok(replacement)
    }

    pub(crate) fn adopt_dictionary_replacement(&mut self, mut replacement: Self) {
        // Preparation checked idle state and epoch capacity while the caller held the host lock.
        let recovering_resource_error =
            self.engine.is_none() && self.error_status == "resourceError";
        self.error = None;
        self.error_status = "ready";
        self.invalidate_output_context();
        if let Some(mut old) = self.engine.take() {
            old.set_learning_write_disabled(true);
        }
        self.engine = replacement.engine.take();
        self.paths = replacement.paths.take();
        self.dictionary_library = replacement.dictionary_library.take();
        self.active_base_id = std::mem::take(&mut replacement.active_base_id);
        self.active_extension_ids = std::mem::take(&mut replacement.active_extension_ids);
        self.sources = replacement.sources.clone();
        self.frame = replacement.frame.clone();
        self.auxiliary_load_failed = replacement.auxiliary_load_failed;
        if recovering_resource_error {
            self.library_write_disabled = replacement.library_write_disabled;
            self.library_save_pending = replacement.library_save_pending;
            self.learning_write_disabled = replacement.learning_write_disabled;
        }
        self.engine_epoch += 1;
        self.set_learning_write_gate();
        if self.offline_publication.is_some() {
            self.refresh_offline_publication();
        }
    }

    pub fn create(mut config: DesktopConfig, paths: HostPaths) -> Self {
        config
            .extra
            .retain(|key, _| !AiPreferences::is_owned_key(key));
        let sources = FfiHost::supplemental_sources(&config, &paths.resources);
        config.english_candidates_enabled = sources.english.enabled;
        config.emoji_candidates_enabled = sources.emoji.enabled;
        let learning_enabled = config.workbench_learning_enabled();
        let opened_library = DictionaryLibrary::open(&paths.config, paths.resources.clone());
        let (library, catalog, active_base_id, active_extension_ids, startup_error) =
            match opened_library {
                Ok(library) => {
                    let state = library.snapshot();
                    let prepared = library
                        .prepare_selection(&state.effective_base_id, &state.enabled_extension_ids)
                        .map_err(|error| error.to_string());
                    match prepared {
                        Ok(catalog) => (
                            Some(library),
                            catalog,
                            state.effective_base_id,
                            state.enabled_extension_ids,
                            state.library_error,
                        ),
                        Err(error) => (
                            Some(library),
                            DictionaryCatalog {
                                base: paths.resources.base.clone(),
                                extensions: vec![paths.resources.domain.clone()],
                            },
                            "bundled-base".to_owned(),
                            vec!["bundled-domain".to_owned()],
                            Some(error),
                        ),
                    }
                }
                Err(error) => (
                    None,
                    DictionaryCatalog {
                        base: paths.resources.base.clone(),
                        extensions: vec![paths.resources.domain.clone()],
                    },
                    "bundled-base".to_owned(),
                    vec!["bundled-domain".to_owned()],
                    Some(error.to_string()),
                ),
            };
        let mut opened =
            FfiHost::create_with_catalog(&config, &paths.resources, &paths.learning_dir, &catalog);
        let mut auxiliary_load_failed = false;
        if let (Ok((engine, frame)), Some(library)) = (&mut opened, &library) {
            let (updated, failed) = load_selected_auxiliary(engine, library);
            if let Some(updated) = updated {
                *frame = updated;
            }
            auxiliary_load_failed = failed;
        }
        let (ai_preferences, ai_error) = store_ai_preferences(&paths.config);
        let library_startup_error = startup_error;
        let startup_error = ai_error.clone().or(library_startup_error.clone());
        let startup_error_status = if ai_error.is_some() {
            "aiConfigError"
        } else {
            "libraryError"
        };
        let mut host = match opened {
            Ok((mut engine, frame)) => {
                let library_write_disabled = library_startup_error.is_some();
                engine.set_learning_write_disabled(library_write_disabled);
                Self {
                    paths: Some(paths.clone()),
                    sources,
                    pending_sources: None,
                    dictionary_library: library,
                    active_base_id,
                    active_extension_ids,
                    pending_catalog: None,
                    pending_adoption_failed: false,
                    deferred_live_page_size: None,
                    engine_epoch: 0,
                    library_write_disabled,
                    library_save_pending: false,
                    offline_publication: None,
                    offline_dirty: false,
                    engine: Some(engine),
                    config_store: Some(paths.config.clone()),
                    ai_preferences,
                    ai_config_revision: 0,
                    ai_output_epoch: 0,
                    ai_admission_open: false,
                    ai_cloud_save_failed: false,
                    cloud_check_paused: false,
                    ai_cancellations: Vec::new(),
                    next_ai_request_id: 0,
                    #[cfg(windows)]
                    local_provider: crate::provider::LocalProviderState::default(),
                    #[cfg(windows)]
                    voice: None,
                    config,
                    learning_enabled,
                    learning_write_disabled: false,
                    frame,
                    pending_commit: String::new(),
                    output: OutputDocument::default(),
                    history: Some(WorkbenchHistory::new(paths.config.directory())),
                    require_verified_workbench: false,
                    verified_workbench_event: false,
                    candidate_view_epoch: 0,
                    expanded_generation: None,
                    navigated_generation: None,
                    workbench_target_verified: false,
                    composition_verified: false,
                    history_composition_verified: false,
                    partial_output_trusted: true,
                    partial_expression_admitted: true,
                    selection_navigated: false,
                    auxiliary_load_failed,
                    error: startup_error,
                    error_status: startup_error_status,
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
                dictionary_library: library,
                active_base_id,
                active_extension_ids,
                pending_catalog: None,
                pending_adoption_failed: false,
                deferred_live_page_size: None,
                engine_epoch: 0,
                library_write_disabled: library_startup_error.is_some(),
                library_save_pending: false,
                offline_publication: None,
                offline_dirty: false,
                engine: None,
                config_store: Some(paths.config.clone()),
                ai_preferences,
                ai_config_revision: 0,
                ai_output_epoch: 0,
                ai_admission_open: false,
                ai_cloud_save_failed: false,
                cloud_check_paused: false,
                ai_cancellations: Vec::new(),
                next_ai_request_id: 0,
                #[cfg(windows)]
                local_provider: crate::provider::LocalProviderState::default(),
                #[cfg(windows)]
                voice: None,
                config,
                learning_enabled,
                learning_write_disabled: false,
                frame: DesktopSnapshot::default(),
                pending_commit: String::new(),
                output: OutputDocument::default(),
                history: Some(WorkbenchHistory::new(paths.config.directory())),
                require_verified_workbench: false,
                verified_workbench_event: false,
                candidate_view_epoch: 0,
                expanded_generation: None,
                navigated_generation: None,
                workbench_target_verified: false,
                composition_verified: false,
                history_composition_verified: false,
                partial_output_trusted: true,
                partial_expression_admitted: true,
                selection_navigated: false,
                auxiliary_load_failed: false,
                error: startup_error.clone().or(Some(error.message)),
                error_status: if ai_error.is_some() {
                    startup_error_status
                } else {
                    error.status
                },
                input_mode: InputMode::Chinese,
                modifier_presses: BTreeMap::new(),
                punctuation: PunctuationState::default(),
                last_candidate_repeat: None,
            },
        };
        host.ai_config_revision = 1;
        host.ai_admission_open =
            host.ai_preferences.master_enabled && host.ai_preferences.l2_enabled;
        if let Some(engine) = host.engine.as_mut() {
            let enabled = host.ai_preferences.master_enabled && host.ai_preferences.l2_enabled;
            if let Err(error) =
                engine.configure_l2(host.ai_config_revision, enabled, &host.ai_preferences)
            {
                host.ai_admission_open = false;
                host.error = Some(error);
                host.error_status = "aiError";
            }
        }
        host
    }

    pub fn failed(
        mut config: DesktopConfig,
        config_store: Option<ConfigStore>,
        status: &'static str,
        message: String,
    ) -> Self {
        config
            .extra
            .retain(|key, _| !AiPreferences::is_owned_key(key));
        let (ai_preferences, ai_error) = config_store
            .as_ref()
            .map(store_ai_preferences)
            .unwrap_or_else(|| (AiPreferences::default(), None));
        let error_status = if ai_error.is_some() {
            "aiConfigError"
        } else {
            status
        };
        let error = ai_error.or(Some(message));
        Self {
            paths: None,
            sources: SupplementalSources::default(),
            pending_sources: None,
            dictionary_library: None,
            active_base_id: "bundled-base".to_owned(),
            active_extension_ids: vec!["bundled-domain".to_owned()],
            pending_catalog: None,
            pending_adoption_failed: false,
            deferred_live_page_size: None,
            engine_epoch: 0,
            library_write_disabled: true,
            library_save_pending: false,
            offline_publication: None,
            offline_dirty: false,
            engine: None,
            config_store: config_store.clone(),
            ai_preferences,
            ai_config_revision: 0,
            ai_output_epoch: 0,
            ai_admission_open: false,
            ai_cloud_save_failed: false,
            cloud_check_paused: false,
            ai_cancellations: Vec::new(),
            next_ai_request_id: 0,
            #[cfg(windows)]
            local_provider: crate::provider::LocalProviderState::default(),
            #[cfg(windows)]
            voice: None,
            learning_enabled: config.workbench_learning_enabled(),
            learning_write_disabled: true,
            config,
            frame: DesktopSnapshot::default(),
            pending_commit: String::new(),
            output: OutputDocument::default(),
            history: config_store.map(|store| WorkbenchHistory::new(store.directory())),
            require_verified_workbench: false,
            verified_workbench_event: false,
            candidate_view_epoch: 0,
            expanded_generation: None,
            navigated_generation: None,
            workbench_target_verified: false,
            composition_verified: false,
            history_composition_verified: false,
            partial_output_trusted: true,
            partial_expression_admitted: true,
            selection_navigated: false,
            auxiliary_load_failed: false,
            error,
            error_status,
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

    pub(crate) fn require_verified_workbench(mut self) -> Self {
        self.require_verified_workbench = true;
        self
    }

    pub(crate) fn publish_offline_on_start(mut self) -> Self {
        self.offline_publication = Some(OfflinePublication::Unavailable);
        if self.paths.is_some() {
            self.refresh_offline_publication();
        }
        self
    }

    pub fn offline_publication(&self) -> OfflinePublication {
        self.offline_publication.clone().unwrap_or(OfflinePublication::Unavailable)
    }

    pub fn refresh_offline_publication(&mut self) -> OfflinePublication {
        if self.offline_publication.is_none() {
            return OfflinePublication::Unavailable;
        }
        let result = self.paths.as_ref()
            .ok_or_else(|| "离线词库不可用".to_owned())
            .and_then(|paths| {
                let root = paths.config.directory();
                let publisher = lingxi_windows_offline_settings::Publisher::lock(&root)
                    .map_err(|error| error.to_string())?;
                crate::offline_settings::reconcile(&publisher, &paths.config, &paths.resources)
            });
        self.offline_dirty = false;
        let publication = result.map_or(OfflinePublication::Failed, OfflinePublication::Published);
        self.offline_publication = Some(publication.clone());
        publication
    }

    /// A live target check can revoke authority, but cannot grant it. Only a
    /// captured input event or an admitted selection can establish provenance.
    pub fn revoke_unverified_workbench_target(&mut self) {
        if self.require_verified_workbench && self.workbench_target_verified {
            self.workbench_target_verified = false;
            self.composition_verified = false;
            self.history_composition_verified = false;
            self.invalidate_output_context();
            if let Some(engine) = self.engine.as_mut() {
                engine.invalidate_l2();
            }
        }
    }

    fn ai_workbench_allowed(&self) -> bool {
        !self.config.privacy_mode && !self.config.workbench_disable_ai
            && (!self.require_verified_workbench || self.workbench_target_verified)
    }

    /// The native platform adapter verifies target identity before entering this path.
    pub fn process_verified_workbench_input(&mut self, input: WindowInput) -> DesktopSnapshot {
        self.verified_workbench_event = true;
        let result = self.process_input(input);
        self.verified_workbench_event = false;
        result
    }

    pub fn process_input(&mut self, input: WindowInput) -> DesktopSnapshot {
        if self.verified_workbench_event && input.phase != InputPhase::FocusLost {
            self.workbench_target_verified = true;
        } else {
            self.revoke_unverified_workbench_target();
        }
        match input.phase {
            InputPhase::FocusLost => {
                self.history_composition_verified = false;
                self.invalidate_output_context();
                #[cfg(windows)]
                self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
                if let Some(engine) = self.engine.as_mut() {
                    #[cfg(windows)]
                    engine.close_utility_toolbar();
                    if let Err(error) = engine.deactivate_l2_input_scope() {
                        self.error = Some(error);
                        self.error_status = "aiError";
                    }
                }
                self.modifier_presses.clear();
                self.punctuation.reset_session();
                self.last_candidate_repeat = None;
                self.snapshot()
            }
            InputPhase::KeyDown => self.process_key_down(input),
            InputPhase::KeyUp => {
                if self.last_candidate_repeat.as_deref() == Some(input.logical_key.as_str()) {
                    self.last_candidate_repeat = None;
                }
                self.process_key_up(input)
            }
            InputPhase::Text => {
                self.invalidate_ai_input_context();
                if input.repeat
                    && self.last_candidate_repeat.as_deref() == Some(input.decoded_text.as_str())
                {
                    return self.snapshot();
                }
                if !input.repeat {
                    self.last_candidate_repeat = None;
                }
                self.mark_combined(&input.logical_key, !input.decoded_text.is_empty());
                #[cfg(windows)]
                if !input.ctrl && !input.alt && !input.meta {
                    if let Some(toolbar) = self.frame.utility_toolbar.as_ref() {
                        if input.decoded_text.is_empty() || input.decoded_text.chars().any(char::is_control) {
                            return self.snapshot();
                        }
                        let mut query = toolbar.query.clone();
                        query.push_str(&input.decoded_text);
                        if query.len() <= 256 {
                            return self.utility_toolbar_action("search", &query);
                        }
                        return self.snapshot();
                    }
                    if !input.alt_gr && input.decoded_text == " " && self.toolbar_shortcut() {
                        self.last_candidate_repeat = Some(input.decoded_text.clone());
                        return self.process_event(HostEvent::Space);
                    }
                }
                #[cfg(windows)]
                if self.input_mode == InputMode::Chinese && !input.alt_gr
                    && !input.meta && !input.ctrl && !input.alt
                {
                    let mut text = input.decoded_text.chars();
                    if let Some(character) = text.next() {
                        if text.next().is_none() && self.calculator_accepts(character) {
                            return self.process_event(HostEvent::Char(character as u8));
                        }
                    }
                }
                if input.meta || (input.ctrl && !input.alt_gr) || (input.alt && !input.alt_gr) {
                    self.snapshot()
                } else if self.input_mode == InputMode::Chinese
                    && matches!(input.decoded_text.as_bytes(), [byte] if self.accepts_composition_punctuation(*byte))
                {
                    // Before paging: the trigger may be a paging key.
                    self.process_decoded_text(&input.decoded_text, input.shift)
                } else if !input.alt_gr && self.ignores_without_match(&input.decoded_text) {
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
                                .is_some_and(u8::is_ascii_digit) =>
                        {
                            if let Some(event) = digit_event(
                                &input.decoded_text,
                                self.frame.window_start,
                                self.frame.candidates.len(),
                            ) {
                                self.last_candidate_repeat = Some(input.decoded_text.clone());
                                self.process_event(event)
                            } else {
                                self.snapshot()
                            }
                        }
                        " " => {
                            self.last_candidate_repeat = Some(input.decoded_text.clone());
                            self.process_event(HostEvent::Space)
                        }
                        value => match self.config.paging_keys.punctuation_delta(value) {
                            Some(delta) => self.process_event(HostEvent::MovePage(delta)),
                            None => self.process_decoded_text(value, input.shift),
                        },
                    }
                } else {
                    self.process_decoded_text(&input.decoded_text, input.shift)
                }
            }
        }
    }

    #[cfg(windows)]
    fn voice_owner(&mut self) -> &mut crate::voice::VoiceOwner {
        self.voice
            .get_or_insert_with(crate::voice::VoiceOwner::default)
    }

    #[cfg(windows)]
    pub fn start_synthetic_voice(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        pcm: crate::voice::SyntheticPcm,
        deadline: Instant,
        now_ms: u64,
    ) -> Result<crate::voice::VoiceSession, crate::voice::VoiceError> {
        if self.engine.is_none() {
            return Err(crate::voice::VoiceError::Native);
        }
        self.voice_owner()
            .start_synthetic(session_id, privacy, pcm, deadline, now_ms)
    }

    #[cfg(windows)]
    pub fn finish_synthetic_voice(&mut self, session: crate::voice::VoiceSession, now_ms: u64) {
        if let Some(owner) = self.voice.as_mut() {
            owner.finish(session, now_ms);
        }
    }
    #[cfg(windows)]
    pub fn start_voice_microphone(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        deadline: Instant,
        now_ms: u64,
    ) -> Result<crate::voice::VoiceSession, crate::voice::VoiceError> {
        if self.engine.is_none() {
            return Err(crate::voice::VoiceError::Native);
        }
        if !self.config.voice.enabled {
            return Err(crate::voice::VoiceError::Disabled);
        }
        if self.config.privacy_mode || privacy != PrivacyFact::KnownNonSensitive {
            return Err(crate::voice::VoiceError::Privacy);
        }
        let dismiss_ms = u64::from(self.config.voice.overlay_dismiss_ms);
        self.voice_owner()
            .start_microphone(session_id, privacy, deadline, now_ms, dismiss_ms)
    }

    #[cfg(windows)]
    pub fn voice_preview(
        &self,
        session: crate::voice::VoiceSession,
    ) -> Option<crate::voice::VoicePreview> {
        self.voice.as_ref()?.preview(session)
    }

    #[cfg(windows)]
    pub fn voice_update(
        &mut self,
        session: crate::voice::VoiceSession,
        now_ms: u64,
    ) -> Option<crate::voice::VoiceUpdate> {
        self.voice.as_mut()?.event_update(session, now_ms)
    }

    #[cfg(windows)]
    pub fn wait_for_voice_event(
        &self,
        session: crate::voice::VoiceSession,
        generation: u64,
    ) -> Result<crate::voice::VoiceEventWait, crate::voice::VoiceError> {
        self.voice
            .as_ref()
            .ok_or(crate::voice::VoiceError::InvalidSession)?
            .wait_for_event_at(session, generation, self.ai_now_ms())
    }

    #[cfg(windows)]
    pub fn confirm_voice(&mut self, ticket: crate::voice::VoiceTicket) -> bool {
        if self.engine.is_none() || !self.config.voice.enabled || self.config.privacy_mode {
            return false;
        }
        let now_ms = self.ai_now_ms();
        let Some(final_text) = self
            .voice
            .as_mut()
            .and_then(|owner| owner.take_final_for_ticket_at(ticket, now_ms))
        else {
            return false;
        };
        self.append_host_output(&final_text.text, OutputSource::Voice, false)
    }

    #[cfg(windows)]
    pub fn poll_synthetic_voice(&mut self, now_ms: u64) -> ::ai::VoiceState {
        self.voice
            .as_mut()
            .map(|owner| owner.poll(now_ms))
            .unwrap_or(::ai::VoiceState::Idle)
    }

    #[cfg(windows)]
    pub fn cancel_synthetic_voice(&mut self, session: crate::voice::VoiceSession, now_ms: u64) {
        if let Some(owner) = self.voice.as_mut() {
            owner.cancel(session, now_ms);
        }
    }

    #[cfg(windows)]
    pub fn take_synthetic_voice_final(
        &mut self,
        session: crate::voice::VoiceSession,
        privacy: PrivacyFact,
    ) -> Option<crate::voice::RecognizedFinal> {
        self.voice
            .as_mut()
            .and_then(|owner| owner.take_final_if_non_sensitive(session, privacy))
    }

    #[cfg(windows)]
    fn invalidate_voice(&mut self, now_ms: u64) {
        if let Some(owner) = self.voice.as_mut() {
            owner.invalidate(now_ms);
        }
    }

    #[cfg(all(windows, test))]
    pub(crate) fn admit_synthetic_voice_for_test(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        now_ms: u64,
    ) -> Result<crate::voice::VoiceSession, crate::voice::VoiceError> {
        if self.engine.is_none() {
            return Err(crate::voice::VoiceError::Native);
        }
        self.voice_owner()
            .admit_for_test(session_id, privacy, now_ms)
    }

    #[cfg(all(windows, test))]
    pub(crate) fn inject_synthetic_voice_final_for_test(
        &mut self,
        session: crate::voice::VoiceSession,
        text: &str,
    ) {
        if let Some(owner) = self.voice.as_mut() {
            owner.inject_recognized_final_for_test(session, text);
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
        self.invalidate_output_context();
        #[cfg(windows)]
        if let Some(engine) = self.engine.as_mut() {
            engine.close_utility_toolbar();
        }
        self.input_mode = mode;
        committed.unwrap_or_else(|| self.snapshot())
    }

    #[cfg(windows)]
    fn toolbar_shortcut(&self) -> bool {
        self.input_mode == InputMode::Chinese
            && self.config.v_shortcuts_enabled
            && self.config.input_scheme == "quanpin"
            && self.frame.raw_input == "v"
            && self.frame.preedit.iter().all(|part| part.kind == ffi::abi::LX_PREEDIT_KIND_RAW)
    }

    #[cfg(windows)]
    fn calculator_accepts(&self, character: char) -> bool {
        if !self.config.v_shortcuts_enabled || self.config.input_scheme != "quanpin" {
            return false;
        }
        let raw = self.frame.raw_input.as_bytes();
        match raw {
            [b'v'] => character.is_ascii_digit() || matches!(character, '(' | '+' | '-' | '.'),
            [b'v', first, ..] if first.is_ascii_digit() || matches!(first, b'(' | b'+' | b'-' | b'.') => {
                character.is_ascii_digit() || "()+-*/%.^".contains(character)
            }
            _ => false,
        }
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
        let lookup = input.logical_key == "Slash" && input.ctrl && !input.shift && !input.alt
            && !input.meta && !input.alt_gr && self.input_mode == InputMode::Chinese
            && !self.frame.preedit.is_empty();
        if !lookup && !matches!(input.logical_key.as_str(), "AltLeft" | "AltRight" | "MetaLeft" | "MetaRight") {
            // Win32 delivers a physical key before its decoded text. Keep published
            // choices until the text arrives, and across ordinary L1 highlight moves.
            let keep_overlay = input.decoded_text.is_empty()
                && matches!(input.logical_key.as_str(), "Unidentified" | "Tab" | "ArrowLeft" | "ArrowRight");
            self.invalidate_ai_input_context_with_overlay(keep_overlay);
        }
        self.mark_combined(&input.logical_key, !input.decoded_text.is_empty());
        if input.meta || (input.ctrl && !input.alt_gr) || (input.alt && !input.alt_gr) {
            return self.snapshot();
        }
        #[cfg(windows)]
        if let Some(toolbar) = self.frame.utility_toolbar.as_ref() {
            return match input.logical_key.as_str() {
                "Escape" => self.utility_toolbar_action("close", ""),
                "Backspace" => {
                    let mut query = toolbar.query.clone();
                    query.pop();
                    self.utility_toolbar_action("search", &query)
                }
                "PageUp" => self.utility_toolbar_action("previous", ""),
                "PageDown" => self.utility_toolbar_action("next", ""),
                "Enter" => match toolbar.items.first().map(|item| item.token.clone()) {
                    Some(token) => self.utility_toolbar_action("select", &token),
                    None => self.snapshot(),
                },
                _ => self.snapshot(),
            };
        }
        if input.alt_gr && !input.decoded_text.is_empty() {
            return self.process_decoded_text(&input.decoded_text, input.shift);
        }
        #[cfg(windows)]
        if self.input_mode == InputMode::Chinese && !input.shift {
            let mut text = input.decoded_text.chars();
            if let Some(character) = text.next() {
                if text.next().is_none() && self.calculator_accepts(character) {
                    return self.process_event(HostEvent::Char(character as u8));
                }
            }
        }
        if self.input_mode == InputMode::Chinese && !input.alt_gr {
            if let [byte] = input.decoded_text.as_bytes() {
                if self.accepts_composition_punctuation(*byte) {
                    return self.process_event(HostEvent::Char(*byte));
                }
            }
        }
        if self.ignores_without_match(&input.decoded_text) {
            return self.snapshot();
        }
        let pages_candidates = !self.frame.candidates.is_empty()
            && self.config.paging_keys.punctuation_delta(&input.logical_key).is_some();
        if let (Some(character), false) = (input.decoded_text.chars().next(), pages_candidates) {
            if !self.leave_auxiliary_segment(character) {
                return self.current_snapshot();
            }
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

            value
                if value.len() == 1
                    && value.as_bytes()[0].is_ascii_digit()
                    && !self.frame.candidates.is_empty() =>
            {
                return match digit_event(value, self.frame.window_start, self.frame.candidates.len()) {
                    Some(event) => self.process_event(event),
                    None => self.snapshot(),
                };
            }
            value if self.input_mode == InputMode::Chinese && !self.frame.candidates.is_empty() => {
                self.config.paging_keys.punctuation_delta(value).map(HostEvent::MovePage)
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
            self.invalidate_ai_input_context();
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

    /// Resolve candidate shortcuts only after the calculator and auxiliary input have first refusal.
    pub fn candidate_text_key(&self, text: &str) -> Option<String> {
        let [byte] = text.as_bytes() else { return None; };
        if self.input_mode != InputMode::Chinese || self.accepts_composition_punctuation(*byte) { return None; }
        #[cfg(windows)]
        if self.calculator_accepts(char::from(*byte)) || (text == " " && self.toolbar_shortcut()) { return None; }
        if byte.is_ascii_digit() { return Some(text.into()); }
        if text == " " { return Some("space".into()); }
        self.config.paging_keys.punctuation_delta(text)
            .map(|delta| if delta < 0 { "pageup".into() } else { "pagedown".into() })
    }

    fn accepts_composition_punctuation(&self, byte: u8) -> bool {
        byte.is_ascii_punctuation() && byte != b'\''
            && (byte == b';' || byte == self.config.auxiliary.trigger_byte())
            && self.engine.as_ref().is_some_and(|engine| engine.accepts_input_key(byte))
    }

    /// An auxiliary segment that matches nothing takes selection and paging keys without acting on
    /// them.
    fn ignores_without_match(&self, text: &str) -> bool {
        self.frame.auxiliary_active
            && self.frame.candidates.is_empty()
            && (matches!(text.as_bytes(), [b' ' | b'0'..=b'9'])
                || self.config.paging_keys.punctuation_delta(text).is_some())
    }

    /// A character the auxiliary segment does not take leaves it first, keeping the pinyin, and is
    /// then handled once as if there had been no segment. Returns false when the engine failed.
    fn leave_auxiliary_segment(&mut self, character: char) -> bool {
        if !self.frame.auxiliary_active
            || character.is_ascii_lowercase()
            || character.is_ascii_digit()
            || character == ' '
            || character.is_control()
        {
            return true;
        }
        self.process_event(HostEvent::Escape).status != "engineError"
    }

    fn process_decoded_text(&mut self, text: &str, temporary_shift: bool) -> DesktopSnapshot {
        for character in text.chars() {
            if self.input_mode == InputMode::Chinese && character.is_ascii()
                && self.accepts_composition_punctuation(character as u8)
            {
                if self.process_event(HostEvent::Char(character as u8)).status == "engineError" {
                    return self.current_snapshot();
                }
                continue;
            }
            if !self.leave_auxiliary_segment(character) {
                return self.current_snapshot();
            }
            #[cfg(windows)]
            if self.input_mode == InputMode::Chinese && !temporary_shift && self.calculator_accepts(character) {
                if self.process_event(HostEvent::Char(character as u8)).status == "engineError" {
                    return self.current_snapshot();
                }
                continue;
            }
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
        let trusted = !raw_structure_start
            && (!self.require_verified_workbench || self.verified_workbench_event)
            && self.input_mode == InputMode::Chinese
            && self.output.can_extend_l1(self.engine_epoch)
            && converted
                .chars()
                .all(|ch| "，。！？；：（）【】「」“”‘’、".contains(ch));
        if !self.append_host_output(&converted, OutputSource::Punctuation, trusted) {
            return false;
        }
        self.punctuation = next;
        true
    }

    fn append_direct(&mut self, text: &str) -> bool {
        if self.punctuation.is_structured_ascii_continuation(self.config.smart_punctuation_enabled) {
            return self.append_host_output(text, OutputSource::Direct, false);
        }
        let formatted = self.format_owned_commit(text);
        self.append_host_output(formatted.as_deref().unwrap_or(text), OutputSource::Direct, false)
    }

    fn format_owned_commit(&self, text: &str) -> Option<String> {
        use engine::commit_format::{format_commit, AdjacentText, SpacingOptions};
        use engine::utilities::FormatPolicy;
        if !self.config.spacing_han_latin && !self.config.spacing_han_digit {
            return None;
        }
        let formatted = format_commit(
            text,
            SpacingOptions {
                han_latin: self.config.spacing_han_latin,
                han_digit: self.config.spacing_han_digit,
            },
            &AdjacentText {
                left: self.output.trailing_character().map(|character| character.to_string()),
                right: None,
            },
            FormatPolicy::Eligible,
        );
        (formatted.text != text).then_some(formatted.text)
    }

    fn append_host_output(&mut self, text: &str, source: OutputSource, trusted: bool) -> bool {
        if self.engine.is_none() {
            return false;
        }
        if text.is_empty() {
            return true;
        }
        if self.frame.commit.is_empty() && !self.pending_commit.is_empty() {
            self.frame.commit = self.pending_commit.clone();
        }
        if !trusted {
            self.invalidate_output_context();
        }
        let Some(receipt) = self.output.append(
            text,
            source,
            trusted,
            self.engine_epoch,
            None,
            self.ai_output_epoch,
        ) else {
            self.error = Some("native output capacity exhausted".to_owned());
            self.error_status = "engineError";
            return false;
        };
        if self.verified_workbench_event && self.learning_enabled && self.output.readback(&receipt, text) {
            if let Some(engine) = self.engine.as_mut() {
                engine.record_direct_statistics(FfiHost::local_statistics_day(), text);
            }
        }
        #[cfg(windows)]
        if trusted {
            self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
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

    pub fn select_verified_workbench_candidate(&mut self, index: u32) -> DesktopSnapshot {
        self.verified_workbench_event = true;
        let result = self.select(index);
        self.verified_workbench_event = false;
        result
    }

    pub fn select(&mut self, index: u32) -> DesktopSnapshot {
        if !self.verified_workbench_event {
            self.revoke_unverified_workbench_target();
        }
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

    pub fn output_proof(&self) -> Option<OutputProof> {
        self.output.proof(self.engine_epoch, self.ai_output_epoch)
    }

    pub fn read_output_proof(&self, proof: &OutputProof) -> Option<String> {
        self.output
            .read_proof(proof, self.engine_epoch, self.ai_output_epoch)
            .map(str::to_owned)
    }

    /// Checks the native prerequisites for a future CloudAuto L3 request without
    /// sending, consuming, learning, or changing the owned output document.
    pub fn admit_l3_auto(
        &self,
        request: &L3AutomaticAdmissionRequest,
    ) -> Result<L3AutomaticAdmissionPermit, L3AutomaticDenialReason> {
        if !self.ai_preferences.master_enabled {
            return Err(L3AutomaticDenialReason::MasterDisabled);
        }
        if !self.ai_preferences.l3_auto_consent {
            return Err(L3AutomaticDenialReason::ConsentRequired);
        }
        if request.provider_scope != CLOUD_L3_AUTO_SCOPE {
            return Err(L3AutomaticDenialReason::WrongProviderScope);
        }
        if !self.ai_admission_open || !self.ai_workbench_allowed() {
            return Err(L3AutomaticDenialReason::AdmissionClosed);
        }
        if Instant::now() >= request.deadline {
            return Err(L3AutomaticDenialReason::Expired);
        }
        let identity = self.ai_admission_identity();
        if request.config_revision != identity.config_revision
            || request.host_epoch != identity.host_epoch
            || request.output_epoch != identity.output_epoch
        {
            return Err(L3AutomaticDenialReason::StaleIdentity);
        }
        if self.ai_preferences.provider != crate::ai::ProviderPreference::Cloud
            || !self.ai_preferences.has_cloud_key()
        {
            return Err(L3AutomaticDenialReason::ProviderUnavailable);
        }
        if crate::ai::validate_cloud_endpoint(&self.ai_preferences.cloud_endpoint).is_err() {
            return Err(L3AutomaticDenialReason::InvalidEndpoint);
        }
        if self.ai_preferences.cloud_l3_grant_revision().is_none() {
            return Err(L3AutomaticDenialReason::CloudGrantRequired);
        }
        let proof = self
            .output
            .proof(self.engine_epoch, self.ai_output_epoch)
            .ok_or(L3AutomaticDenialReason::NoEligibleProof)?;
        if proof.host_epoch() != identity.host_epoch
            || proof.output_epoch() != identity.output_epoch
        {
            return Err(L3AutomaticDenialReason::StaleIdentity);
        }
        if self.read_output_proof(&proof).is_none() {
            return Err(L3AutomaticDenialReason::ReadbackMismatch);
        }
        Ok(L3AutomaticAdmissionPermit {
            proof,
            config_revision: identity.config_revision,
            host_epoch: identity.host_epoch,
            output_epoch: identity.output_epoch,
            deadline: request.deadline,
        })
    }

    /// Converts a current admitted native proof into the shared CloudAuto request carrier.
    ///
    /// This boundary rechecks the permit identity and exact same-owner readback. It only
    /// constructs data for a later provider stage; it does not send, consume, or mutate state.
    pub fn prepare_l3_provider_request(
        &self,
        permit: &L3AutomaticAdmissionPermit,
    ) -> Result<L3ProviderRequest, L3ProviderRequestError> {
        if Instant::now() >= permit.deadline {
            return Err(L3ProviderRequestError::Expired);
        }
        let identity = self.ai_admission_identity();
        if permit.identity()
            != (
                identity.config_revision,
                identity.host_epoch,
                identity.output_epoch,
            )
        {
            return Err(L3ProviderRequestError::StaleIdentity);
        }
        if !self.ai_admission_open || !self.ai_workbench_allowed() {
            return Err(L3ProviderRequestError::AdmissionClosed);
        }
        let current_proof = self
            .output
            .proof(self.engine_epoch, self.ai_output_epoch)
            .ok_or(L3ProviderRequestError::NoEligibleProof)?;
        if current_proof != *permit.proof() {
            return Err(L3ProviderRequestError::ReadbackMismatch);
        }
        let expected_text = self
            .read_output_proof(permit.proof())
            .ok_or(L3ProviderRequestError::ReadbackMismatch)?;
        if !matches!(
            permit.proof().source(),
            crate::output::OutputProofSource::L1Candidate
                | crate::output::OutputProofSource::L1WithPunctuation
        ) {
            return Err(L3ProviderRequestError::InvalidProofSource);
        }
        let expected_utf8_digest = contract_digest(expected_text.as_bytes());
        let sentence_length_scalars = u32::try_from(expected_text.chars().count())
            .map_err(|_| L3ProviderRequestError::InvalidContract)?;
        let request = L3ProviderRequest {
            schema_version: AI_CONTRACT_SCHEMA,
            correction_kind: CorrectionKind::TypoOnly,
            expected_text,
            expected_utf8_digest,
            sentence_length_scalars,
            provider_scope: L3ProviderScope::CloudAuto,
        };
        request
            .validate()
            .map_err(|_| L3ProviderRequestError::InvalidContract)?;
        Ok(request)
    }

    pub fn output_snapshot(&self) -> OutputSnapshot {
        self.output.snapshot()
    }

    pub fn prepare_l3_correction(
        &self,
        response: &ai::l3_contract::L3ProviderResponse,
    ) -> Result<crate::output::OutputCorrectionPreview, crate::output::OutputCorrectionError> {
        self.output
            .prepare_correction(response, self.engine_epoch, self.ai_output_epoch)
    }

    pub fn apply_l3_correction(
        &mut self,
        preview: &crate::output::OutputCorrectionPreview,
    ) -> Result<OutputSnapshot, crate::output::OutputCorrectionError> {
        self.output
            .apply_correction(preview, self.engine_epoch, self.ai_output_epoch)?;
        self.invalidate_output_context();
        self.snapshot();
        Ok(self.output.snapshot())
    }

    pub fn correction_is_suppressed(&self, response: &ai::l3_contract::L3ProviderResponse) -> bool {
        self.output.correction_is_suppressed(response)
    }

    pub fn clear_output(&mut self) -> OutputSnapshot {
        self.invalidate_output_context();
        self.output.clear();
        self.snapshot();
        self.output.snapshot()
    }

    pub fn undo_output(&mut self, expected_revision: u64) -> bool {
        if !self.output.undo(expected_revision) {
            return false;
        }
        self.invalidate_output_context();
        self.snapshot();
        true
    }

    fn invalidate_ai_input_context(&mut self) {
        self.invalidate_ai_input_context_with_overlay(false);
    }

    fn invalidate_ai_input_context_with_overlay(&mut self, keep_overlay: bool) {
        let identity_advanced = self.close_ai_admission();
        if let Some(engine) = self.engine.as_mut() {
            if keep_overlay {
                engine.freeze_pending_l2();
            } else {
                engine.invalidate_l2();
            }
        }
        let requests_signalled = match self.signal_ai_requests(false) {
            Ok(()) => true,
            Err(error) => {
                self.error = Some(error);
                self.error_status = "aiCancellationError";
                false
            }
        };
        self.ai_admission_open =
            identity_advanced && requests_signalled && !self.ai_cloud_save_failed;
    }

    fn invalidate_output_context(&mut self) {
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        self.ai_admission_open = false;
        let identity_advanced = self.close_ai_admission();
        if let Err(error) = self.signal_ai_requests(false) {
            self.error = Some(error);
            self.error_status = "aiCancellationError";
        }
        if !identity_advanced {
            self.error = Some("AI output revision exhausted".to_owned());
            self.error_status = "aiRevisionError";
        }
        self.output.invalidate();
        self.partial_output_trusted = self.frame.raw_input.is_empty();
        self.partial_expression_admitted = self.frame.raw_input.is_empty();
        if let Some(engine) = self.engine.as_mut() {
            if let Err(message) = engine.clear_expression_memory() {
                self.error = Some(message);
                self.error_status = "engineError";
            }
        }
    }

    pub fn consume_commit(&mut self) -> String {
        self.frame.commit.clear();
        std::mem::take(&mut self.pending_commit)
    }

    pub fn detailed_statistics(&mut self) -> Option<ffi::abi::LxStatisticsSummary> {
        self.engine.as_mut()?.detailed_statistics(FfiHost::local_statistics_day())
    }

    pub fn statistics_data_directory(&self) -> Option<&Path> {
        self.paths.as_ref().map(|paths| paths.learning_dir.as_path())
    }

    pub fn statistics_data_footprint(&self) -> std::io::Result<(u64, u64)> {
        let directory = self.statistics_data_directory().ok_or_else(|| {
            std::io::Error::new(std::io::ErrorKind::NotFound, "统计存储不可用")
        })?;
        let mut file_count = 0u64;
        let mut bytes = 0u64;
        let mut directories = vec![std::fs::read_dir(directory)?];
        while let Some(entries) = directories.last_mut() {
            let Some(entry) = entries.next() else {
                directories.pop();
                continue;
            };
            let entry = entry?;
            if entry.file_name().to_string_lossy().starts_with('.') {
                continue;
            }
            let metadata = entry.metadata()?;
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                const REPARSE_POINT: u32 = 0x400;
                if metadata.file_attributes() & REPARSE_POINT != 0 {
                    continue;
                }
            }
            if metadata.is_dir() {
                directories.push(std::fs::read_dir(entry.path())?);
            } else if metadata.is_file() {
                file_count = file_count.saturating_add(1);
                bytes = bytes.saturating_add(metadata.len());
            }
        }
        Ok((file_count, bytes))
    }

    pub fn workbench_history_status(&mut self) -> Result<WorkbenchHistoryStatus, String> {
        self.history.as_mut().ok_or_else(|| "输入历史存储不可用".to_owned())?
            .flush(history_time()?, self.config.workbench_history)
            .map_err(|error| format!("无法读取或保存输入历史：{error}"))
    }

    pub fn clear_workbench_history(&mut self) -> Result<(), String> {
        self.history.as_mut().ok_or_else(|| "输入历史存储不可用".to_owned())?
            .clear().map_err(|error| format!("无法清空输入历史：{error}"))
    }

    pub fn persist(&mut self) -> Result<(), HostError> {
        if self.offline_dirty {
            self.refresh_offline_publication();
        }
        let history = if self.config.workbench_history.enabled
            && self.history.as_ref().is_some_and(WorkbenchHistory::has_pending)
        {
            self.workbench_history_status().map(|_| ()).map_err(host_error)
        } else {
            Ok(())
        };
        let engine = match self.engine.as_mut() {
            Some(engine)
                if self.learning_enabled
                    && !self.learning_write_disabled
                    && !self.library_write_disabled =>
            {
                engine.persist().map_err(host_error)
            }
            _ => Ok(()),
        };
        history.and(engine)
    }

    pub fn ai_preferences(&self) -> AiPreferencesView {
        self.ai_preferences.view()
    }

    #[cfg(any(windows, test))]
    fn validate_cloud_check(&self) -> Result<(), &'static str> {
        // A settings check is independent of the candidate feature switch.
        if self.cloud_check_paused {
            return Err("云端发送已暂停，请先核对并保存设置。");
        }
        let current = &self.ai_preferences;
        let matches = self.config_store.as_ref().and_then(|store| store.load_ai().ok())
            .is_some_and(|saved| saved.cloud_endpoint == current.cloud_endpoint
                && saved.cloud_model == current.cloud_model && saved.cloud_key() == current.cloud_key());
        if !matches {
            return Err("设置已在别处变化，请重新打开设置核对");
        }
        Ok(())
    }

    #[cfg(windows)]
    pub fn finish_cloud_check(&mut self, id: u64) -> Result<(), &'static str> {
        if !self.finish_ai_request(id) {
            return Err("检查已取消。");
        }
        self.validate_cloud_check()
    }

    #[cfg(windows)]
    pub fn start_cloud_check(
        &mut self, address: &str, model: &str, key: crate::ai::SecretUpdate, models: bool,
    ) -> Result<(u64, crate::cloud_check::CloudCheck), &'static str> {
        self.validate_cloud_check()?;
        let job = crate::cloud_check::CloudCheck::start(&self.ai_preferences, address, model, &key, models)?;
        let id = self.register_cancellation(Box::new(job.cancellation_handle()), true)
            .map_err(|_| "无法开始检查，请重新打开设置。")?;
        Ok((id, job))
    }

    fn cloud_fields_changed(&self, next: &AiPreferences) -> bool {
        next.cloud_endpoint != self.ai_preferences.cloud_endpoint
            || next.cloud_model != self.ai_preferences.cloud_model
            || next.cloud_key() != self.ai_preferences.cloud_key()
            || next.cloud_consent != self.ai_preferences.cloud_consent
            || next.l3_auto_consent != self.ai_preferences.l3_auto_consent
    }

    /// The outer result tracks persistence. A saved count survives a runtime failure.
    pub fn set_candidate_slots(&mut self, slots: u8) -> Result<Option<String>, String> {
        if !(1..=2).contains(&slots) {
            return Err("AI 补充候选数只能为 1 或 2".to_owned());
        }
        let revision = self.ai_config_revision.checked_add(1)
            .ok_or_else(|| "AI configuration revision exhausted".to_owned())?;
        self.config_store.as_ref().ok_or("configuration path is unavailable")?
            .save_candidate_count("l2_replacement_slots", slots)
            .map_err(|error| error.to_string())?;
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        self.ai_preferences.replacement_slots = slots;
        self.refresh_offline_publication();
        self.ai_config_revision = revision;
        self.output.revoke_proof();
        let was_open = self.ai_admission_open;
        self.invalidate_ai_input_context();
        self.ai_admission_open &= was_open;
        let Some(engine) = self.engine.as_mut() else {
            return Ok(Some("输入宿主尚未就绪".to_owned()));
        };
        let applied = engine.configure_l2(
            revision,
            self.ai_preferences.master_enabled && self.ai_preferences.l2_enabled,
            &self.ai_preferences,
        );
        if applied.is_err() {
            engine.invalidate_l2();
        }
        Ok(applied.err())
    }

    pub fn configure_ai(&mut self, update: AiSettingsUpdate) -> Result<AiPreferencesView, String> {
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        let previous_admission_open = self.ai_admission_open;
        let mut next = self.ai_preferences.clone();
        let involves_cloud = self.ai_preferences.provider == crate::ai::ProviderPreference::Cloud
            || update.provider == crate::ai::ProviderPreference::Cloud;
        let key_changed = update.cloud_key != crate::ai::SecretUpdate::Keep;
        if let Err(error) = update.apply(&mut next) {
            if involves_cloud {
                self.ai_cloud_save_failed = true;
                self.cloud_check_paused = true;
                self.output.revoke_proof();
                self.close_ai_admission();
                self.cancel_ai_requests_and_wait()?;
            }
            return Err(error.settings_message().to_owned());
        }
        let touches_cloud = involves_cloud || key_changed || self.cloud_fields_changed(&next);
        let save_failed = |host: &mut Self, error: String| {
            host.ai_cloud_save_failed |= involves_cloud;
            host.cloud_check_paused |= touches_cloud;
            host.ai_admission_open = previous_admission_open && !host.ai_cloud_save_failed;
            error
        };
        let next_config_revision = self
            .ai_config_revision
            .checked_add(1)
            .ok_or_else(|| save_failed(self, "AI configuration revision exhausted".to_owned()))?;
        let store = self
            .config_store
            .clone()
            .ok_or_else(|| save_failed(self, "configuration path is unavailable".to_owned()))?;
        self.output.revoke_proof();
        let identity_advanced = self.close_ai_admission();
        self.cancel_ai_requests_and_wait().map_err(|error| save_failed(self, error))?;
        if !identity_advanced {
            return Err(save_failed(self, "AI output revision exhausted".to_owned()));
        }
        store.save_ai(&next).map_err(|error| {
            save_failed(self, format!("AI settings were not saved: {error}"))
        })?;
        if self.ai_preferences.replacement_slots != next.replacement_slots {
            self.refresh_offline_publication();
        }
        self.ai_preferences = next;
        self.ai_config_revision = next_config_revision;
        if let Some(engine) = self.engine.as_mut() {
            if let Err(error) = engine.configure_l2(
                next_config_revision,
                self.ai_preferences.master_enabled && self.ai_preferences.l2_enabled,
                &self.ai_preferences,
            ) {
                self.ai_cloud_save_failed |= self.ai_preferences.provider == crate::ai::ProviderPreference::Cloud;
                self.cloud_check_paused |= touches_cloud;
                self.error = Some(error.clone());
                self.error_status = "aiError";
                return Err(error);
            }
        }
        self.ai_cloud_save_failed = false;
        self.cloud_check_paused = false;
        self.ai_admission_open = true;
        Ok(self.ai_preferences.view())
    }

    /// The canonical engine clock, used only to schedule its already-issued wake.
    pub fn ai_now_ms(&self) -> u64 {
        self.engine.as_ref().map_or(0, FfiHost::now_ms)
    }

    /// Workbench automatic trigger: native proof/readback and sentence boundary,
    /// not a JavaScript inference from displayed text. All send gates still apply.
    #[cfg(windows)]
    pub fn start_sentence_l3_request(
        &mut self,
    ) -> Result<Option<crate::provider::CloudL3Job>, crate::provider::CloudL3Error> {
        if !self.frame.raw_input.is_empty() {
            return Ok(None);
        }
        let Some(text) = self.output_proof().and_then(|proof| self.read_output_proof(&proof)) else {
            return Ok(None);
        };
        if !text.ends_with(['。', '！', '？']) {
            return Ok(None);
        }
        let identity = self.ai_admission_identity();
        let admission = AdmissionRequest {
            origin: crate::ai::cloud_origin(&self.ai_preferences.cloud_endpoint).unwrap_or_default(),
            field_scope: CLOUD_L3_AUTO_SCOPE.to_owned(),
            // This API targets only this process's noneditable Workbench model.
            // It never accepts external field privacy or a client-supplied proof.
            privacy: PrivacyFact::KnownNonSensitive,
            config_revision: identity.config_revision,
            host_epoch: identity.host_epoch,
            output_epoch: identity.output_epoch,
            deadline: Instant::now() + std::time::Duration::from_millis(8300),
        };
        self.start_cloud_l3_request(admission).map(Some)
    }

    pub fn pending_l2_wake(&self) -> Option<(u64, u64, u64)> {
        if !self.ai_workbench_allowed() { return None; }
        self.engine
            .as_ref()
            .and_then(FfiHost::pending_l2_wake)
            .map(|wake| (wake.generation, wake.deadline_ms, wake.timer_token))
    }

    pub fn pending_l2_request(&self) -> Option<ffi::ai_wire::L2RequestEnvelope> {
        if !self.ai_workbench_allowed() { return None; }
        self.engine.as_ref().and_then(FfiHost::pending_l2_request)
    }

    pub fn candidate_view_epoch(&self) -> u64 {
        self.candidate_view_epoch
    }

    pub fn set_candidates_expanded(&mut self, generation: u64, expanded: bool) {
        if generation != self.frame.generation || (self.expanded_generation == Some(generation)) == expanded { return; }
        self.candidate_view_epoch = self.candidate_view_epoch.wrapping_add(1);
        self.expanded_generation = expanded.then_some(generation);
    }

    pub fn navigate_candidates(&mut self, generation: u64) {
        if generation == self.frame.generation && self.navigated_generation != Some(generation) {
            self.selection_navigated = true;
            self.navigated_generation = Some(generation);
            self.invalidate_ai_input_context();
        }
    }

    fn local_only(&self) -> bool {
        self.expanded_generation == Some(self.frame.generation) || self.navigated_generation == Some(self.frame.generation)
    }

    pub fn manual_l2_available(&self) -> bool {
        self.ai_workbench_allowed() && !self.local_only() && self.ai_admission_open
            && self.input_mode == InputMode::Chinese && !self.frame.preedit.is_empty()
            && self.frame.window_start == 0 && self.engine.as_ref().is_some_and(FfiHost::manual_available)
    }

    /// Read a bounded local window. Projection slots are display identities, never L1 offsets.
    pub fn local_candidates(&self, generation: u64, start: u32, limit: u32) -> Option<DesktopSnapshot> {
        if generation != self.frame.generation || !(1..=45).contains(&limit) { return None; }
        let engine = self.engine.as_ref()?;
        let mut frame = self.current_snapshot();
        frame.commit.clear();
        frame.window_start = start;
        if engine.l2_promotion_installed() {
            let indices = engine.local_indices(generation)?;
            let end = (start as usize + limit as usize).min(indices.len());
            let slots = indices.get(start as usize..end)?;
            frame.candidates.clear();
            for &slot in slots {
                frame.candidates.push(engine.candidate_slice(generation, slot, 1)?.0.pop()?);
            }
            frame.has_more = end < indices.len();
            frame.highlight = 0;
        } else {
            (frame.candidates, frame.has_more) = engine.candidate_slice(generation, start, limit)?;
        }
        Some(frame)
    }

    pub fn select_local_candidate(&mut self, generation: u64, index: u32, verified: bool) -> DesktopSnapshot {
        if generation != self.frame.generation || !self.local_only() { return self.snapshot(); }
        let index = match self.engine.as_ref() {
            Some(engine) if engine.l2_promotion_installed() => {
                let Some(slot) = engine.local_indices(generation).and_then(|v| v.get(index as usize).copied())
                    else { return self.snapshot(); };
                slot
            }
            _ => index,
        };
        if verified { self.select_verified_workbench_candidate(index) } else { self.select(index) }
    }

    /// The workbench can reuse a fired wake without manufacturing a new identity.
    pub fn manual_l2(&mut self) -> Result<u32, String> {
        if self.local_only() || !self.ai_workbench_allowed() || self.frame.preedit.is_empty() || self.frame.window_start != 0 {
            return Ok(ffi::ai_abi::LX_AI_L2_UNAVAILABLE);
        }
        self.engine.as_mut().ok_or_else(|| "engine is unavailable".to_owned())?.manual_l2()
    }

    pub fn fire_l2_wake(&mut self, now_ms: u64) -> Result<DesktopSnapshot, String> {
        if !self.ai_workbench_allowed() { return Err("此目标不允许 AI".into()); }
        let engine = self
            .engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?;
        engine.fire_l2_wake(now_ms)?;
        Ok(self.snapshot())
    }

    /// Release a rejected second stage only while the same request has no provider job.
    pub fn release_unstarted_l2_request(&mut self, request_id: u64) {
        let Some(request) = self.engine.as_ref().and_then(FfiHost::pending_l2_request) else { return };
        if request.request_id != request_id { return; }
        #[cfg(windows)]
        if self.local_provider.started.as_ref() == Some(&request) { return; }
        let _ = self.fail_l2_request(&request, self.ai_now_ms());
    }

    /// A failed worker may finish after a same-generation replacement has started.
    pub fn fail_l2_request(
        &mut self,
        expected: &ffi::ai_wire::L2RequestEnvelope,
        now_ms: u64,
    ) -> Result<(), String> {
        let engine = self
            .engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?;
        if engine.pending_l2_request().as_ref() != Some(expected) {
            return Err("stale L2 failure".to_owned());
        }
        engine.fail_l2_request(now_ms)
    }

    pub fn deliver_l2_result(
        &mut self,
        payload: &[u8],
        now_ms: u64,
    ) -> Result<DesktopSnapshot, String> {
        if !self.ai_workbench_allowed() { return Err("此目标不允许 AI".into()); }
        let engine = self
            .engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?;
        engine.deliver_l2_result(payload, now_ms)?;
        self.frame = engine.current_frame()?;
        Ok(self.snapshot())
    }

    pub fn set_l2_first_row_count(&mut self, generation: u64, count: u32) -> Result<(), String> {
        self.engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?
            .set_l2_first_row_count(generation, count)
    }

    /// Bind the in-place recommendation to the installed projection and preview presentation.
    pub fn promoted_candidate_index(&self) -> Option<u32> {
        if self.local_only() || self.frame.window_start != 0 { return None; }
        self.engine.as_ref()?.promotion_layout(self.frame.generation).map(|(_, index)| index)
    }

    pub fn promoted_candidate_token(&self) -> Option<String> {
        if self.local_only() || !self.ai_workbench_allowed() || self.frame.window_start != 0 {
            return None;
        }
        let (revision, stable_id) = self.engine.as_ref()?.promotion_identity(self.frame.generation)?;
        Some(format!("promotion:{}:{}:{revision}:{stable_id}", self.engine_epoch, self.candidate_view_epoch))
    }

    pub fn select_promoted_candidate(&mut self, token: &str, generation: u64) -> DesktopSnapshot {
        if generation != self.frame.generation || self.promoted_candidate_token().as_deref() != Some(token) {
            return self.snapshot();
        }
        // The serial host validates the projection again in the ordinary commit path.
        let Some(index) = self.promoted_candidate_index() else { return self.snapshot(); };
        self.select_verified_workbench_candidate(index)
    }

    /// Presentation-only marker from the actual installed native projection.
    pub fn l2_marked_indices(&self) -> Vec<u32> {
        self.engine.as_ref().map_or_else(Vec::new, FfiHost::l2_marked_indices)
    }

    pub fn l2_promotion_installed(&self) -> bool {
        !self.local_only() && self.engine.as_ref().is_some_and(FfiHost::l2_promotion_installed)
    }

    /// A new first choice uses its own slot, outside the configured local count.
    pub fn preview_snapshot(&mut self) -> DesktopSnapshot {
        let mut frame = self.snapshot();
        if frame.has_more && self.l2_added_first() {
            if let Some((items, more)) = self.engine.as_ref().and_then(|engine| {
                engine.candidate_slice(frame.generation, 0, u32::from(frame.live_page_size) + 1)
            }) {
                frame.candidates = items;
                frame.has_more = more;
            }
        }
        frame
    }

    pub fn l2_added_first(&self) -> bool {
        self.l2_promotion_installed() && self.frame.window_start == 0
            && self.engine.as_ref().and_then(|engine| engine.local_indices(self.frame.generation))
                .is_some_and(|indices| !indices.contains(&0))
    }

    pub fn l2_overlay(&self) -> Option<ffi::ai_wire::l2_overlay::L2OverlayView> {
        if self.local_only() || !self.ai_workbench_allowed() || self.frame.window_start != 0 {
            return None;
        }
        self.engine.as_ref().and_then(FfiHost::l2_overlay)
    }

    /// Handle an authenticated preview key already directed to a visible supplement.
    /// On rejection, never fall through to committing an unrelated L1 candidate.
    pub fn process_verified_l2_key(
        &mut self,
        input: WindowInput,
        token_id: u64,
        generation: u64,
    ) -> DesktopSnapshot {
        if input.ctrl || input.alt || input.meta || input.alt_gr
            || !self.ai_workbench_allowed()
            || !self.current_l2_token(token_id, generation)
        {
            return self.snapshot();
        }
        match input.phase {
            InputPhase::KeyDown if matches!(input.logical_key.as_str(), "Tab" | "ArrowLeft" | "ArrowRight") => {
                self.mark_combined(&input.logical_key, false);
                self.invalidate_ai_input_context_with_overlay(true);
            }
            InputPhase::Text if input.decoded_text == " " => {
                self.mark_combined(&input.logical_key, true);
                if !input.repeat {
                    self.invalidate_ai_input_context_with_overlay(true);
                    if let Ok(frame) = self.select_l2_candidate(token_id, generation) {
                        self.last_candidate_repeat = Some(" ".to_owned());
                        return frame;
                    }
                }
            }
            _ => {}
        }
        self.snapshot()
    }

    fn current_l2_token(&self, token_id: u64, generation: u64) -> bool {
        self.l2_overlay().is_some_and(|view| {
            view.frame_generation == generation && view.token_ids.contains(&token_id)
        })
    }

    pub fn select_l2_candidate(
        &mut self,
        token_id: u64,
        generation: u64,
    ) -> Result<DesktopSnapshot, String> {
        if !self.current_l2_token(token_id, generation) {
            return Err("AI 候选已失效或此目标不允许 AI".into());
        }
        let frame = self
            .engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?
            .select_l2(token_id, generation)?;
        let commit = frame.commit.clone();
        let mut frame = frame;
        frame.commit.clear();
        self.frame = frame;
        if !commit.is_empty() {
            let receipt = self.output.append(&commit, OutputSource::UnverifiedCandidate, false,
                self.engine_epoch, Some(generation), self.ai_output_epoch);
            let verified = receipt.as_ref().is_some_and(|r| self.output.readback(r, &commit));
            if let Some(engine) = self.engine.as_mut() {
                engine.finish_selection(verified)?;
            }
            self.invalidate_output_context();
            if !verified {
                return Err("L2 candidate output was rejected".to_owned());
            }
            self.frame.commit.clone_from(&commit);
            self.pending_commit.push_str(&commit);
            self.punctuation.did_commit(&commit);
            self.error = None;
        }
        Ok(self.snapshot())
    }

    pub fn ai_admission_identity(&self) -> AdmissionIdentity {
        AdmissionIdentity {
            config_revision: self.ai_config_revision,
            host_epoch: self.engine_epoch,
            output_epoch: self.ai_output_epoch,
            local_transport_available: {
                #[cfg(windows)]
                {
                    crate::provider::available(&self.ai_preferences)
                }
                #[cfg(not(windows))]
                {
                    false
                }
            },
        }
    }

    pub fn admit_ai_request(
        &self,
        request: &AdmissionRequest,
    ) -> Result<AdmissionPermit, DenialReason> {
        if !self.ai_admission_open || !self.ai_workbench_allowed() {
            return Err(DenialReason::AdmissionClosed);
        }
        let identity = self.ai_admission_identity();
        self.ai_preferences.admit(request, &identity)
    }

    /// Copies the actual scheduled L2 request into transport work without moving the host.
    /// The returned job must be waited outside this serial owner.
    #[cfg(windows)]
    pub fn start_local_l2_request(
        &mut self,
        admission: AdmissionRequest,
        now_ms: u64,
    ) -> Result<crate::provider::LocalL2Job, crate::provider::LocalL2Error> {
        self.start_provider_l2_request(admission, now_ms, crate::ai::ProviderPreference::Local)
    }

    /// Uses the same pending request, transport owner and completion authority as local L2.
    #[cfg(windows)]
    pub fn start_cloud_l2_request(
        &mut self,
        admission: AdmissionRequest,
        now_ms: u64,
    ) -> Result<crate::provider::CloudL2Job, crate::provider::CloudL2Error> {
        self.start_provider_l2_request(admission, now_ms, crate::ai::ProviderPreference::Cloud)
    }

    /// Protocol availability is not consent, reachability, or model-quality acceptance.
    #[cfg(windows)]
    pub fn cloud_l2_protocol_available(&self) -> bool {
        crate::provider::cloud_available(&self.ai_preferences)
    }

    #[cfg(windows)]
    fn start_provider_l2_request(
        &mut self,
        mut admission: AdmissionRequest,
        now_ms: u64,
        provider: crate::ai::ProviderPreference,
    ) -> Result<crate::provider::LocalL2Job, crate::provider::LocalL2Error> {
        use crate::provider::{LocalL2Error, LocalL2Job, LocalRequestContext};
        if self.ai_preferences.provider != provider {
            return Err(LocalL2Error::Unavailable);
        }
        let now_ms = now_ms.max(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        let request = self
            .pending_l2_request()
            .ok_or(LocalL2Error::NoCurrentRequest)?;
        if now_ms >= request.deadline_ms {
            return Err(LocalL2Error::Expired);
        }
        let expected_privacy = match provider {
            crate::ai::ProviderPreference::Local => ffi::ai_wire::l2_codec::PRIVACY_LOCAL,
            crate::ai::ProviderPreference::Cloud => ffi::ai_wire::l2_codec::PRIVACY_CLOUD,
        };
        if request.privacy != expected_privacy {
            return Err(LocalL2Error::Unavailable);
        }
        admission.deadline = admission.deadline.min(
            std::time::Instant::now()
                + std::time::Duration::from_millis(request.deadline_ms - now_ms),
        );
        let permit = self
            .admit_ai_request(&admission)
            .map_err(LocalL2Error::Admission)?;
        if self.local_provider.started.as_ref() == Some(&request) {
            return Err(LocalL2Error::AlreadyStarted);
        }
        if self.next_ai_request_id == u64::MAX {
            return Err(LocalL2Error::Unavailable);
        }
        let body = crate::provider::encode_request(&self.ai_preferences, &request)?;
        let transport = match provider {
            crate::ai::ProviderPreference::Local => {
                crate::transport::start_post(&self.ai_preferences.local_endpoint, &body)
            }
            crate::ai::ProviderPreference::Cloud => crate::transport::start_cloud_post(
                &self.ai_preferences.cloud_endpoint,
                &body,
                self.ai_preferences
                    .cloud_key()
                    .ok_or(LocalL2Error::Unavailable)?,
            ),
        }
        .map_err(|_| LocalL2Error::Transport)?;
        let id = self
            .register_ai_cancellation(Box::new(transport.cancellation_handle()))
            .map_err(|_| LocalL2Error::Unavailable)?;
        self.local_provider.started = Some(request.clone());
        Ok(LocalL2Job {
            transport,
            context: LocalRequestContext {
                owner: self.local_provider.owner.clone(),
                id,
                request,
                admission,
                permit,
            },
        })
    }

    /// Consumes a same-host completion once, rechecking native admission and exact shared identity.
    #[cfg(windows)]
    pub fn complete_local_l2_request(
        &mut self,
        completion: crate::provider::LocalL2Completion,
        now_ms: u64,
    ) -> Result<DesktopSnapshot, crate::provider::LocalL2Error> {
        use crate::provider::LocalL2Error;
        let now_ms = now_ms.max(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        let context = completion.context;
        if !std::sync::Arc::ptr_eq(&context.owner, &self.local_provider.owner) {
            return Err(LocalL2Error::Stale);
        }
        if !self.finish_ai_request(context.id) {
            return Err(LocalL2Error::AlreadyConsumed);
        }
        if self.pending_l2_request().as_ref() != Some(&context.request) {
            return Err(LocalL2Error::Stale);
        }
        if now_ms >= context.request.deadline_ms {
            return Err(LocalL2Error::Expired);
        }
        let permit = self
            .admit_ai_request(&context.admission)
            .map_err(LocalL2Error::Admission)?;
        if permit != context.permit {
            return Err(LocalL2Error::Stale);
        }
        let payload = completion.payload?;
        self.deliver_l2_result(&payload, now_ms)
            .map_err(|_| LocalL2Error::InvalidCandidate)
    }

    /// Cloud and local completions carry the same opaque same-host authority.
    #[cfg(windows)]
    pub fn complete_cloud_l2_request(
        &mut self,
        completion: crate::provider::CloudL2Completion,
        now_ms: u64,
    ) -> Result<DesktopSnapshot, crate::provider::CloudL2Error> {
        self.complete_local_l2_request(completion, now_ms)
    }

    /// Starts CloudAuto work from the current native proof. The caller must wait on
    /// the returned owned job outside this serial owner, then deliver it back here.
    #[cfg(windows)]
    pub fn start_cloud_l3_request(
        &mut self,
        mut admission: AdmissionRequest,
    ) -> Result<crate::provider::CloudL3Job, crate::provider::CloudL3Error> {
        use crate::provider::{CloudL3Error, CloudL3Job};
        admission.deadline = admission
            .deadline
            .min(Instant::now() + std::time::Duration::from_millis(8300));
        let (permit, grant_revision) = self.admit_cloud_l3(&admission)?;
        let request = self
            .prepare_l3_provider_request(&permit)
            .map_err(CloudL3Error::Request)?;
        if self.local_provider.l3_started.as_ref() == Some(permit.proof()) {
            return Err(CloudL3Error::AlreadyStarted);
        }
        if self.next_ai_request_id == u64::MAX {
            return Err(CloudL3Error::Unavailable);
        }
        let body = crate::provider::encode_l3_request(&self.ai_preferences, &request)?;
        let transport = crate::transport::start_cloud_post(
            &self.ai_preferences.cloud_endpoint,
            &body,
            self.ai_preferences
                .cloud_key()
                .ok_or(CloudL3Error::Unavailable)?,
        )
        .map_err(|_| CloudL3Error::Transport)?;
        let cancellation = CloudL3Job::cancellation(&transport);
        let id = self
            .register_ai_cancellation(Box::new(cancellation.clone()))
            .map_err(|_| CloudL3Error::Unavailable)?;
        self.local_provider.l3_started = Some(permit.proof().clone());
        Ok(CloudL3Job::new(
            transport,
            self.local_provider.owner.clone(),
            id,
            admission,
            permit,
            grant_revision,
            request,
            cancellation,
        ))
    }

    #[cfg(windows)]
    fn admit_cloud_l3(
        &self,
        request: &AdmissionRequest,
    ) -> Result<(L3AutomaticAdmissionPermit, u64), crate::provider::CloudL3Error> {
        use crate::provider::CloudL3Error;
        let permit = self
            .admit_l3_auto(&L3AutomaticAdmissionRequest {
                provider_scope: request.field_scope.clone(),
                config_revision: request.config_revision,
                host_epoch: request.host_epoch,
                output_epoch: request.output_epoch,
                deadline: request.deadline,
            })
            .map_err(CloudL3Error::Admission)?;
        if request.privacy != crate::ai::PrivacyFact::KnownNonSensitive {
            return Err(CloudL3Error::PrivacyUnknownOrSensitive);
        }
        if crate::ai::cloud_origin(&self.ai_preferences.cloud_endpoint).as_deref()
            != Some(request.origin.as_str())
        {
            return Err(CloudL3Error::WrongOrigin);
        }
        let revision = self
            .ai_preferences
            .cloud_l3_grant_revision()
            .ok_or(CloudL3Error::Unavailable)?;
        if !crate::provider::cloud_available(&self.ai_preferences) {
            return Err(CloudL3Error::Unavailable);
        }
        Ok((permit, revision))
    }

    /// Deliver only on the original serial host owner with a fresh privacy fact.
    /// Consumes delivery authority even when validation fails. No legacy commit or
    /// learning event is produced by this atomic native output correction.
    #[cfg(windows)]
    pub fn complete_cloud_l3_request(
        &mut self,
        completion: crate::provider::CloudL3Completion,
        privacy: crate::ai::PrivacyFact,
    ) -> Result<crate::provider::CloudL3Outcome, crate::provider::CloudL3Error> {
        use crate::provider::{CloudL3Error, CloudL3Outcome};
        let context = completion.context;
        if !std::sync::Arc::ptr_eq(&context.owner, &self.local_provider.owner) {
            return Err(CloudL3Error::Stale);
        }
        if !self.finish_ai_request(context.id) {
            return Err(CloudL3Error::AlreadyConsumed);
        }
        if context.is_cancelled() {
            return Err(CloudL3Error::Cancelled);
        }
        if Instant::now() >= context.admission.deadline {
            return Err(CloudL3Error::Expired);
        }
        let mut admission = context.admission.clone();
        admission.privacy = privacy;
        let (permit, grant_revision) = self.admit_cloud_l3(&admission)?;
        if permit != context.permit || grant_revision != context.grant_revision {
            return Err(CloudL3Error::Stale);
        }
        let request = self
            .prepare_l3_provider_request(&permit)
            .map_err(CloudL3Error::Request)?;
        if request != context.request {
            return Err(CloudL3Error::Stale);
        }
        let response = completion.payload?;
        let preview = response
            .as_ref()
            .map(|response| self.prepare_l3_correction(response))
            .transpose()
            .map_err(CloudL3Error::Correction)?;
        if Instant::now() >= context.admission.deadline {
            return Err(CloudL3Error::Expired);
        }
        context.claim()?;
        match preview {
            None => Ok(CloudL3Outcome::Abstained),
            Some(preview) => self
                .apply_l3_correction(&preview)
                .map(CloudL3Outcome::Applied)
                .map_err(CloudL3Error::Correction),
        }
    }

    /// Starts only an explicit user intent, never an automatic-L3 operation.
    /// Wait outside this serial owner and return the copied completion here.
    #[cfg(windows)]
    pub fn start_rewrite_request(
        &mut self,
        intent: crate::rewrite::RewriteIntent,
        mut admission: AdmissionRequest,
    ) -> Result<crate::rewrite::RewriteJob, crate::rewrite::RewriteError> {
        use crate::rewrite::{RewriteCancellation, RewriteContext, RewriteError, RewriteJob};
        admission.deadline = admission
            .deadline
            .min(Instant::now() + std::time::Duration::from_millis(8300));
        let (proof, grant_revision, request) = self.admit_rewrite(intent, &admission)?;
        if self
            .local_provider
            .rewrite
            .active
            .as_ref()
            .is_some_and(|(_, cancel)| cancel.is_waiting())
            || self.local_provider.rewrite.preview.is_some()
        {
            return Err(RewriteError::AlreadyStarted);
        }
        if let Some((id, _)) = self.local_provider.rewrite.active.take() {
            self.finish_ai_request(id);
        }
        if self.next_ai_request_id == u64::MAX {
            return Err(RewriteError::Unavailable);
        }
        let body = crate::rewrite::encode_request(&self.ai_preferences, &request)?;
        let transport = crate::transport::start_cloud_post(
            &self.ai_preferences.cloud_endpoint,
            &body,
            self.ai_preferences
                .cloud_key()
                .ok_or(RewriteError::Unavailable)?,
        )
        .map_err(|_| RewriteError::Transport)?;
        let cancellation = RewriteCancellation::new(&transport);
        let id = self
            .register_ai_cancellation(Box::new(cancellation.clone()))
            .map_err(|_| RewriteError::Unavailable)?;
        self.local_provider.rewrite.active = Some((id, cancellation.clone()));
        Ok(RewriteJob {
            transport: Some(transport),
            context: RewriteContext {
                owner: self.local_provider.owner.clone(),
                id,
                admission,
                proof,
                grant_revision,
                request,
                cancellation,
            },
        })
    }

    #[cfg(windows)]
    fn admit_rewrite(
        &self,
        intent: crate::rewrite::RewriteIntent,
        admission: &AdmissionRequest,
    ) -> Result<
        (
            crate::output::RewriteOutputProof,
            u64,
            crate::rewrite::RewriteRequest,
        ),
        crate::rewrite::RewriteError,
    > {
        use crate::ai::{ProviderPreference, CLOUD_REWRITE_SCOPE};
        use crate::rewrite::{RewriteError, RewriteRequest};
        if !self.ai_preferences.master_enabled {
            return Err(RewriteError::MasterDisabled);
        }
        if !self.ai_admission_open || !self.ai_workbench_allowed() {
            return Err(RewriteError::AdmissionClosed);
        }
        if admission.field_scope != CLOUD_REWRITE_SCOPE {
            return Err(RewriteError::WrongScope);
        }
        if admission.privacy != PrivacyFact::KnownNonSensitive {
            return Err(RewriteError::PrivacyUnknownOrSensitive);
        }
        if Instant::now() >= admission.deadline {
            return Err(RewriteError::Expired);
        }
        let identity = self.ai_admission_identity();
        if (
            admission.config_revision,
            admission.host_epoch,
            admission.output_epoch,
        ) != (
            identity.config_revision,
            identity.host_epoch,
            identity.output_epoch,
        ) {
            return Err(RewriteError::Stale);
        }
        if self.ai_preferences.provider != ProviderPreference::Cloud
            || self.ai_preferences.cloud_key().is_none()
            || !crate::provider::cloud_available(&self.ai_preferences)
        {
            return Err(RewriteError::Unavailable);
        }
        if crate::ai::cloud_origin(&self.ai_preferences.cloud_endpoint).as_deref()
            != Some(admission.origin.as_str())
        {
            return Err(RewriteError::WrongOrigin);
        }
        let grant_revision = self
            .ai_preferences
            .cloud_consent
            .as_ref()
            .filter(|grant| {
                grant.granted
                    && grant.policy_revision != 0
                    && grant.matches_endpoint(&self.ai_preferences.cloud_endpoint)
                    && grant.field_scope == CLOUD_REWRITE_SCOPE
            })
            .map(|grant| grant.policy_revision)
            .ok_or(RewriteError::CloudGrantRequired)?;
        let proof = self
            .output
            .rewrite_proof(self.engine_epoch, self.ai_output_epoch)
            .ok_or(RewriteError::NoEligibleProof)?;
        let text = self
            .output
            .read_rewrite_proof(&proof, self.engine_epoch, self.ai_output_epoch)
            .ok_or(RewriteError::Stale)?;
        let request = RewriteRequest::new(intent, text.to_owned())?;
        Ok((proof, grant_revision, request))
    }

    #[cfg(windows)]
    fn revalidate_rewrite(
        &self,
        context: &crate::rewrite::RewriteContext,
        privacy: PrivacyFact,
    ) -> Result<(), crate::rewrite::RewriteError> {
        let mut admission = context.admission.clone();
        admission.privacy = privacy;
        let (proof, revision, request) = self.admit_rewrite(context.request.intent, &admission)?;
        if proof != context.proof
            || revision != context.grant_revision
            || request != context.request
        {
            return Err(crate::rewrite::RewriteError::Stale);
        }
        Ok(())
    }

    /// Produces a native preview only; even valid complete proposals cannot edit output.
    /// Duplicate/cross-host deliveries cannot consume another request or preview.
    #[cfg(windows)]
    pub fn complete_rewrite_request(
        &mut self,
        completion: crate::rewrite::RewriteCompletion,
        privacy: PrivacyFact,
    ) -> Result<crate::rewrite::RewriteOutcome, crate::rewrite::RewriteError> {
        use crate::rewrite::{
            PendingRewrite, RewriteError, RewriteOutcome, RewritePreview, RewritePreviewToken,
        };
        let context = completion.context;
        if !std::sync::Arc::ptr_eq(&context.owner, &self.local_provider.owner) {
            return Err(RewriteError::Stale);
        }
        if !self.finish_ai_request(context.id) {
            return Err(RewriteError::AlreadyConsumed);
        }
        if self
            .local_provider
            .rewrite
            .active
            .as_ref()
            .map(|(id, _)| *id)
            != Some(context.id)
        {
            return Err(RewriteError::Stale);
        }
        self.local_provider.rewrite.active = None;
        if !context.cancellation.is_waiting() {
            return Err(RewriteError::Cancelled);
        }
        self.revalidate_rewrite(&context, privacy)?;
        let Some(replacement_text) = completion.payload? else {
            context.cancellation.cancel()?;
            return Ok(RewriteOutcome::Abstained);
        };
        if replacement_text == context.request.expected_text {
            context.cancellation.cancel()?;
            return Ok(RewriteOutcome::Unchanged);
        }
        if Instant::now() >= context.admission.deadline {
            return Err(RewriteError::Expired);
        }
        context.cancellation.preview()?;
        let view = RewritePreview {
            token: RewritePreviewToken {
                field_scope: context.proof.field_scope(),
                request_id: context.id,
            },
            intent: context.request.intent,
            expected_text: context.request.expected_text.clone(),
            replacement_text,
            output_revision: context.proof.revision(),
            start_utf16: context.proof.start_utf16(),
            end_utf16: context.proof.end_utf16(),
        };
        self.local_provider.rewrite.preview = Some(PendingRewrite {
            context,
            view: view.clone(),
        });
        Ok(RewriteOutcome::Preview(view))
    }

    /// Only this separate explicit-confirmation operation can replace native output.
    /// The token locates a native proposal; client-supplied preview text is never used.
    #[cfg(windows)]
    pub fn confirm_rewrite(
        &mut self,
        token: crate::rewrite::RewritePreviewToken,
        privacy: PrivacyFact,
    ) -> Result<OutputSnapshot, crate::rewrite::RewriteError> {
        use crate::rewrite::RewriteError;
        if self
            .local_provider
            .rewrite
            .preview
            .as_ref()
            .map(|pending| pending.view.token)
            != Some(token)
        {
            return Err(RewriteError::Stale);
        }
        let pending = self
            .local_provider
            .rewrite
            .preview
            .take()
            .ok_or(RewriteError::AlreadyConsumed)?;
        if !pending.context.cancellation.is_preview() {
            return Err(RewriteError::Cancelled);
        }
        self.revalidate_rewrite(&pending.context, privacy)?;
        if Instant::now() >= pending.context.admission.deadline {
            return Err(RewriteError::Expired);
        }
        pending.context.cancellation.claim()?;
        self.output
            .apply_rewrite(
                &pending.context.proof,
                &pending.context.request.expected_text,
                &pending.view.replacement_text,
                self.engine_epoch,
                self.ai_output_epoch,
            )
            .map_err(RewriteError::Output)?;
        self.invalidate_output_context();
        self.snapshot();
        Ok(self.output.snapshot())
    }

    #[cfg(windows)]
    pub fn cancel_rewrite(
        &mut self,
        token: crate::rewrite::RewritePreviewToken,
    ) -> Result<(), crate::rewrite::RewriteError> {
        if self
            .local_provider
            .rewrite
            .preview
            .as_ref()
            .map(|pending| pending.view.token)
            != Some(token)
        {
            return Err(crate::rewrite::RewriteError::Stale);
        }
        let pending = self
            .local_provider
            .rewrite
            .preview
            .take()
            .ok_or(crate::rewrite::RewriteError::AlreadyConsumed)?;
        pending.context.cancellation.cancel()
    }

    pub fn register_ai_cancellation(
        &mut self,
        cancellation: Box<dyn AiRequestCancellation>,
    ) -> Result<u64, String> {
        self.register_cancellation(cancellation, false)
    }

    fn register_cancellation(
        &mut self,
        cancellation: Box<dyn AiRequestCancellation>,
        settings_check: bool,
    ) -> Result<u64, String> {
        let id = self.next_ai_request_id;
        self.next_ai_request_id = id
            .checked_add(1)
            .ok_or_else(|| "AI request identity exhausted".to_owned())?;
        self.ai_cancellations.push((id, cancellation, settings_check));
        Ok(id)
    }

    pub fn finish_ai_request(&mut self, id: u64) -> bool {
        let previous_len = self.ai_cancellations.len();
        self.ai_cancellations
            .retain(|(request_id, _, _)| *request_id != id);
        previous_len != self.ai_cancellations.len()
    }

    fn close_ai_admission(&mut self) -> bool {
        self.ai_admission_open = false;
        #[cfg(windows)]
        if let Some(pending) = self.local_provider.rewrite.preview.take() {
            let _ = pending.context.cancellation.cancel();
        }
        let Some(next_epoch) = self.ai_output_epoch.checked_add(1) else {
            self.output.revoke_proof();
            return false;
        };
        self.ai_output_epoch = next_epoch;
        true
    }

    fn signal_ai_requests(&self, include_settings: bool) -> Result<(), String> {
        let mut first_error = None;
        for (_, cancellation, settings_check) in &self.ai_cancellations {
            if *settings_check && !include_settings {
                continue;
            }
            if let Err(error) = cancellation.cancel() {
                first_error.get_or_insert(error);
            }
        }
        first_error.map_or(Ok(()), Err)
    }

    fn cancel_ai_requests_and_wait(&mut self) -> Result<(), String> {
        self.signal_ai_requests(true)?;
        let mut first_error = None;
        for (_, cancellation, _) in &self.ai_cancellations {
            if let Err(error) = cancellation.wait_for_completion() {
                first_error.get_or_insert(error);
            }
        }
        if let Some(error) = first_error {
            return Err(error);
        }
        self.ai_cancellations.clear();
        Ok(())
    }

    pub fn apply_settings(&mut self, mut next: DesktopSettings) -> SettingsResult {
        next.clamp_limits();
        for (key, value) in &self.config.voice.extra {
            next.voice.extra.entry(key.clone()).or_insert_with(|| value.clone());
        }
        for (key, value) in &self.config.extra {
            next.extra
                .entry(key.clone())
                .or_insert_with(|| value.clone());
        }
        let mut count_only = self.config.clone();
        count_only.page_size = next.page_size;
        let result = if count_only == next
            && (next.page_size != self.config.page_size || self.deferred_live_page_size.is_some())
        {
            self.apply_page_size(next)
        } else {
            self.apply_settings_inner(next, true)
        };
        if self.offline_dirty {
            self.refresh_offline_publication();
        }
        result
    }

    fn apply_page_size(&mut self, next: DesktopSettings) -> SettingsResult {
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        self.output.revoke_proof();
        if next.page_size != self.config.page_size {
            let save = self.config_store.as_ref()
                .ok_or_else(|| "configuration path is unavailable".to_owned())
                .and_then(|store| store.save_candidate_count("page_size", next.page_size)
                    .map_err(|e| e.to_string()));
            if let Err(error) = save {
                return SettingsResult {
                    settings: self.config.clone(),
                    snapshot: self.current_snapshot(),
                    persistence_error: format!("保存失败：{error}"),
                };
            }
            self.offline_dirty = self.offline_publication.is_some();
            self.selection_navigated = false;
            self.deferred_live_page_size.get_or_insert(self.config.page_size);
            self.config.page_size = next.page_size;
        }
        let persistence_error = self.apply_pending_page_size().err().unwrap_or_default();
        SettingsResult {
            settings: self.config.clone(),
            snapshot: self.current_snapshot(),
            persistence_error,
        }
    }

    fn apply_pending_page_size(&mut self) -> Result<(), String> {
        if self.deferred_live_page_size.is_none() || !self.frame.raw_input.is_empty() {
            return Ok(());
        }
        let failure = "本地候选数已保存，当前宿主未应用。重启后生效。";
        let engine = self.engine.as_mut().ok_or(failure)?;
        if let Some(mut frame) = engine.apply_settings(&self.config).map_err(|_| failure)? {
            frame.commit = std::mem::take(&mut self.frame.commit);
            self.frame = frame;
        }
        self.deferred_live_page_size = None;
        Ok(())
    }

    pub fn settings(&mut self) -> DesktopSettings {
        if let Some(engine) = self.engine.as_ref() {
            match engine.reconcile_settings(&self.config) {
                Ok(mut settings) => {
                    if self.deferred_live_page_size.is_some() {
                        settings.page_size = self.config.page_size;
                    }
                    self.config = settings;
                }
                Err(message) => {
                    self.error = Some(message);
                    self.error_status = "engineError";
                }
            }
        }
        self.config.clone()
    }

    pub fn preferences_location(&self, target: &str) -> Result<std::path::PathBuf, ConfigError> {
        self.config_store
            .as_ref()
            .ok_or(ConfigError::MissingAppData)?
            .preferences_location(target)
    }

    pub fn reload_config(&mut self) -> SettingsResult {
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        self.output.revoke_proof();
        let identity_advanced = self.close_ai_admission();
        if let Err(error) = self.cancel_ai_requests_and_wait() {
            return SettingsResult {
                settings: self.settings(),
                snapshot: self.current_snapshot(),
                persistence_error: format!("AI request cancellation failed: {error}"),
            };
        }
        if !identity_advanced {
            return SettingsResult {
                settings: self.settings(),
                snapshot: self.current_snapshot(),
                persistence_error: "AI output revision exhausted".to_owned(),
            };
        }
        let result = match self.config_store.as_ref() {
            Some(store) => store.reload().map_err(|error| error.to_string()),
            None => Err("configuration path is unavailable".to_owned()),
        };
        match result {
            Ok(config) => {
                let ai = self
                    .config_store
                    .as_ref()
                    .ok_or_else(|| "configuration path is unavailable".to_owned())
                    .and_then(|store| {
                        store
                            .load_ai()
                            .map_err(|_| "AI configuration is invalid".to_owned())
                    });
                match ai {
                    Ok(ai) => {
                        if let Err(error) = FfiHost::validate_settings(&config) {
                            return SettingsResult {
                                settings: self.settings(),
                                snapshot: self.current_snapshot(),
                                persistence_error: error.message,
                            };
                        }
                        let Some(next_revision) = self.ai_config_revision.checked_add(1) else {
                            return SettingsResult {
                                settings: self.settings(),
                                snapshot: self.current_snapshot(),
                                persistence_error: "AI configuration revision exhausted".to_owned(),
                            };
                        };
                        let mut applied = self.apply_settings_inner(config, false);
                        if applied.persistence_error.is_empty() {
                            let cloud = ai.provider == crate::ai::ProviderPreference::Cloud;
                            let touches_cloud = cloud
                                || self.ai_preferences.provider == crate::ai::ProviderPreference::Cloud
                                || self.cloud_fields_changed(&ai);
                            self.ai_preferences = ai;
                            self.ai_config_revision = next_revision;
                            let enabled = self.ai_preferences.master_enabled
                                && self.ai_preferences.l2_enabled;
                            if let Some(engine) = self.engine.as_mut() {
                                if let Err(error) = engine.configure_l2(
                                    next_revision,
                                    enabled,
                                    &self.ai_preferences,
                                ) {
                                    self.ai_admission_open = false;
                                    self.ai_cloud_save_failed |= cloud;
                                    self.cloud_check_paused |= touches_cloud;
                                    applied.persistence_error = error.clone();
                                    self.error = Some(error);
                                    self.error_status = "aiError";
                                }
                            }
                        }
                        if applied.persistence_error.is_empty() {
                            self.ai_cloud_save_failed = false;
                            self.cloud_check_paused = false;
                            self.ai_admission_open = true;
                            applied.settings = self.config.clone();
                        }
                        applied
                    }
                    Err(error) => SettingsResult {
                        settings: self.settings(),
                        snapshot: self.current_snapshot(),
                        persistence_error: error,
                    },
                }
            }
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

    pub fn dictionary_library(&self) -> DictionaryLibrarySnapshot {
        self.library_snapshot()
    }

    pub fn import_dictionary(
        &mut self,
        role: DictionaryRole,
        source: &std::path::Path,
    ) -> DictionaryOperationResult {
        self.import_dictionary_with_options(role, source, Default::default())
    }

    pub fn import_auxiliary_dictionary(
        &mut self,
        source: &std::path::Path,
        options: crate::AuxiliaryImportOptions,
    ) -> DictionaryOperationResult {
        self.import_dictionary_with_options(DictionaryRole::Auxiliary, source, options)
    }

    fn import_dictionary_with_options(
        &mut self,
        role: DictionaryRole,
        source: &std::path::Path,
        options: crate::AuxiliaryImportOptions,
    ) -> DictionaryOperationResult {
        if self.library_write_disabled {
            return self.dictionary_result(
                None,
                false,
                false,
                false,
                Some("dictionary state is write-protected".to_owned()),
            );
        }
        let composing = !self.frame.raw_input.is_empty();
        let engine_has_table = self.frame.auxiliary_available;
        // Whether the engine may be missing the selected table that this import could restore.
        let mut selected_unloaded = false;
        let entry = self.dictionary_library.as_mut()
            .ok_or_else(|| LIBRARY_UNAVAILABLE.to_owned())
            .and_then(|library| {
                let imported = if role == DictionaryRole::Auxiliary {
                    selected_unloaded =
                        !engine_has_table || library.selected_auxiliary_path().is_err();
                    // Repairing the selected table switches the engine's table, which has to
                    // wait for the composition to end, like any other switch.
                    library.import_auxiliary_keeping(source, options, composing)
                } else {
                    library.import_dictionary(role, source)
                };
                imported.map_err(|error| error.to_string())
            });
        match entry {
            Ok(entry) => {
                let selected = self
                    .dictionary_library
                    .as_ref()
                    .and_then(DictionaryLibrary::selected_auxiliary_id);
                if selected_unloaded && selected == Some(entry.id.as_str()) {
                    if composing {
                        return self.dictionary_result(
                            None,
                            false,
                            false,
                            false,
                            Some(AUXILIARY_REIMPORT_WAITS.to_owned()),
                        );
                    }
                    self.load_reimported_auxiliary();
                }
                self.dictionary_result(Some(entry), true, true, false, None)
            }
            Err(error) => self.dictionary_result(None, false, false, false, Some(error)),
        }
    }

    /// Puts the selected table, just imported again, into the engine.
    fn load_reimported_auxiliary(&mut self) {
        let (Some(engine), Some(library)) =
            (self.engine.as_mut(), self.dictionary_library.as_ref())
        else {
            return;
        };
        let (frame, failed) = load_selected_auxiliary(engine, library);
        if let Some(frame) = frame {
            self.frame = frame;
        }
        self.auxiliary_load_failed = failed;
        self.invalidate_ai_input_context();
        if self.offline_publication.is_some() {
            self.refresh_offline_publication();
        }
    }

    pub fn select_auxiliary_dictionary(&mut self, id: Option<&str>) -> DictionaryOperationResult {
        match self.change_auxiliary_selection(id) {
            Ok(()) => self.dictionary_result(None, true, true, false, None),
            Err(error) => self.dictionary_result(None, false, false, false, Some(error)),
        }
    }

    fn change_auxiliary_selection(&mut self, id: Option<&str>) -> Result<(), String> {
        if self.library_write_disabled || self.engine.is_none() {
            return Err("辅助词库当前不可修改".to_owned());
        }
        if !self.frame.raw_input.is_empty() {
            return Err("请结束当前输入组合后再切换辅助词库".to_owned());
        }
        let library = self.dictionary_library.as_mut().ok_or("词库管理不可用")?;
        let had_selection = library.selected_auxiliary_id().is_some();
        let old_path = library.selected_auxiliary_path().ok().flatten();
        let old_rule = library.selected_auxiliary_rule();
        let path = id.map(|id| library.auxiliary_path(id)).transpose().map_err(|e| e.to_string())?;
        let rule = id.map_or(0, |id| library.auxiliary_rule(id));
        let engine = self.engine.as_mut().expect("checked live engine");
        let frame = engine.load_auxiliary(path.as_deref(), rule)?;
        if let Err(error) = library.save_auxiliary_selection(id) {
            let restored = engine.load_auxiliary(old_path.as_deref(), old_rule);
            self.auxiliary_load_failed = had_selection && (old_path.is_none() || restored.is_err());
            self.frame = restored.or_else(|_| engine.load_auxiliary(None, 0))?;
            return Err(format!("未保存辅助词库：{error}"));
        }
        self.frame = frame;
        self.auxiliary_load_failed = false;
        self.invalidate_ai_input_context();
        if self.offline_publication.is_some() {
            self.refresh_offline_publication();
        }
        Ok(())
    }

    /// Whether the selected table takes part in input, as codes or as annotations.
    fn auxiliary_in_use(&self) -> bool {
        self.config.auxiliary.enabled || self.config.auxiliary.show_annotations
    }

    /// Official resource ids of the table and the optional extensions in use, which must not be
    /// removed.
    pub fn active_resource_ids(&self) -> std::collections::BTreeSet<String> {
        let library = self.dictionary_library.as_ref();
        let table = library
            .filter(|_| self.auxiliary_in_use())
            .and_then(DictionaryLibrary::selected_auxiliary_id)
            .and_then(|id| id.strip_prefix("released-auxiliary-"));
        let pending = self.pending_catalog.iter().flat_map(|(_, ids)| ids);
        library
            .map_or(&[][..], DictionaryLibrary::selected_extension_ids)
            .iter()
            .chain(&self.active_extension_ids)
            .chain(pending)
            .filter_map(|id| id.strip_prefix(RELEASED_EXTENSION_PREFIX))
            .chain(table)
            .map(str::to_owned)
            .collect()
    }

    pub fn remove_auxiliary_dictionary(&mut self, id: &str) -> DictionaryOperationResult {
        let result = (|| -> Result<(), String> {
            if self.library_write_disabled {
                return Err("辅助词库当前不可修改".to_owned());
            }
            let library = self.dictionary_library.as_ref().ok_or("词库管理不可用")?;
            if library.selected_auxiliary_id() == Some(id) {
                if self.auxiliary_in_use() {
                    return Err(
                        "此码表正在使用，请先切换到其他码表，或停用辅助码和辅助码注释".to_owned(),
                    );
                }
                self.change_auxiliary_selection(None)?;
            }
            self.dictionary_library.as_mut().expect("checked library")
                .remove_auxiliary_dictionary(id).map_err(|e| e.to_string())
        })();
        match result {
            Ok(()) => self.dictionary_result(None, true, true, false, None),
            Err(error) => self.dictionary_result(None, false, false, false, Some(error)),
        }
    }

    pub fn select_base_dictionary(&mut self, id: &str) -> DictionaryOperationResult {
        let (_, mut extensions) = self.pending_catalog.clone().unwrap_or_else(|| {
            (
                self.active_base_id.clone(),
                self.active_extension_ids.clone(),
            )
        });
        let result = self.select_dictionary_catalog(id, &mut extensions);
        match result {
            Ok((applied, saved, error)) => {
                self.dictionary_result(None, applied, saved, false, error)
            }
            Err(error) => self.dictionary_result(None, false, false, false, Some(error)),
        }
    }

    pub fn set_extension_enabled(&mut self, id: &str, enabled: bool) -> DictionaryOperationResult {
        if !enabled && !self.library_write_disabled {
            if let Some(library) = self.dictionary_library.as_mut() {
                match library.disable_unavailable_extension(id) {
                    // One that broke after it was loaded still has to leave the engine below.
                    Ok(true)
                        if self.pending_catalog.is_none()
                            && !self.active_extension_ids.iter().any(|active| active == id) =>
                    {
                        return self.dictionary_result(None, true, true, false, None);
                    }
                    Ok(_) => {}
                    Err(error) => {
                        let error = Some(error.to_string());
                        return self.dictionary_result(None, false, false, false, error);
                    }
                }
            }
        }
        let (base, mut extensions) = self.pending_catalog.clone().unwrap_or_else(|| {
            (
                self.active_base_id.clone(),
                self.active_extension_ids.clone(),
            )
        });
        if enabled {
            if !extensions.iter().any(|value| value == id) {
                extensions.push(id.to_owned());
            }
        } else {
            extensions.retain(|value| value != id);
        }
        let result = self.select_dictionary_catalog(&base, &mut extensions);
        match result {
            Ok((applied, saved, error)) => {
                self.dictionary_result(None, applied, saved, false, error)
            }
            Err(error) => self.dictionary_result(None, false, false, false, Some(error)),
        }
    }

    pub fn export_dictionary(
        &mut self,
        id: &str,
        destination: &std::path::Path,
        overwrite_confirmed: bool,
    ) -> DictionaryOperationResult {
        let result = match self.dictionary_library.as_ref() {
            Some(library) => library.export_dictionary(id, destination, overwrite_confirmed),
            None => Err(DictionaryLibraryError::InvalidInput(
                LIBRARY_UNAVAILABLE.to_owned(),
            )),
        };
        match result {
            Ok(()) => self.dictionary_result(None, true, true, false, None),
            Err(error) => {
                let cancelled = matches!(error, DictionaryLibraryError::OverwriteRequired(_));
                self.dictionary_result(None, false, false, cancelled, Some(error.to_string()))
            }
        }
    }

    pub fn learning_statistics(&mut self) -> LearningOperationResult {
        match self.engine.as_mut() {
            Some(engine) => match engine.learning_statistics() {
                Ok(statistics) => LearningOperationResult {
                    statistics,
                    snapshot: self.current_snapshot(),
                    applied: true,
                    error: None,
                },
                Err(error) => self.learning_result(false, Some(error)),
            },
            None => self.learning_result(false, Some("engine is unavailable".to_owned())),
        }
    }

    pub fn clear_learning_statistics(&mut self) -> LearningOperationResult {
        self.clear_learning(false)
    }

    pub fn clear_personal_expressions(&mut self) -> LearningOperationResult {
        self.clear_learning(true)
    }

    fn clear_learning(&mut self, expressions: bool) -> LearningOperationResult {
        if !self.frame.raw_input.is_empty() {
            return self.learning_result(
                false,
                Some("cannot clear learning during composition".to_owned()),
            );
        }
        if self.learning_write_disabled || self.library_write_disabled {
            return self.learning_result(false, Some("learning writes are disabled".to_owned()));
        }
        let blocked = self
            .engine
            .as_mut()
            .and_then(|engine| engine.learning_statistics().ok())
            .is_some_and(|statistics| statistics.blocked_files > 0);
        if blocked {
            return self
                .learning_result(false, Some("learning storage is load-blocked".to_owned()));
        }
        let result = match self.engine.as_mut() {
            Some(engine) if expressions => engine.clear_personal_expressions(),
            Some(engine) => engine.clear_learning_statistics(),
            None => Err("engine is unavailable".to_owned()),
        };
        match result {
            Ok((statistics, snapshot)) => {
                self.frame = snapshot.clone();
                LearningOperationResult {
                    statistics,
                    snapshot,
                    applied: true,
                    error: None,
                }
            }
            Err(error) => {
                let statistics = self
                    .engine
                    .as_mut()
                    .and_then(|engine| engine.learning_statistics().ok())
                    .unwrap_or_default();
                LearningOperationResult {
                    statistics,
                    snapshot: self.current_snapshot(),
                    applied: false,
                    error: Some(error),
                }
            }
        }
    }

    fn learning_result(&mut self, applied: bool, error: Option<String>) -> LearningOperationResult {
        let statistics = self
            .engine
            .as_mut()
            .and_then(|engine| engine.learning_statistics().ok())
            .unwrap_or_default();
        LearningOperationResult {
            statistics,
            snapshot: self.current_snapshot(),
            applied,
            error,
        }
    }

    fn library_snapshot(&self) -> DictionaryLibrarySnapshot {
        let mut snapshot = self
            .dictionary_library
            .as_ref()
            .map(DictionaryLibrary::snapshot)
            .unwrap_or_else(|| DictionaryLibrarySnapshot {
                entries: Vec::new(),
                effective_base_id: self.active_base_id.clone(),
                enabled_extension_ids: self.active_extension_ids.clone(),
                effective_auxiliary_id: None,
                selected_auxiliary_id: None,
                pending_desired_base_id: None,
                pending_enabled_extension_ids: Vec::new(),
                pending_message: None,
                library_error: Some(LIBRARY_UNAVAILABLE.to_owned()),
                auxiliary_error: None,
                extension_errors: Default::default(),
            });
        snapshot.effective_base_id = self.active_base_id.clone();
        snapshot.enabled_extension_ids = self.active_extension_ids.clone();
        if self.library_save_pending {
            snapshot.library_error =
                Some("dictionary selection is applied but not saved".to_owned());
        }
        if let Some((base, extensions)) = self.pending_catalog.clone() {
            snapshot.pending_desired_base_id = Some(base);
            snapshot.pending_enabled_extension_ids = extensions;
            snapshot.pending_message =
                Some("dictionary selection is deferred until composition ends".to_owned());
        }
        if self.pending_adoption_failed && !self.sources.pending_message.is_empty() {
            snapshot.pending_message = Some(self.sources.pending_message.clone());
        }
        if self.auxiliary_load_failed && snapshot.auxiliary_error.is_none() {
            snapshot.effective_auxiliary_id = None;
            snapshot.auxiliary_error = Some(AUXILIARY_DAMAGED.to_owned());
        }
        snapshot
    }

    fn dictionary_result(
        &self,
        entry: Option<DictionaryEntry>,
        applied: bool,
        saved: bool,
        cancelled: bool,
        error: Option<String>,
    ) -> DictionaryOperationResult {
        DictionaryOperationResult {
            library: self.library_snapshot(),
            snapshot: self.current_snapshot(),
            entry,
            applied,
            saved,
            cancelled,
            error,
        }
    }

    fn select_dictionary_catalog(
        &mut self,
        base_id: &str,
        extensions: &mut Vec<String>,
    ) -> Result<(bool, bool, Option<String>), String> {
        if self.library_save_pending
            && base_id == self.active_base_id
            && extensions.as_slice() == self.active_extension_ids.as_slice()
        {
            let result = self
                .dictionary_library
                .as_mut()
                .ok_or_else(|| "dictionary library unavailable".to_owned())?
                .save_accepted_selection(base_id, extensions)
                .map_err(|error| error.to_string());
            return match result {
                Ok(()) => {
                    self.library_save_pending = false;
                    self.library_write_disabled = false;
                    self.set_learning_write_gate();
                    Ok((false, true, None))
                }
                Err(error) => Err(error),
            };
        }
        if self.library_write_disabled
            && (base_id != self.active_base_id
                || extensions.as_slice() != self.active_extension_ids.as_slice())
        {
            return Err("dictionary state is write-protected".to_owned());
        }
        let library = self
            .dictionary_library
            .as_ref()
            .ok_or("dictionary library unavailable")?;
        extensions.sort_by(|left, right| {
            let left_bundled = left == "bundled-domain";
            let right_bundled = right == "bundled-domain";
            right_bundled
                .cmp(&left_bundled)
                .then_with(|| left.cmp(right))
        });
        let catalog = library
            .prepare_selection(base_id, extensions)
            .map_err(|error| error.to_string())?;
        if !self.frame.raw_input.is_empty() {
            self.pending_catalog = Some((base_id.to_owned(), extensions.clone()));
            return Ok((false, false, None));
        }
        self.adopt_catalog(base_id, extensions, &catalog)?;
        let saved = self
            .dictionary_library
            .as_mut()
            .expect("library checked above")
            .save_accepted_selection(base_id, extensions)
            .map_err(|error| {
                self.library_write_disabled = true;
                self.library_save_pending = true;
                if let Some(engine) = self.engine.as_mut() {
                    engine.set_learning_write_disabled(true);
                }
                error.to_string()
            });
        match saved {
            Ok(()) => {
                self.library_write_disabled = false;
                self.library_save_pending = false;
                self.set_learning_write_gate();
                if self.offline_publication.is_some() {
                    self.refresh_offline_publication();
                }
                Ok((true, true, None))
            }
            Err(error) => Ok((true, false, Some(format!("已生效但未保存：{error}")))),
        }
    }

    fn adopt_catalog(
        &mut self,
        base_id: &str,
        extensions: &[String],
        catalog: &DictionaryCatalog,
    ) -> Result<(), String> {
        let next_epoch = self
            .engine_epoch
            .checked_add(1)
            .ok_or("engine epoch exhausted")?;
        if self.learning_write_disabled || self.library_write_disabled {
            return Err("learning writes are disabled until outstanding state is saved".to_owned());
        }
        let paths = self.paths.as_ref().ok_or("host paths unavailable")?;
        let next = self.config.clone();
        self.engine
            .as_mut()
            .ok_or("engine unavailable")?
            .persist()?;
        let (mut replacement, mut frame) =
            FfiHost::create_with_catalog(&next, &paths.resources, &paths.learning_dir, catalog)
                .map_err(|error| error.message)?;
        replacement.set_learning_write_disabled(true);
        let mut auxiliary_load_failed = false;
        if let Some(library) = &self.dictionary_library {
            let (updated, failed) = load_selected_auxiliary(&mut replacement, library);
            if let Some(updated) = updated {
                frame = updated;
            }
            auxiliary_load_failed = failed;
        }
        let enabled = self.ai_preferences.master_enabled && self.ai_preferences.l2_enabled;
        replacement.configure_l2(self.ai_config_revision, enabled, &self.ai_preferences)?;
        let mut old = self
            .engine
            .replace(replacement)
            .ok_or("engine unavailable")?;
        old.set_learning_write_disabled(true);
        drop(old);
        frame.commit = self.frame.commit.clone();
        self.frame = frame;
        self.auxiliary_load_failed = auxiliary_load_failed;
        self.active_base_id = base_id.to_owned();
        self.active_extension_ids = extensions.to_vec();
        self.engine_epoch = next_epoch;
        self.invalidate_output_context();
        self.selection_navigated = false;
        if let Some(engine) = self.engine.as_mut() {
            engine.set_learning_write_disabled(
                self.learning_write_disabled || self.library_write_disabled,
            );
        }
        Ok(())
    }

    fn set_learning_write_gate(&mut self) {
        if let Some(engine) = self.engine.as_mut() {
            engine.set_learning_write_disabled(
                self.learning_write_disabled || self.library_write_disabled,
            );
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
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        self.output.revoke_proof();
        next.extra
            .retain(|key, _| !AiPreferences::is_owned_key(key));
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
        if self.pending_adoption_failed && source_change && !deferred {
            self.pending_sources = Some(PendingSources {
                english: next.english_candidates_enabled,
                emoji: next.emoji_candidates_enabled,
                save,
            });
            self.error = None;
            self.drain_pending_sources_with_settings(Some(next));
            let persistence_error = if self.pending_adoption_failed {
                self.sources.pending_message.clone()
            } else {
                self.error.clone().unwrap_or_default()
            };
            return SettingsResult {
                settings: self.config.clone(),
                snapshot: self.current_snapshot(),
                persistence_error,
            };
        }
        let pending_failure = (!source_change && self.pending_adoption_failed)
            .then(|| self.sources.pending_message.clone());
        if deferred {
            self.pending_sources = Some(PendingSources {
                english: next.english_candidates_enabled,
                emoji: next.emoji_candidates_enabled,
                save,
            });
            self.pending_adoption_failed = false;
            self.sources.pending_message = "补充来源将在当前组合结束后生效".to_owned();
            next.english_candidates_enabled = previous.english_candidates_enabled;
            next.emoji_candidates_enabled = previous.emoji_candidates_enabled;
        } else if source_change
            || (self.pending_sources.is_none() && self.pending_catalog.is_none())
        {
            self.pending_sources = None;
            self.sources.pending_message.clear();
        }
        let applied = if source_change && !deferred {
            self.replace_sources(&mut next)
        } else {
            let mut runtime = next.clone();
            if !self.frame.raw_input.is_empty() {
                runtime.page_size = self.deferred_live_page_size.unwrap_or(previous.page_size);
            }
            self.engine
                .as_mut()
                .expect("checked live engine")
                .apply_settings(&runtime)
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
        #[cfg(windows)]
        if previous.v_shortcuts_enabled != next.v_shortcuts_enabled || previous.input_scheme != next.input_scheme {
            if let Some(engine) = self.engine.as_mut() {
                engine.close_utility_toolbar();
            }
            self.frame.utility_toolbar = None;
        }
        // A scheme change can end the composition in apply_settings above.
        // Reconcile its deferred count after adopting the new configuration.
        if next.page_size != previous.page_size {
            self.deferred_live_page_size.get_or_insert(previous.page_size);
        }
        self.adopt_runtime_options(next);
        self.error = None;
        if let Some(message) = pending_failure {
            self.error = Some(message);
            self.error_status = "engineError";
        }
        // A source-only deferred request has applied nothing yet. Saving now could
        // disable learning writes and prevent the eventual safe replacement.
        let persistence_error = if save && (!deferred || self.config != previous) {
            self.save_settings()
        } else {
            String::new()
        };
        let persistence_error = if persistence_error.is_empty() {
            self.apply_pending_page_size().err().unwrap_or_default()
        } else {
            persistence_error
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
        // Keep established learner state durable even if replacement catalog validation fails.
        self.engine
            .as_mut()
            .ok_or_else(|| "engine is unavailable".to_owned())?
            .persist()?;
        let (base_id, extension_ids) = self.pending_catalog.clone().unwrap_or_else(|| {
            (
                self.active_base_id.clone(),
                self.active_extension_ids.clone(),
            )
        });
        let catalog = self
            .dictionary_library
            .as_ref()
            .ok_or_else(|| LIBRARY_UNAVAILABLE.to_owned())?
            .prepare_selection(&base_id, &extension_ids)
            .map_err(|error| error.to_string())?;
        self.replace_runtime(next, &catalog, &base_id, &extension_ids)
    }

    fn replace_runtime(
        &mut self,
        next: &mut DesktopConfig,
        catalog: &DictionaryCatalog,
        base_id: &str,
        extension_ids: &[String],
    ) -> Result<(), String> {
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        let next_epoch = self
            .engine_epoch
            .checked_add(1)
            .ok_or("engine epoch exhausted")?;
        let paths = self
            .paths
            .as_ref()
            .ok_or_else(|| "host construction paths are unavailable".to_owned())?;
        let sources = FfiHost::supplemental_sources(next, &paths.resources);
        next.english_candidates_enabled = sources.english.enabled;
        next.emoji_candidates_enabled = sources.emoji.enabled;
        if self.learning_write_disabled || self.library_write_disabled {
            return Err("learning writes are disabled until outstanding state is saved".to_owned());
        }
        let (mut replacement, mut frame) =
            FfiHost::create_with_catalog(next, &paths.resources, &paths.learning_dir, catalog)
                .map_err(|error| error.message)?;
        replacement.set_learning_write_disabled(true);
        let mut auxiliary_load_failed = false;
        if let Some(library) = &self.dictionary_library {
            let (updated, failed) = load_selected_auxiliary(&mut replacement, library);
            if let Some(updated) = updated {
                frame = updated;
            }
            auxiliary_load_failed = failed;
        }
        let enabled = self.ai_preferences.master_enabled && self.ai_preferences.l2_enabled;
        replacement.configure_l2(self.ai_config_revision, enabled, &self.ai_preferences)?;
        #[cfg(windows)]
        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
        let mut old = self
            .engine
            .replace(replacement)
            .expect("checked live engine");
        old.set_learning_write_disabled(true);
        drop(old);
        frame.commit = self.frame.commit.clone();
        self.frame = frame;
        self.auxiliary_load_failed = auxiliary_load_failed;
        self.selection_navigated = false;
        self.sources = sources;
        self.active_base_id = base_id.to_owned();
        self.active_extension_ids = extension_ids.to_vec();
        self.engine_epoch = next_epoch;
        self.invalidate_output_context();
        self.set_learning_write_gate();
        Ok(())
    }

    fn adopt_runtime_options(&mut self, next: DesktopConfig) {
        let privacy_changed = next.privacy_mode != self.config.privacy_mode;
        let history_changed = next.workbench_history.enabled != self.config.workbench_history.enabled
            || next.workbench_disable_history != self.config.workbench_disable_history;
        let ai_changed = next.workbench_disable_ai != self.config.workbench_disable_ai;
        if next.privacy_mode || next.workbench_disable_history || !next.workbench_history.enabled {
            if let Some(history) = self.history.as_mut() {
                history.discard_pending();
            }
        }
        if privacy_changed || history_changed {
            self.history_composition_verified = false;
        }
        if privacy_changed || ai_changed {
            self.composition_verified = false;
            self.invalidate_output_context();
            if let Some(engine) = self.engine.as_mut() {
                engine.invalidate_l2();
            }
        }
        self.learning_enabled = next.workbench_learning_enabled();
        self.config = next;
    }

    fn save_settings(&mut self) -> String {
        let result = match self.config_store.as_ref() {
            Some(store) => store.save(&self.config).map_err(|error| error.to_string()),
            None => Err("configuration path is unavailable".to_owned()),
        };
        self.learning_write_disabled = result.is_err();
        self.set_learning_write_gate();
        match result {
            Ok(()) => {
                self.offline_dirty = self.offline_publication.is_some();
                String::new()
            }
            Err(error) => format!("已生效但未保存：{error}"),
        }
    }

    fn drain_pending_sources(&mut self) {
        self.drain_pending_sources_with_settings(None);
    }

    fn drain_pending_sources_with_settings(&mut self, requested: Option<DesktopConfig>) {
        if !self.frame.raw_input.is_empty()
            || (self.pending_sources.is_none() && self.pending_catalog.is_none())
            || (self.pending_adoption_failed && requested.is_none())
        {
            return;
        }
        let pending_sources = self.pending_sources;
        let pending_catalog = self.pending_catalog.clone();
        let mut next = requested.unwrap_or_else(|| self.config.clone());
        if let Some(pending) = pending_sources {
            next.english_candidates_enabled = pending.english;
            next.emoji_candidates_enabled = pending.emoji;
        }
        let (base_id, extension_ids) = pending_catalog.clone().unwrap_or_else(|| {
            (
                self.active_base_id.clone(),
                self.active_extension_ids.clone(),
            )
        });
        let prepared = self
            .dictionary_library
            .as_ref()
            .ok_or_else(|| "dictionary library unavailable".to_owned())
            .and_then(|library| {
                library
                    .prepare_selection(&base_id, &extension_ids)
                    .map_err(|error| error.to_string())
            });
        let result = prepared.and_then(|catalog| {
            if pending_sources.is_some() || pending_catalog.is_some() {
                self.engine
                    .as_mut()
                    .ok_or_else(|| "engine is unavailable".to_owned())?
                    .persist()?;
                self.replace_runtime(&mut next, &catalog, &base_id, &extension_ids)?;
            }
            Ok(())
        });
        match result {
            Ok(()) => {
                self.adopt_runtime_options(next);
                self.pending_catalog = None;
                self.pending_sources = None;
                self.pending_adoption_failed = false;
                self.sources.pending_message.clear();
                self.error = None;
                if pending_catalog.is_some() {
                    match self
                        .dictionary_library
                        .as_mut()
                        .unwrap()
                        .save_accepted_selection(&base_id, &extension_ids)
                    {
                        Ok(()) => {
                            self.library_write_disabled = false;
                            self.library_save_pending = false;
                            self.offline_dirty = self.offline_publication.is_some();
                            self.set_learning_write_gate();
                        }
                        Err(error) => {
                            self.library_write_disabled = true;
                            self.library_save_pending = true;
                            self.set_learning_write_gate();
                            self.error = Some(format!("已生效但未保存：{error}"));
                            self.error_status = "libraryError";
                        }
                    }
                }
                if pending_sources.is_some_and(|pending| pending.save) {
                    let error = self.save_settings();
                    if !error.is_empty() {
                        self.sources.pending_message = error.clone();
                    }
                }
            }
            Err(error) => {
                if pending_catalog.is_some() {
                    self.pending_adoption_failed = true;
                } else {
                    self.pending_sources = None;
                }
                self.sources.pending_message = format!("未生效且未保存：{error}");
                self.error = Some(self.sources.pending_message.clone());
                self.error_status = "engineError";
            }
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

    #[cfg(windows)]
    pub fn utility_toolbar_action(&mut self, action: &str, value: &str) -> DesktopSnapshot {
        let Some(engine) = self.engine.as_mut() else {
            return self.current_snapshot();
        };
        if self.input_mode != InputMode::Chinese || !self.config.v_shortcuts_enabled || self.config.input_scheme != "quanpin" {
            return self.snapshot();
        }
        let result = engine.utility_toolbar_action(action, value, |text| {
            self.output.append(text, OutputSource::Direct, false, self.engine_epoch, None, self.ai_output_epoch).is_some()
        });
        match result {
            Ok(frame) => {
                if !self.pending_adoption_failed {
                    self.error = None;
                }
                if !frame.commit.is_empty() {
                    self.pending_commit.clone_from(&frame.commit);
                    self.punctuation.did_commit(&frame.commit);
                    self.invalidate_output_context();
                }
                self.frame = frame;
            }
            Err(message) => {
                self.frame.commit.clear();
                self.error = Some(message);
                self.error_status = "engineError";
            }
        }
        self.current_snapshot()
    }

    fn process_event(&mut self, event: HostEvent) -> DesktopSnapshot {
        #[cfg(windows)]
        if self.frame.utility_toolbar.is_some() {
            if matches!(event, HostEvent::Escape) {
                return self.utility_toolbar_action("close", "");
            }
            self.utility_toolbar_action("close", "");
        }
        if matches!(event, HostEvent::Space | HostEvent::Select(_)) {
            if let Some(engine) = self.engine.as_mut() {
                match engine.current_frame() {
                    Ok(frame) => self.frame = frame,
                    Err(message) => {
                        self.invalidate_output_context();
                        self.error = Some(message);
                        self.error_status = "engineError";
                        return self.current_snapshot();
                    }
                }
            }
        }
        self.frame.commit.clear();
        let history_event_verified = self.verified_workbench_event
            && self.config.workbench_history.enabled
            && !self.config.privacy_mode
            && !self.config.workbench_disable_history;
        if self.frame.raw_input.is_empty() {
            self.composition_verified = self.verified_workbench_event;
            self.history_composition_verified = history_event_verified;
        } else {
            self.composition_verified &= self.verified_workbench_event;
            self.history_composition_verified &= history_event_verified;
        }
        let composition_allowed = !self.require_verified_workbench || self.composition_verified;
        let learning_allowed = self.learning_enabled && composition_allowed;
        if let Some(engine) = self.engine.as_mut() {
            if let Err(error) = engine.set_learning(learning_allowed) {
                self.error = Some(error.message);
                self.error_status = "engineError";
                return self.current_snapshot();
            }
        }
        let selected_index = match event {
            HostEvent::Space => Some(self.frame.highlight),
            HostEvent::Select(index) => Some(index),
            _ => None,
        };
        let candidate = selected_index
            .and_then(|index| index.checked_sub(self.frame.window_start))
            .and_then(|index| self.frame.candidates.get(index as usize))
            .cloned()
            .or_else(|| self.engine.as_ref()?.candidate_slice(self.frame.generation, selected_index?, 1)?.0.pop());
        let candidate_admitted = candidate.as_ref().is_some_and(|candidate| {
            candidate.flags == 0
                && matches!(
                    (candidate.source, candidate.kind),
                    (
                        ffi::abi::LX_CAND_SOURCE_STATIC,
                        ffi::abi::LX_CAND_KIND_SENTENCE
                            | ffi::abi::LX_CAND_KIND_WORD
                            | ffi::abi::LX_CAND_KIND_CHAR
                            | ffi::abi::LX_CAND_KIND_COMPLETION
                    ) | (
                        ffi::abi::LX_CAND_SOURCE_OWNED,
                        ffi::abi::LX_CAND_KIND_SENTENCE
                            | ffi::abi::LX_CAND_KIND_PERSONAL_EXPRESSION
                    )
                )
        });
        let candidate_trusted = candidate_admitted
            && candidate.as_ref().is_some_and(|candidate| {
                candidate.source == ffi::abi::LX_CAND_SOURCE_STATIC
                    && candidate.kind != ffi::abi::LX_CAND_KIND_PERSONAL_EXPRESSION
            });
        let was_navigated = self.selection_navigated;
        let selection_intent = match &event {
            HostEvent::Select(_) => LX_SELECTION_INTENT_EXPLICIT,
            HostEvent::Space if self.selection_navigated => LX_SELECTION_INTENT_EXPLICIT,
            _ => LX_SELECTION_INTENT_PASSIVE,
        };
        let is_navigation = matches!(event, HostEvent::MoveSelection(_));
        let clears_navigation = matches!(
            event,
            HostEvent::MovePage(_)
                | HostEvent::Char(_)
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
        if let Some(engine) = self.engine.as_mut() {
            match event {
                HostEvent::MoveSelection(_) => engine.freeze_pending_l2(),
                HostEvent::MovePage(_) => engine.invalidate_l2(),
                _ => {}
            }
        }
        #[cfg(windows)]
        let (use_utilities, date_query, calculator, toolbar_shortcut) = {
            let raw = self.frame.raw_input.as_str();
            let is_date_query = |value: &str| matches!(value, "rq" | "riqi" | "sj" | "shijian" | "xingqi");
            let date_query = self.config.date_time_candidates_enabled && match event {
                HostEvent::Char(ch) if raw.len() < 7 => {
                    let mut next = String::from(raw);
                    next.push(char::from(ch));
                    is_date_query(&next)
                }
                HostEvent::Backspace => raw.char_indices().next_back().is_some_and(|(end, _)| is_date_query(&raw[..end])),
                _ => false,
            };
            let calculator = (matches!(event, HostEvent::Char(ch) if self.calculator_accepts(char::from(ch)))
                || raw.as_bytes().get(1).is_some_and(|first| raw.starts_with('v') && (first.is_ascii_digit() || matches!(first, b'(' | b'+' | b'-' | b'.'))))
                && self.config.input_scheme == "quanpin";
            let has_utilities = self.frame.candidates.iter().any(|candidate| candidate.kind == ffi::abi::LX_CAND_KIND_UTILITY);
            let toolbar_shortcut = matches!(event, HostEvent::Space) && self.toolbar_shortcut();
            let use_utilities = self.input_mode == InputMode::Chinese
                && (date_query || calculator || has_utilities || is_date_query(raw) || toolbar_shortcut);
            (use_utilities, date_query, calculator, toolbar_shortcut)
        };
        // Stage Core's segmented counters; consume only after exact output readback.
        let statistics_day = if self.composition_verified && learning_allowed {
            FfiHost::local_statistics_day()
        } else {
            0
        };
        if statistics_day != 0 {
            if let Some(engine) = self.engine.as_mut() {
                engine.begin_statistics_commit(statistics_day);
            }
        }
        let mut utility_commit = None;
        let mut statistics_generation = None;
        let result = match self.engine.as_mut() {
            #[cfg(windows)]
            Some(engine) if use_utilities => engine.process_utility(
                event, selection_intent,
                (self.config.date_time_candidates_enabled, self.config.v_shortcuts_enabled),
                date_query,
                |text| {
                    let appended = self.output.append(text, OutputSource::Direct, false, self.engine_epoch, None, self.ai_output_epoch).is_some();
                    if appended { utility_commit = Some(text.to_owned()); }
                    appended
                },
            ),
            Some(engine) => engine.process(event, selection_intent),
            None => return self.current_snapshot(),
        };
        if let Some(text) = &utility_commit {
            self.pending_commit.clone_from(text);
            self.punctuation.did_commit(&self.pending_commit);
            self.invalidate_output_context();
        }
        let schedule_l2 = matches!(
            event,
            HostEvent::Char(_) | HostEvent::Backspace | HostEvent::Space
        );
        #[cfg(windows)]
        let schedule_l2 = schedule_l2 && !calculator && !toolbar_shortcut;
        let schedule_l2 = schedule_l2 && !self.frame.auxiliary_active
            && !matches!(event, HostEvent::Char(byte) if byte == self.config.auxiliary.trigger_byte());
        let l2_input = match event {
            HostEvent::Char(_) => Some((KEY_INPUT_KIND, 1)),
            HostEvent::Backspace => Some((DELETE_INPUT_KIND, 1)),
            HostEvent::Space => Some((KEY_INPUT_KIND, 2)),
            _ => None,
        };
        match result {
            Ok(mut frame) => {
                if !self.pending_adoption_failed {
                    self.error = None;
                }
                // Only a revoked projection republishes the same composition on selection.
                let refresh = selected_index.is_some() && had_candidates
                    && !frame.raw_input.is_empty() && frame.generation == self.frame.generation
                    && frame.commit.is_empty() && utility_commit.is_none()
                    && !self.frame.auxiliary_active;
                // Date queries can forward ordinary selections through the utility protocol.
                #[cfg(windows)]
                let refresh = refresh && !calculator && !toolbar_shortcut;
                if refresh {
                    self.selection_navigated = was_navigated;
                } else if is_navigation {
                    self.selection_navigated = had_candidates && !frame.candidates.is_empty()
                        && (was_navigated || frame.highlight != self.frame.highlight);
                }
                if let Some(text) = utility_commit {
                    frame.commit = text;
                } else if !frame.commit.is_empty() {
                    let formatted = candidate_admitted.then(|| self.format_owned_commit(&frame.commit)).flatten();
                    let unchanged = formatted.is_none();
                    if let Some(formatted) = formatted {
                        frame.commit = formatted;
                    }
                    self.pending_commit = frame.commit.clone();
                    let trusted = unchanged && candidate_trusted && self.partial_output_trusted && composition_allowed;
                    let source = if trusted {
                        OutputSource::L1Candidate
                    } else if selected_index.is_some() {
                        OutputSource::UnverifiedCandidate
                    } else {
                        OutputSource::Raw
                    };
                    let receipt = self.output.append(
                        &frame.commit,
                        source,
                        trusted,
                        self.engine_epoch,
                        Some(frame.generation),
                        self.ai_output_epoch,
                    );
                    let recorded = receipt.is_some();
                    #[cfg(windows)]
                    if recorded && trusted {
                        self.invalidate_voice(self.engine.as_ref().map_or(0, FfiHost::now_ms));
                    }
                    let verified = receipt.as_ref().is_some_and(|receipt| {
                        receipt.field_scope != 0 && self.output.readback(receipt, &frame.commit)
                    });
                    if let Some(engine) = self.engine.as_mut() {
                        if let Err(message) = engine.finish_selection(verified) {
                            self.error = Some(message);
                            self.error_status = "engineError";
                        }
                    }
                    if verified {
                        statistics_generation = Some(frame.generation);
                    }
                    if trusted && verified && self.history_composition_verified && !self.learning_write_disabled {
                        if let (Some(history), Ok(now)) = (self.history.as_mut(), history_time()) {
                            history.enqueue(&frame.commit, now, self.config.workbench_history);
                        }
                    }
                    if unchanged && candidate_admitted && composition_allowed && self.partial_expression_admitted && verified {
                        if let (true, Some(engine), Some(receipt)) = (learning_allowed, self.engine.as_mut(), receipt) {
                            if let Err(message) = engine.observe_expression_output(
                                receipt.id,
                                frame.generation,
                                receipt.field_scope,
                            ) {
                                self.output.invalidate();
                                self.error = Some(message);
                                self.error_status = "engineError";
                            }
                        }
                    } else {
                        self.invalidate_output_context();
                    }
                    if !recorded {
                        self.error = Some("native output capacity exhausted".to_owned());
                        self.error_status = "engineError";
                    }
                } else if !refresh && selected_index.is_some() && !frame.raw_input.is_empty() {
                    self.partial_output_trusted &= candidate_trusted;
                    self.partial_expression_admitted &= candidate_admitted;
                } else if matches!(event, HostEvent::Backspace)
                    && self
                        .frame
                        .preedit
                        .iter()
                        .any(|item| item.kind == ffi::abi::LX_PREEDIT_KIND_COMMITTED)
                {
                    self.partial_output_trusted = false;
                    self.partial_expression_admitted = false;
                }
                if frame.raw_input.is_empty() {
                    self.partial_output_trusted = true;
                    self.partial_expression_admitted = true;
                }
                self.frame = frame;
                if !refresh && schedule_l2 && composition_allowed && self.ai_workbench_allowed() {
                    if let Some((kind, arg0)) = l2_input {
                        if let Some(engine) = self.engine.as_mut() {
                            if let Err(message) = engine.refresh_l2_input_scope() {
                                self.error = Some(message);
                                self.error_status = "aiError";
                            } else if let Err(message) =
                                engine.process_l2_input(kind, arg0, self.frame.generation)
                            {
                                self.error = Some(message);
                                self.error_status = "aiError";
                            }
                        }
                    }
                }
            }
            Err(message) => {
                self.invalidate_output_context();
                if is_navigation {
                    self.selection_navigated = false;
                }
                self.error = Some(message);
                self.error_status = "engineError";
            }
        }
        if statistics_day != 0 {
            if let Some(engine) = self.engine.as_mut() {
                engine.finish_statistics_commit(statistics_generation);
                if !self.frame.raw_input.is_empty() {
                    engine.record_visible_english(statistics_day, &self.frame);
                }
            }
        }
        self.drain_pending_sources();
        if let Err(error) = self.apply_pending_page_size() {
            self.error = Some(error);
            self.error_status = "engineError";
        }
        self.current_snapshot()
    }

    fn current_snapshot(&self) -> DesktopSnapshot {
        let mut snapshot = self.frame.clone();
        snapshot.live_page_size = self.deferred_live_page_size.unwrap_or(self.config.page_size);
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
    let offset = u32::from(value.as_bytes()[0].checked_sub(b'1')?);
    let index = window_start.checked_add(offset)?;
    ((offset as usize) < candidate_count).then_some(HostEvent::Select(index))
}

#[cfg(test)]
mod tests {
    use super::{AiSettingsUpdate, ConfigStore, DesktopConfig, WindowsHost};
    use crate::ai::{ProviderPreference, SecretUpdate};
    use std::fs;

    fn local_settings(host: &WindowsHost) -> AiSettingsUpdate {
        let view = host.ai_preferences();
        AiSettingsUpdate {
            master_enabled: true,
            l2_enabled: true,
            l3_auto_consent: false,
            provider: ProviderPreference::Local,
            replacement_slots: view.replacement_slots,
            local_endpoint: view.local_endpoint,
            local_model: view.local_model,
            cloud_endpoint: view.cloud_endpoint,
            cloud_model: view.cloud_model,
            response_speed: view.response_speed,
            cloud_consent: view.cloud_consent,
            cloud_key: SecretUpdate::Keep,
        }
    }

    #[test]
    fn repeated_candidate_rejected_by_output_does_not_learn_twice() {
        let (mut host, root) = lookup_host("receipt-capacity");
        let first = host.select_verified_workbench_candidate(0);
        assert_eq!(first.commit, "你");
        assert_eq!(host.learning_statistics().statistics.tick, 1);
        let document = host.output_snapshot();
        host.output.exhaust_receipts();
        for key in b"ni" {
            host.process_event(super::HostEvent::Char(*key));
        }
        host.select_verified_workbench_candidate(0);
        assert_eq!(host.output_snapshot().text, document.text);
        assert_eq!(host.output_snapshot().revision, document.revision);
        let tick = host.learning_statistics().statistics.tick;
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(tick, 1);
    }

    #[test]
    fn page_change_alone_does_not_make_space_explicit() {
        let (mut host, root) = lookup_host_with_input("passive-page", "hao",
            Some("好\thao\t300\n豪\thao\t200\n浩\thao\t100\n号\thao\t90\n耗\thao\t80\n皓\thao\t70\n"),
            DesktopConfig { page_size: 3, ..DesktopConfig::default() });
        assert!(host.move_page(1).window_start > 0);
        host.process_event(super::HostEvent::Space);
        let intent = host.engine.as_ref().unwrap().last_selection_intent;
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(intent, Some(ffi::LX_SELECTION_INTENT_PASSIVE));
    }

    #[test]
    fn persisted_selection_threshold_defaults_resets_and_reopens() {
        let root = std::env::temp_dir().join(format!("lingxi-settings-threshold-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let path = root.join("config.json");
        let store = ConfigStore::at(path.clone());
        for value in ["{}", r#"{"selection_threshold":5}"#, r#"{"selection_threshold":-1}"#,
                      r#"{"selection_threshold":null}"#, r#"{"selection_threshold":"1"}"#] {
            fs::write(&path, value).unwrap();
            assert_eq!(store.load().unwrap().selection_threshold, 2);
        }
        for value in 0..=4 {
            store.save(&DesktopConfig { selection_threshold: value, ..DesktopConfig::default() }).unwrap();
            assert_eq!(ConfigStore::at(path.clone()).load().unwrap().selection_threshold, value);
        }
        store.save(&DesktopConfig::default()).unwrap();
        assert_eq!(store.load().unwrap().selection_threshold, 2);
        fs::remove_dir_all(root).unwrap();
    }

    fn lookup_host(case: &str) -> (WindowsHost, std::path::PathBuf) {
        lookup_host_with_input(case, "ni", None, DesktopConfig::default())
    }

    fn lookup_host_with_input(
        case: &str, keys: &str, dictionary: Option<&str>, config: DesktopConfig,
    ) -> (WindowsHost, std::path::PathBuf) {
        use super::{InputPhase, WindowInput};
        let root = std::env::temp_dir().join(format!("lingxi-lookup-{case}-{}", std::process::id()));
        let mut resources = crate::test_resources::resources();
        if let Some(rows) = dictionary {
            fs::create_dir_all(&root).unwrap();
            resources.base = root.join("base.lx");
            dict::Dictionary::parse_tsv(rows).unwrap().save(&resources.base, 1).unwrap();
        }
        let mut host = WindowsHost::create(
            config,
            super::HostPaths {
                resources,
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        );
        host.configure_ai(local_settings(&host)).unwrap();
        // Wake deadlines are absolute. Slow dictionary loads must not consume the next wake.
        let now = host.ai_now_ms();
        host.engine.as_mut().unwrap().set_test_time(now);
        host.process_verified_workbench_input(WindowInput {
            phase: InputPhase::Text, logical_key: String::new(), decoded_text: keys.into(), ctrl: false,
            shift: false, alt: false, meta: false, caps_lock: false, alt_gr: false, repeat: false,
        });
        (host, root)
    }

    #[test]
    fn expanded_slices_commit_beyond_the_first_window() {
        let rows = "你尼拟泥逆倪妮腻昵匿霓溺旎睨呢鲵祢坭铌怩麑蜺猊伲儗暱薿惄慝胒苨狔檷婗棿濔抳眤孨屔柅氼堄郳輗麛".chars()
            .enumerate().map(|(i, ch)| format!("{ch}\tni\t{}\n", 9000 - i)).collect::<String>();
        let (mut host, root) = lookup_host_with_input("grid", "ni", Some(&rows), DesktopConfig::default());
        let baseline = host.snapshot();
        assert_eq!(host.candidate_text_key("=").as_deref(), Some("pagedown"));
        assert_eq!(host.candidate_text_key("[").as_deref(), Some("pageup"));
        assert_eq!(host.candidate_text_key("0").as_deref(), Some("0"));
        assert!(baseline.has_more);
        host.set_candidates_expanded(baseline.generation, true);
        let first = host.local_candidates(baseline.generation, 0, 40).unwrap();
        assert_eq!(first.candidates.len(), 40);
        assert!(first.has_more);
        let tail = host.local_candidates(baseline.generation, 40, 40).unwrap();
        assert_ne!(tail.candidates[0].text, first.candidates[0].text);
        assert!(host.local_candidates(baseline.generation + 1, 0, 40).is_none());
        host.navigate_candidates(baseline.generation);
        let selected = host.select_local_candidate(baseline.generation, 40, true);
        assert_eq!(selected.commit, tail.candidates[0].text);
        host.select_local_candidate(baseline.generation, 40, true);
        assert_eq!(host.output_snapshot().text, tail.candidates[0].text);
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn promoted_first_rejects_old_view_and_wrong_publication_before_current_commit() {
        let rows = "好\thao\t8000\n号\thao\t2000\n好好好\thao hao hao\t9000\n好好号\thao hao hao\t8000\n";
        let (mut host, root) = lookup_host_with_input("promoted-release", "haohaohao", Some(rows), DesktopConfig::default());
        let generation = host.snapshot().generation;
        host.set_l2_first_row_count(generation, 2).unwrap();
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        install_test_promotion(&mut host, "好好号", ["hao"; 3]);
        let pressed = host.promoted_candidate_token().unwrap();
        host.set_candidates_expanded(generation, true);
        assert!(host.promoted_candidate_token().is_none());
        host.set_candidates_expanded(generation, false);
        let current = host.promoted_candidate_token().unwrap();
        assert_ne!(pressed, current);
        assert!(host.select_promoted_candidate(&pressed, generation).commit.is_empty());
        assert!(host.select_promoted_candidate(&format!("{current}0"), generation).commit.is_empty());
        assert!(host.select_promoted_candidate(&current, generation + 1).commit.is_empty());
        assert!(host.output_snapshot().text.is_empty());
        assert_eq!(host.select_promoted_candidate(&current, generation).commit, "好好号");
        assert!(host.select_promoted_candidate(&current, generation).commit.is_empty());
        assert_eq!(host.output_snapshot().text, "好好号");
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn expanded_local_selection_uses_original_order_after_promotion() {
        let rows = "好\thao\t8000\n号\thao\t2000\n好好好\thao hao hao\t9000\n好好号\thao hao hao\t8000\n";
        let (mut host, root) = lookup_host_with_input("grid-promotion", "haohaohao", Some(rows), DesktopConfig::default());
        let baseline = host.snapshot();
        host.set_l2_first_row_count(baseline.generation, 2).unwrap();
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        host.set_candidates_expanded(baseline.generation, true);
        install_test_promotion(&mut host, "好好号", ["hao"; 3]);
        assert!(!host.l2_promotion_installed());
        let local = host.local_candidates(baseline.generation, 0, 40).unwrap();
        assert_eq!(local.candidates[0].text, baseline.candidates[0].text);
        let selected = host.select_local_candidate(baseline.generation, 0, true);
        assert_eq!(selected.commit, baseline.candidates[0].text);
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn live_page_size_follows_the_engine_through_saves_slices_and_space() {
        let rows = "你尼拟泥逆倪妮腻昵".chars().enumerate()
            .map(|(i, ch)| format!("{ch}\tni\t{}\n", 9000 - i)).collect::<String>();
        let (mut host, root) = lookup_host_with_input("live-page", "ni", Some(&rows), DesktopConfig::default());
        let before = host.move_selection(6);
        assert_eq!(before.candidates.len(), 8);
        assert_eq!(before.highlight, 6);
        let original = host.local_candidates(before.generation, 0, 40).unwrap();
        // Installed emoji and English resources may add entries to the nine dictionary rows.
        assert_eq!(original.candidates.iter().filter(|item| item.source == 0).count(), 9);
        for size in [5, 7, 8, 5] {
            let mut settings = host.settings();
            settings.page_size = size;
            let saved = host.apply_settings(settings);
            assert_eq!(saved.persistence_error, "");
            assert_eq!(saved.settings.page_size, size);
            assert_eq!(saved.snapshot, before);
            let slice = host.local_candidates(before.generation, 0, 40).unwrap();
            assert_eq!(slice.live_page_size, 8);
            assert_eq!(slice.candidates, original.candidates);
        }
        let mut settings = host.settings();
        settings.page_size = 6;
        let store = host.config_store.take();
        let failed = host.apply_settings(settings);
        host.config_store = store;
        assert!(failed.persistence_error.starts_with("保存失败"));
        assert_eq!(failed.settings.page_size, 5);
        assert_eq!(failed.snapshot, before);

        let press = |host: &mut WindowsHost, key: &str| host.process_key(crate::types::DesktopKey {
            key: key.into(), text: key.into(), shift: false, ctrl: false, alt: false,
        });
        let committed = press(&mut host, "Space");
        assert_eq!(committed.commit, before.candidates[6].text);
        assert_eq!(host.consume_commit(), committed.commit);
        assert!(host.consume_commit().is_empty());
        assert_eq!(committed.live_page_size, 5);
        press(&mut host, "n");
        let next = press(&mut host, "i");
        assert_eq!(next.candidates.len(), 5);
        let mut settings = host.settings();
        settings.page_size = 8;
        assert_eq!(host.apply_settings(settings).snapshot, next);
        assert_eq!(host.local_candidates(next.generation, 0, 40).unwrap().live_page_size, 5);
        assert_eq!(press(&mut host, "Escape").live_page_size, 8);
        let mut settings = host.settings();
        settings.page_size = 6;
        assert_eq!(host.apply_settings(settings).snapshot.live_page_size, 6);
        press(&mut host, "n");
        assert_eq!(press(&mut host, "i").candidates.len(), 6);
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn candidate_counts_preserve_composition_until_idle() {
        let (mut host, root) = lookup_host_with_input(
            "candidate-counts", "nihao", None, DesktopConfig::default(),
        );
        let mut frame = host.snapshot();
        loop {
            if let Some(index) = frame.candidates.iter().position(|c| c.text == "你" && c.key_span == 2) {
                frame = host.select_verified_workbench_candidate(frame.window_start + index as u32);
                break;
            }
            assert!(frame.has_more);
            frame = host.move_page(1);
        }
        assert!(frame.preedit.iter().any(|segment| segment.text == "你"));
        let before = host.move_selection(1);
        assert_ne!(before.highlight, 0);
        let mut settings = host.settings();
        settings.page_size = 5;
        let result = host.apply_settings(settings);
        assert_eq!(result.persistence_error, "");
        assert_eq!(host.set_candidate_slots(1).unwrap(), None);
        assert_eq!(host.settings().page_size, 5);
        assert_eq!(host.frame.raw_input, before.raw_input);
        assert_eq!(host.frame.preedit, before.preedit);
        assert_eq!(host.frame.highlight, before.highlight);
        let selected = &before.candidates[(before.highlight - before.window_start) as usize].text;
        let committed = host.select_verified_workbench_candidate(before.highlight);
        assert_eq!(committed.commit, format!("你{selected}"));
        assert!(host.frame.raw_input.is_empty());
        let applied = host.engine.as_ref().unwrap().reconcile_settings(&host.config).unwrap();
        assert_eq!(applied.page_size, 5);
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn revoked_projection_preserves_ordinary_choice() {
        verify_revoked_projection("ordinary");
    }

    #[test]
    fn revoked_projection_preserves_marked_intent() {
        verify_revoked_projection("promoted");
    }

    #[test]
    fn revoked_projection_refreshes_punctuation_without_error() {
        verify_revoked_projection("punctuation");
    }

    #[cfg(windows)]
    #[test]
    fn revoked_projection_preserves_ordinary_choice_through_utilities() {
        let config = DesktopConfig {
            input_scheme: "xiaohe".into(),
            date_time_candidates_enabled: false,
            ..DesktopConfig::default()
        };
        let rows = "吸\txi\t8000\n细\txi\t2000\n能\tneng\t8000\n器\tqi\t8000\n气\tqi\t2000\n吸能器\txi neng qi\t9000\n细能器\txi neng qi\t8000\n";
        let (host, root) = lookup_host_with_input("xingqi", "xingqi", Some(rows), config);
        let settings = host.engine.as_ref().unwrap().reconcile_settings(&host.config).unwrap();
        assert_eq!(settings.input_scheme, "xiaohe");
        assert!(!settings.date_time_candidates_enabled);
        assert_eq!(host.frame.raw_input, "xingqi");
        verify_projection_selection("ordinary", host, root, "细能器", ["xi", "neng", "qi"]);
    }

    #[test]
    fn expanded_overlay_stays_retired_after_revocation() {
        let rows = "好\thao\t8000\n号\thao\t2000\n好好好\thao hao hao\t9000\n好好号\thao hao hao\t8000\n";
        let (mut host, root) = lookup_host_with_input("grid-revoke", "haohaohao", Some(rows), DesktopConfig::default());
        let baseline = host.snapshot();
        let generation = baseline.generation;
        host.set_l2_first_row_count(generation, 2).unwrap();
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        deliver_test_candidate(&mut host, "号号号", ["hao"; 3], false);
        let token = host.l2_overlay().unwrap().token_ids[0];
        host.set_candidates_expanded(generation, true);
        assert!(host.l2_overlay().is_none());
        assert!(host.select_l2_candidate(token, generation).is_err());
        let mut settings = local_settings(&host);
        settings.l2_enabled = false;
        host.configure_ai(settings).unwrap();
        host.set_candidates_expanded(generation, false);
        assert!(host.l2_overlay().is_none());
        assert!(host.select_l2_candidate(token, generation).is_err());
        assert!(host.output_snapshot().text.is_empty());
        assert_eq!(host.select_verified_workbench_candidate(0).commit, baseline.candidates[0].text);
        drop(host);
        fs::remove_dir_all(root).unwrap();
    }

    fn install_test_promotion(host: &mut WindowsHost, text: &str, syllables: [&str; 3]) {
        let shown = deliver_test_candidate(host, text, syllables, true);
        assert!(host.engine.as_ref().unwrap().l2_promotion_installed());
        assert_eq!(host.l2_marked_indices(), [1]);
        assert_eq!(shown.candidates[1].text, text);
    }

    fn deliver_test_candidate(host: &mut WindowsHost, text: &str, syllables: [&str; 3], promote: bool) -> super::DesktopSnapshot {
        use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, ValidatedL2Candidate};
        let stamp = host.pending_l2_request().unwrap().stamp;
        let mut claim = L2CandidateClaim {
            text: text.into(), typed_syllables: syllables.map(String::from).into(),
            normalized_syllables: syllables.map(String::from).into(), continuation_syllables: vec![],
            key_span: stamp.remaining_key_span, proof_digest: [0; 32], proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
        let payload = ffi::ai_wire::l2_codec::encode_l2_result(&ai::L2Result {
            schema_version: 1, request: stamp.clone(), associations: vec![], sentence_candidate: None,
            replacement_candidates: vec![ValidatedL2Candidate::from_wire(claim).unwrap()],
            decision: promote.then(|| ai::DecisionClaim {
                action: ai::DECISION_ACTION_PROMOTE, target: text.into(), pinyin: syllables.join(" "),
                span: Some(stamp.remaining_key_span), quote: String::new(), model_confidence_bits: 1.0_f32.to_bits(),
            }),
        }).unwrap();
        host.deliver_l2_result(&payload, host.ai_now_ms()).unwrap()
    }

    fn verify_revoked_projection(case: &str) {
        // Full static words make a real L1 commit eligible for trusted output.
        let rows = "好\thao\t8000\n号\thao\t2000\n好好好\thao hao hao\t9000\n好好号\thao hao hao\t8000\n";
        let (host, root) = lookup_host_with_input(case, "haohaohao", Some(rows), DesktopConfig::default());
        verify_projection_selection(case, host, root, "好好号", ["hao"; 3]);
    }

    fn verify_projection_selection(
        case: &str, mut host: WindowsHost, root: std::path::PathBuf, text: &str, syllables: [&str; 3],
    ) {
        use super::{InputPhase, WindowInput};
        let baseline = host.snapshot();
        host.set_l2_first_row_count(baseline.generation, 2).unwrap();
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        install_test_promotion(&mut host, text, syllables);
        let input = |phase, key: &str, text: &str| WindowInput {
            phase, logical_key: key.into(), decoded_text: text.into(), ctrl: false,
            shift: false, alt: false, meta: false, caps_lock: false, alt_gr: false, repeat: false,
        };
        let punctuation = case == "punctuation";
        let ordinary = case == "ordinary";
        if punctuation {
            let (_, wake, _) = host.pending_l2_wake().unwrap();
            host.engine.as_mut().unwrap().set_test_time(wake);
            host.fire_l2_wake(host.ai_now_ms()).unwrap();
        } else {
            for key in if ordinary { &["ArrowRight", "ArrowLeft"][..] } else { &["ArrowRight"][..] } {
                host.process_verified_workbench_input(input(InputPhase::KeyDown, key, ""));
                host.process_verified_workbench_input(input(InputPhase::KeyUp, key, ""));
            }
            assert!(host.selection_navigated);
            assert_eq!(host.frame.highlight, u32::from(!ordinary));
            let mut settings = local_settings(&host);
            settings.l2_enabled = false;
            host.configure_ai(settings).unwrap();
        }
        assert!(!host.l2_promotion_installed());
        let expected = baseline.candidates[usize::from(!ordinary && !punctuation)].text.clone();
        let generation = host.frame.generation;
        let key = if punctuation { "," } else { " " };
        let refreshed = host.process_verified_workbench_input(input(InputPhase::Text, key, key));
        let partial = (host.partial_output_trusted, host.partial_expression_admitted);
        assert!(host.output_snapshot().text.is_empty());
        assert_eq!(refreshed.generation, generation);
        assert!(refreshed.commit.is_empty());
        let visible = &refreshed.candidates[(refreshed.highlight - refreshed.window_start) as usize].text;
        assert_eq!(visible, &expected);
        let committed = host.process_verified_workbench_input(input(InputPhase::Text, " ", " "));
        let intent = host.engine.as_ref().unwrap().last_selection_intent;
        let output = host.output_snapshot();
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert!(refreshed.error.is_empty(), "{} {}", refreshed.status, refreshed.error);
        assert!(committed.error.is_empty(), "{}", committed.error);
        assert_eq!(&output.text, visible);
        assert_eq!(&committed.commit, visible);
        assert_eq!(intent, Some(if punctuation { ffi::LX_SELECTION_INTENT_PASSIVE } else { ffi::LX_SELECTION_INTENT_EXPLICIT }));
        assert_eq!(partial, (true, true));
        assert!(output.spans[0].trusted);
    }

    #[test]
    fn reused_lookup_defers_follow_up_until_completion() {
        let (mut host, root) = lookup_host("deferred");
        let generation = host.snapshot().generation;
        host.set_l2_first_row_count(generation, 2).unwrap();
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        let original = host.pending_l2_request().unwrap();
        let follow_up = host.pending_l2_wake().unwrap();
        assert_eq!(host.manual_l2().unwrap(), 2);
        assert!(host.pending_l2_wake().is_none());
        host.engine.as_mut().unwrap().set_test_time(follow_up.1);
        let _ = host.fire_l2_wake(host.ai_now_ms());
        let pending = host.pending_l2_request().map(|r| r.request_id);
        let payload = ffi::ai_wire::l2_codec::encode_l2_result(&ai::L2Result {
            schema_version: 1, request: original.stamp.clone(), replacement_candidates: vec![],
            associations: vec![], sentence_candidate: None, decision: None,
        }).unwrap();
        host.deliver_l2_result(&payload, host.ai_now_ms()).unwrap();
        let wake = host.pending_l2_wake();
        let replayed = host.fire_l2_wake(host.ai_now_ms()).is_ok();
        let replacement = host.pending_l2_request().map(|r| r.request_id);
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(pending, Some(original.request_id));
        assert_eq!(wake, Some(follow_up));
        assert!(replayed);
        assert!(replacement.is_some_and(|id| id != original.request_id));
    }

    #[test]
    fn rejected_lookup_start_releases_only_its_unstarted_request() {
        let (mut host, root) = lookup_host("rejected");
        assert_eq!(host.manual_l2().unwrap(), 1);
        let original = host.pending_l2_request().unwrap();
        let before = host.ai_admission_identity().output_epoch;
        assert!(host.close_ai_admission());
        assert_ne!(before, host.ai_admission_identity().output_epoch);
        host.release_unstarted_l2_request(original.request_id);
        let retry = host.manual_l2().unwrap();
        let replacement = host.pending_l2_request().unwrap();
        host.release_unstarted_l2_request(original.request_id);
        let current = host.pending_l2_request();
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(retry, 1);
        assert_ne!(replacement.request_id, original.request_id);
        assert_eq!(current, Some(replacement));
    }

    #[test]
    fn verified_lookup_reuses_automatic_request() {
        use super::{InputPhase, WindowInput};
        let (mut host, root) = lookup_host("automatic");
        let event = |phase, key: &str, ctrl| WindowInput {
            phase, logical_key: key.into(), decoded_text: String::new(), ctrl,
            shift: false, alt: false, meta: false, caps_lock: false, alt_gr: false, repeat: false,
        };
        let (_, deadline, _) = host.pending_l2_wake().unwrap();
        host.engine.as_mut().unwrap().set_test_time(deadline);
        host.fire_l2_wake(host.ai_now_ms()).unwrap();
        let request = host.pending_l2_request().unwrap();
        for input in [
            event(InputPhase::KeyDown, "ControlLeft", true),
            event(InputPhase::KeyDown, "Slash", true),
            event(InputPhase::KeyUp, "Slash", true),
            event(InputPhase::KeyUp, "ControlLeft", false),
        ] {
            host.process_verified_workbench_input(input);
        }
        let action = host.manual_l2().unwrap();
        let pending = host.pending_l2_request();
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!(action, 2);
        assert_eq!(pending, Some(request));
    }

    #[test]
    fn cloud_check_immediately_accepts_saved_deepseek_model() {
        for (address, expected) in [
            ("https://api.deepseek.com", "deepseek-flash"),
            ("https://gateway.example/v1", "deepseek-chat"),
        ] {
            let root = std::env::temp_dir().join(format!("lingxi-check-model-{}", std::process::id()));
            let path = root.join("config.json");
            let store = ConfigStore::at(path.clone());
            let mut host = WindowsHost::failed(DesktopConfig::default(), Some(store.clone()), "test", String::new());
            let mut next = local_settings(&host);
            next.cloud_endpoint = address.into();
            next.cloud_model = "deepseek-chat".into();
            let saved = host.configure_ai(next).unwrap();
            let check = host.validate_cloud_check();
            let json: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
            let loaded = store.load_ai().unwrap();
            fs::remove_dir_all(root).unwrap();
            assert_eq!(check, Ok(()));
            assert_eq!(saved.cloud_model, expected);
            assert_eq!(json["cloudModel"], expected);
            assert_eq!(loaded.cloud_model, expected);
        }
    }

    #[test]
    fn failed_switch_to_cloud_keeps_admission_closed_across_input_until_reload() {
        let root = std::env::temp_dir().join(format!("lingxi-switch-cloud-{}", std::process::id()));
        let path = root.join("config.json");
        let backup = root.join("backup");
        let mut host = WindowsHost::create(
            DesktopConfig::default(),
            super::HostPaths {
                resources: crate::test_resources::resources(),
                learning_dir: root.join("learning"),
                config: ConfigStore::at(path.clone()),
            },
        );
        host.configure_ai(local_settings(&host)).unwrap();
        assert!(host.ai_admission_open && host.validate_cloud_check().is_ok());
        fs::rename(&path, &backup).unwrap();
        fs::create_dir(&path).unwrap();
        let mut switch = local_settings(&host);
        switch.provider = ProviderPreference::Cloud;
        assert!(host.configure_ai(switch).unwrap_err().starts_with("AI settings were not saved:"));
        assert_eq!(host.ai_preferences().provider, ProviderPreference::Local);
        assert!(!host.ai_admission_open);
        let type_key = |host: &mut WindowsHost, text: &str| {
            host.process_key(crate::types::DesktopKey {
                key: text.into(),
                text: text.into(),
                ..Default::default()
            });
            host.ai_admission_open
        };
        let after_switch = type_key(&mut host, "n");
        let mut local = local_settings(&host);
        local.local_model = "unsaved-local-model".into();
        assert!(host.configure_ai(local).unwrap_err().starts_with("AI settings were not saved:"));
        let after_local = type_key(&mut host, "i");
        assert!(!host.reload_config().persistence_error.is_empty());
        let after_reload = type_key(&mut host, "h");
        fs::remove_dir(&path).unwrap();
        fs::rename(backup, &path).unwrap();
        assert!(host.validate_cloud_check().is_err());
        let reloaded = host.reload_config();
        assert!(reloaded.persistence_error.is_empty(), "{reloaded:?}");
        assert!(host.ai_admission_open && host.validate_cloud_check().is_ok());
        drop(host);
        fs::remove_dir_all(root).unwrap();
        assert_eq!([after_switch, after_local, after_reload], [false; 3]);
    }

    #[test]
    fn cloud_check_pauses_only_cloud_when_local_save_cannot_finish() {
        struct FailedWait;
        impl crate::ai::AiRequestCancellation for FailedWait {
            fn cancel(&self) -> Result<(), String> {
                Ok(())
            }

            fn wait_for_completion(&self) -> Result<(), String> {
                Err("wait failed".into())
            }
        }

        for reason in [
            "wait failed",
            "AI configuration revision exhausted",
            "AI output revision exhausted",
            "configuration path is unavailable",
        ] {
            let root = std::env::temp_dir().join(format!("lingxi-check-early-{}", std::process::id()));
            let store = ConfigStore::at(root.join("config.json"));
            let mut host = WindowsHost::failed(DesktopConfig::default(), Some(store), "test", String::new());
            host.configure_ai(local_settings(&host)).unwrap();
            assert!(host.validate_cloud_check().is_ok() && host.ai_admission_open);
            match reason {
                "wait failed" => {
                    host.register_ai_cancellation(Box::new(FailedWait)).unwrap();
                }
                "AI configuration revision exhausted" => host.ai_config_revision = u64::MAX,
                "AI output revision exhausted" => host.ai_output_epoch = u64::MAX,
                _ => host.config_store = None,
            }
            let mut next = local_settings(&host);
            next.cloud_model = "other-model".into();
            let error = host.configure_ai(next).err();
            let check = host.validate_cloud_check();
            fs::remove_dir_all(root).unwrap();
            assert_eq!(error.as_deref(), Some(reason));
            assert_eq!(check, Err("云端发送已暂停，请先核对并保存设置。"), "{reason}");
            assert!(host.ai_admission_open, "{reason}");
        }
    }

    #[test]
    fn cloud_check_pauses_only_cloud_on_local_save_failure() {
        let root = std::env::temp_dir().join(format!("lingxi-check-save-{}", std::process::id()));
        let path = root.join("config.json");
        let store = ConfigStore::at(path.clone());
        let mut host = WindowsHost::failed(DesktopConfig::default(), Some(store), "test", String::new());
        let mut initial = local_settings(&host);
        initial.cloud_key = SecretUpdate::Replace("fixture-key".into());
        host.configure_ai(initial).unwrap();
        let mut invalid = local_settings(&host);
        invalid.cloud_key = SecretUpdate::Replace("wrong format".into());
        assert!(host.configure_ai(invalid).is_err());
        assert!(host.validate_cloud_check().is_ok() && host.ai_admission_open);
        for replace in [true, false] {
            let mut next = local_settings(&host);
            if replace {
                next.cloud_key = SecretUpdate::Replace("fixture-other".into());
            } else {
                next.cloud_model = "other-model".into();
            }
            let backup = root.join("backup");
            fs::rename(&path, &backup).unwrap();
            fs::create_dir(&path).unwrap();
            assert!(host.configure_ai(next.clone()).is_err());
            fs::remove_dir(&path).unwrap();
            fs::rename(backup, &path).unwrap();
            assert!(host.validate_cloud_check().is_err());
            assert!(host.ai_admission_open);
            host.invalidate_ai_input_context();
            assert!(host.ai_admission_open);
            host.configure_ai(next).unwrap();
            assert!(host.validate_cloud_check().is_ok() && host.ai_admission_open);
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn cloud_check_rejects_external_credentials_model_address_or_read_failure() {
        let root = std::env::temp_dir().join(format!("lingxi-check-disk-{}", std::process::id()));
        let path = root.join("config.json");
        let store = ConfigStore::at(path.clone());
        let mut host = WindowsHost::failed(DesktopConfig::default(), Some(store.clone()), "test", String::new());
        host.configure_ai(local_settings(&host)).unwrap();
        assert!(host.validate_cloud_check().is_ok());
        for change in 0..4 {
            let mut external = host.ai_preferences.clone();
            match change {
                0 => external.set_cloud_key(SecretUpdate::Replace("external-key".into())),
                1 => external.cloud_model = "other".into(),
                2 => external.cloud_endpoint = "https://example.invalid/v1".into(),
                _ => fs::write(&path, b"{").unwrap(),
            }
            if change != 3 { store.save_ai(&external).unwrap(); }
            assert_eq!(host.validate_cloud_check(), Err("设置已在别处变化，请重新打开设置核对"));
        }
        fs::remove_dir_all(root).unwrap();
    }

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
        assert!(digit_event("0", 0, 2).is_none());
        assert!(digit_event("9", 0, 2).is_none());
        assert!(digit_event("2", 0, 2).is_some());
        assert!(digit_event("2", 8, 1).is_none());
    }
}

fn host_error(message: String) -> HostError {
    HostError { message }
}

#[cfg(all(windows, test))]
mod windows_voice_tests {
    use super::{HostPaths, WindowsHost};
    use crate::ai::{AiSettingsUpdate, PrivacyFact, ProviderPreference, SecretUpdate};
    use crate::config::ConfigStore;
    use crate::input::{InputPhase, WindowInput};
    use crate::resources::{OptionalResourcePath, ResourcePaths};
    use crate::types::{DesktopConfig, DesktopKey, OutputSource};
    use crate::voice::{SyntheticPcm, VoiceError, VoiceSession, VoiceTicket};
    use std::fs;
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::{Mutex, MutexGuard};
    use std::time::{Duration, Instant};

    static REAL_ENGINE: Mutex<()> = Mutex::new(());
    static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

    fn host(root: &Path) -> WindowsHost {
        WindowsHost::create(
            DesktopConfig::default(),
            HostPaths {
                resources: crate::test_resources::resources(),
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        )
    }

    fn fixture() -> (MutexGuard<'static, ()>, PathBuf, WindowsHost) {
        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&root).unwrap();
        let host = host(&root);
        (guard, root, host)
    }

    fn verified_type(host: &mut WindowsHost, text: &str) {
        for character in text.chars() {
            let mut input = focus_lost();
            input.phase = InputPhase::Text;
            input.logical_key = character.to_string();
            input.decoded_text = character.to_string();
            host.process_verified_workbench_input(input);
        }
    }

    #[test]
    fn voice_disabled_denies_start_before_opening_a_device() {
        let (_guard, root, mut host) = fixture();
        let mut settings = host.settings();
        settings.voice.enabled = false;
        assert!(host.apply_settings(settings).persistence_error.is_empty());
        assert_eq!(
            host.start_voice_microphone(1, PrivacyFact::KnownNonSensitive, Instant::now(), 0),
            Err(VoiceError::Disabled)
        );
        assert!(host.voice.is_none());
        assert!(!ConfigStore::at(root.join("config.json")).load().unwrap().voice.enabled);
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn history_only_records_enabled_verified_l1_acceptance() {
        let (_guard, root, mut host) = fixture();
        assert!(!host.settings().workbench_history.enabled);
        verified_type(&mut host, "nihao");
        assert_eq!(host.select_verified_workbench_candidate(0).commit, "你好");
        assert_eq!(host.workbench_history_status().unwrap().record_count, 0);

        let mut settings = host.settings();
        settings.workbench_history.enabled = true;
        assert!(host.apply_settings(settings).persistence_error.is_empty());
        verified_type(&mut host, "nihao");
        assert_eq!(host.select_verified_workbench_candidate(0).commit, "你好");
        assert_eq!(host.workbench_history_status().unwrap().record_count, 1);

        verified_type(&mut host, "nihao");
        let mut enter = focus_lost();
        enter.phase = InputPhase::KeyDown;
        enter.logical_key = "Enter".into();
        assert_eq!(host.process_verified_workbench_input(enter).commit, "nihao");
        assert_eq!(host.workbench_history_status().unwrap().record_count, 1);
        drop(host);
        let mut reopened = self::host(&root);
        assert_eq!(reopened.workbench_history_status().unwrap().record_count, 1);
        drop(reopened);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unknown_identity_denies_history_learning_and_ai() {
        let (_guard, root, mut host) = fixture();
        host = host.require_verified_workbench();
        let mut settings = host.settings();
        settings.workbench_history.enabled = true;
        assert!(host.apply_settings(settings).persistence_error.is_empty());
        press(&mut host, "n");
        verified_type(&mut host, "ihao");
        assert_eq!(host.select_verified_workbench_candidate(0).commit, "你好");
        assert!(!host.composition_verified);
        assert_eq!(host.output_snapshot().text, "你好");
        assert_eq!(host.workbench_history_status().unwrap().record_count, 0);
        assert!(host.pending_l2_wake().is_none());
        assert!(!host.engine.as_mut().unwrap().learning_statistics().unwrap().learning_enabled);

        let mut settings = host.settings();
        settings.privacy_mode = true;
        assert!(host.apply_settings(settings).persistence_error.is_empty());
        verified_type(&mut host, "nihao");
        assert!(host.select_verified_workbench_candidate(0).commit.contains("你好"));
        assert!(!host.ai_workbench_allowed());
        assert_eq!(host.workbench_history_status().unwrap().record_count, 0);
        drop(host);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn detailed_statistics_distinguishes_empty_and_unavailable() {
        let (_guard, root, mut host) = fixture();
        let failure = WindowsHost::failed(DesktopConfig::default(), None, "resourceError", "missing".into());
        let mut failure = failure;
        assert!(failure.detailed_statistics().is_none());
        assert_eq!(host.detailed_statistics().unwrap().usage.total.commits, 0);
        verified_type(&mut host, "nihao");
        assert_eq!(host.select_verified_workbench_candidate(0).commit, "你好");
        let stats = host.detailed_statistics().unwrap();
        assert_eq!(stats.usage.total.commits, 1);
        assert_eq!(stats.usage.total.hanzi, 2);
        host.persist().unwrap();
        assert!(host.statistics_data_footprint().unwrap().1 > 0);
        drop(host);
        let mut again = self::host(&root);
        assert_eq!(again.detailed_statistics().unwrap().usage.total.commits, 1);
        drop(again);
        std::fs::remove_dir_all(root).unwrap();
    }

    fn pcm() -> SyntheticPcm {
        SyntheticPcm::mono_22050_pcm16(vec![0, 0]).unwrap()
    }

    fn focus_lost() -> WindowInput {
        WindowInput {
            phase: InputPhase::FocusLost,
            logical_key: String::new(),
            decoded_text: String::new(),
            shift: false,
            ctrl: false,
            alt: false,
            meta: false,
            caps_lock: false,
            alt_gr: false,
            repeat: false,
        }
    }

    fn press(host: &mut WindowsHost, key: &str) -> crate::types::DesktopSnapshot {
        host.process_key(DesktopKey {
            key: key.to_owned(),
            text: key.to_owned(),
            shift: false,
            ctrl: false,
            alt: false,
        })
    }

    fn compose_li(host: &mut WindowsHost) -> u32 {
        press(host, "l");
        let mut frame = press(host, "i");
        loop {
            if let Some(local) = frame
                .candidates
                .iter()
                .position(|candidate| candidate.text == "理")
            {
                return frame.window_start + local as u32;
            }
            assert!(frame.has_more, "missing candidate 理 for li");
            frame = host.move_page(1);
        }
    }

    fn final_ticket(host: &mut WindowsHost, session: VoiceSession) -> VoiceTicket {
        host.inject_synthetic_voice_final_for_test(session, "stale");
        host.finish_synthetic_voice(session, 2);
        host.voice_preview(session).unwrap().ticket().unwrap()
    }

    #[test]
    fn voice_event_wait_releases_for_host_identity_changes_and_drop() {
        let (_guard, _root, mut host) = fixture();
        for id in 30..34 {
            let session = host
                .admit_synthetic_voice_for_test(id, PrivacyFact::KnownNonSensitive, 0)
                .unwrap();
            let before = host.output_snapshot();
            let update = host.voice_update(session, 0).unwrap();
            let wait = host
                .wait_for_voice_event(session, update.generation)
                .unwrap();
            let thread = std::thread::spawn(move || wait.wait());
            match id {
                30 => {
                    host.process_input(focus_lost());
                }
                31 => {
                    host.clear_output();
                }
                32 => {
                    let mut settings = host.settings();
                    settings.page_size = 5;
                    host.apply_settings(settings);
                }
                _ => {
                    host.append_host_output("direct", OutputSource::Direct, false);
                }
            }
            assert_eq!(thread.join().unwrap(), Err(VoiceError::Cancelled));
            assert!(host.voice_update(session, 0).is_none());
            host.inject_synthetic_voice_final_for_test(session, "late");
            assert!(host.voice_preview(session).is_none());
            if id < 33 {
                assert_eq!(host.output_snapshot().text, before.text);
            }
        }
        let session = host
            .admit_synthetic_voice_for_test(34, PrivacyFact::KnownNonSensitive, 0)
            .unwrap();
        let update = host.voice_update(session, 0).unwrap();
        let wait = host
            .wait_for_voice_event(session, update.generation)
            .unwrap();
        let thread = std::thread::spawn(move || wait.wait());
        drop(host);
        assert_eq!(thread.join().unwrap(), Err(VoiceError::Cancelled));
    }

    #[test]
    fn unchanged_or_unavailable_output_preserves_voice_ticket() {
        let (_guard, _root, mut host) = fixture();
        let session = host
            .admit_synthetic_voice_for_test(24, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let ticket = final_ticket(&mut host, session);
        let before = host.output_snapshot();
        assert!(host.append_host_output("", OutputSource::Punctuation, true));
        assert_eq!(host.output_snapshot(), before);
        assert_eq!(host.voice_preview(session).unwrap().ticket(), Some(ticket));

        let engine = host.engine.take();
        assert!(!host.append_host_output("，", OutputSource::Punctuation, true));
        assert_eq!(host.output_snapshot(), before);
        assert_eq!(host.voice_preview(session).unwrap().ticket(), Some(ticket));
        host.engine = engine;

        assert!(host.confirm_voice(ticket));
        assert_eq!(host.output_snapshot().text, "stale");
        assert!(!host.confirm_voice(ticket));
    }

    #[test]
    fn host_voice_final_is_single_and_does_not_change_l1_state() {
        let (_guard, _root, mut host) = fixture();
        let before = host.snapshot();
        let before_output = host.output_snapshot();
        let session = host
            .admit_synthetic_voice_for_test(17, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        host.inject_synthetic_voice_final_for_test(session, "今天天气很好");
        host.finish_synthetic_voice(session, 2);
        let _ = host.poll_synthetic_voice(3);
        let final_text = host
            .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
            .unwrap();
        assert_eq!(final_text.text, "今天天气很好");
        assert!(host
            .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
            .is_none());
        assert_eq!(host.snapshot(), before);
        assert_eq!(host.output_snapshot(), before_output);
    }

    #[test]
    fn voice_confirmation_consumes_native_ticket_once_as_untrusted_output() {
        let (_guard, _root, mut host) = fixture();
        let before = host.snapshot();
        let session = host
            .admit_synthetic_voice_for_test(18, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        host.inject_synthetic_voice_final_for_test(session, "语音内容");
        host.finish_synthetic_voice(session, 2);
        let preview = host.voice_preview(session).unwrap();
        assert_eq!(preview.final_text(), Some("语音内容"));
        let ticket = preview.ticket().unwrap();
        assert!(host.confirm_voice(ticket));
        let output = host.output_snapshot();
        assert_eq!(output.text, "语音内容");
        assert_eq!(output.spans.len(), 1);
        assert_eq!(output.spans[0].source, crate::types::OutputSource::Voice);
        assert!(!output.spans[0].trusted);
        assert!(host.output_proof().is_none());
        assert!(!host.confirm_voice(ticket));
        let after = host.snapshot();
        assert_eq!(after.generation, before.generation);
        assert_eq!(after.raw_input, before.raw_input);
        assert_eq!(after.candidates, before.candidates);
    }

    #[test]
    fn voice_ticket_is_rejected_after_focus_invalidation() {
        let (_guard, _root, mut host) = fixture();
        let session = host
            .admit_synthetic_voice_for_test(19, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        host.inject_synthetic_voice_final_for_test(session, "stale");
        host.finish_synthetic_voice(session, 2);
        let ticket = host.voice_preview(session).unwrap().ticket().unwrap();
        host.process_input(focus_lost());
        assert!(!host.confirm_voice(ticket));
        assert!(host.output_snapshot().text.is_empty());
    }

    #[test]
    fn voice_ticket_is_rejected_after_trusted_l1_commit() {
        let (_guard, _root, mut host) = fixture();
        let index = compose_li(&mut host);
        let session = host
            .admit_synthetic_voice_for_test(20, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let ticket = final_ticket(&mut host, session);

        assert_eq!(host.select(index).commit, "理");
        let output = host.output_snapshot();
        assert_eq!(output.text, "理");
        assert_eq!(output.spans[0].source, OutputSource::L1Candidate);
        assert!(output.spans[0].trusted);
        let proof = host.output_proof().unwrap();
        assert_eq!(host.read_output_proof(&proof).as_deref(), Some("理"));
        assert!(!host.confirm_voice(ticket));
        assert!(host.voice_preview(session).is_none());
        assert_eq!(host.output_snapshot(), output);
        assert_eq!(host.consume_commit(), "理");
        assert!(host.consume_commit().is_empty());
    }

    #[test]
    fn voice_ticket_is_rejected_after_trusted_punctuation_commit() {
        let (_guard, _root, mut host) = fixture();
        let index = compose_li(&mut host);
        assert_eq!(host.select(index).commit, "理");
        assert_eq!(host.consume_commit(), "理");
        let session = host
            .admit_synthetic_voice_for_test(21, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let ticket = final_ticket(&mut host, session);

        assert_eq!(press(&mut host, ",").commit, "，");
        let output = host.output_snapshot();
        assert_eq!(output.text, "理，");
        assert_eq!(output.spans[1].source, OutputSource::Punctuation);
        assert!(output.spans[1].trusted);
        let proof = host.output_proof().unwrap();
        assert_eq!(host.read_output_proof(&proof).as_deref(), Some("理，"));
        assert!(!host.confirm_voice(ticket));
        assert!(host.voice_preview(session).is_none());
        assert_eq!(host.output_snapshot(), output);
        assert_eq!(host.consume_commit(), "，");
        assert!(host.consume_commit().is_empty());
    }

    #[test]
    fn trusted_output_cancels_active_voice_but_composition_does_not() {
        let (_guard, _root, mut host) = fixture();
        let first = host
            .admit_synthetic_voice_for_test(22, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let initial = host.output_snapshot();
        let index = compose_li(&mut host);
        assert_eq!(host.output_snapshot(), initial);
        assert!(host.voice_preview(first).unwrap().ticket().is_none());

        assert_eq!(host.select(index).commit, "理");
        assert!(host.voice_preview(first).is_none());
        host.inject_synthetic_voice_final_for_test(first, "late l1");
        assert!(host.voice_preview(first).is_none());

        let second = host
            .admit_synthetic_voice_for_test(23, PrivacyFact::KnownNonSensitive, 2)
            .unwrap();
        assert!(host.voice_preview(second).unwrap().ticket().is_none());
        assert_eq!(host.consume_commit(), "理");
        assert_eq!(press(&mut host, ",").commit, "，");
        assert!(host.voice_preview(second).is_none());
        host.inject_synthetic_voice_final_for_test(second, "late punctuation");
        assert!(host.voice_preview(second).is_none());
        assert_eq!(host.output_snapshot().text, "理，");
    }

    #[test]
    fn host_voice_rejects_privacy_and_preserves_pending_until_fresh_fact() {
        let (_guard, _root, mut host) = fixture();
        assert_eq!(
            host.start_synthetic_voice(
                1,
                PrivacyFact::Unknown,
                pcm(),
                Instant::now() + Duration::from_secs(1),
                1,
            ),
            Err(VoiceError::Privacy)
        );
        let session = host
            .admit_synthetic_voice_for_test(2, PrivacyFact::KnownNonSensitive, 2)
            .unwrap();
        host.inject_synthetic_voice_final_for_test(session, "pending");
        assert!(host
            .take_synthetic_voice_final(session, PrivacyFact::Unknown)
            .is_none());
        assert_eq!(
            host.take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
                .unwrap()
                .text,
            "pending"
        );
    }

    #[test]
    fn host_voice_focus_config_and_cancel_invalidate_pending_text() {
        {
            let (_guard, _root, mut host) = fixture();
            let session = host
                .admit_synthetic_voice_for_test(3, PrivacyFact::KnownNonSensitive, 1)
                .unwrap();
            host.inject_synthetic_voice_final_for_test(session, "focus");
            host.process_input(focus_lost());
            assert!(host
                .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
                .is_none());
        }

        {
            let (_guard, _root, mut host) = fixture();
            let session = host
                .admit_synthetic_voice_for_test(4, PrivacyFact::KnownNonSensitive, 2)
                .unwrap();
            host.inject_synthetic_voice_final_for_test(session, "config");
            let ticket = host.voice_preview(session).unwrap().ticket().unwrap();
            let view = host.ai_preferences();
            host.configure_ai(AiSettingsUpdate {
                master_enabled: view.master_enabled,
                l2_enabled: view.l2_enabled,
                l3_auto_consent: view.l3_auto_consent,
                provider: ProviderPreference::Local,
                replacement_slots: view.replacement_slots,
                local_endpoint: view.local_endpoint,
                local_model: view.local_model,
                cloud_endpoint: view.cloud_endpoint,
                cloud_model: view.cloud_model,
                response_speed: view.response_speed,
                cloud_consent: None,
                cloud_key: SecretUpdate::Keep,
            })
            .unwrap();
            assert!(!host.confirm_voice(ticket));
            assert!(host
                .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
                .is_none());
        }

        {
            let (_guard, _root, mut host) = fixture();
            let session = host
                .admit_synthetic_voice_for_test(5, PrivacyFact::KnownNonSensitive, 3)
                .unwrap();
            host.inject_synthetic_voice_final_for_test(session, "reload");
            let _ = host.reload_config();
            assert!(host
                .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
                .is_none());
        }

        {
            let (_guard, root, mut host) = fixture();
            let session = host
                .admit_synthetic_voice_for_test(7, PrivacyFact::KnownNonSensitive, 5)
                .unwrap();
            host.inject_synthetic_voice_final_for_test(session, "reload-failed");
            fs::write(root.join("config.json"), b"{").unwrap();
            let result = host.reload_config();
            assert!(!result.persistence_error.is_empty());
            assert!(host
                .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
                .is_none());
        }

        let (_guard, _root, mut host) = fixture();
        let session = host
            .admit_synthetic_voice_for_test(6, PrivacyFact::KnownNonSensitive, 4)
            .unwrap();
        host.inject_synthetic_voice_final_for_test(session, "cancel");
        host.cancel_synthetic_voice(session, 5);
        assert!(host
            .take_synthetic_voice_final(session, PrivacyFact::KnownNonSensitive)
            .is_none());
    }

    #[test]
    fn host_voice_rejects_stale_and_cross_host_cancel_and_finish() {
        let (_guard, _root, mut current_host) = fixture();
        let stale = current_host
            .admit_synthetic_voice_for_test(70, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        current_host.cancel_synthetic_voice(stale, 2);
        let current = current_host
            .admit_synthetic_voice_for_test(71, PrivacyFact::KnownNonSensitive, 3)
            .unwrap();
        current_host.inject_synthetic_voice_final_for_test(current, "current");
        current_host.cancel_synthetic_voice(stale, 4);
        current_host.finish_synthetic_voice(stale, 5);
        assert_eq!(
            current_host
                .take_synthetic_voice_final(current, PrivacyFact::KnownNonSensitive)
                .unwrap()
                .text,
            "current"
        );
        drop(_guard);

        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let first_root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-cancel-first-{}",
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        let second_root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-cancel-second-{}",
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&first_root).unwrap();
        fs::create_dir_all(&second_root).unwrap();
        let mut first = host(&first_root);
        let mut second = host(&second_root);
        let first_session = first
            .admit_synthetic_voice_for_test(72, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let second_session = second
            .admit_synthetic_voice_for_test(72, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        second.inject_synthetic_voice_final_for_test(second_session, "cross-host");
        second.cancel_synthetic_voice(first_session, 2);
        second.finish_synthetic_voice(first_session, 3);
        assert_eq!(
            second
                .take_synthetic_voice_final(second_session, PrivacyFact::KnownNonSensitive)
                .unwrap()
                .text,
            "cross-host"
        );
        drop(guard);
    }

    #[test]
    fn host_voice_rejects_cross_host_same_requested_id_and_keeps_current_session() {
        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let first_root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-first-{}",
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        let second_root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-second-{}",
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&first_root).unwrap();
        fs::create_dir_all(&second_root).unwrap();
        let mut first = host(&first_root);
        let mut second = host(&second_root);
        let first_session = first
            .admit_synthetic_voice_for_test(99, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        let second_session = second
            .admit_synthetic_voice_for_test(99, PrivacyFact::KnownNonSensitive, 1)
            .unwrap();
        assert_ne!(first_session, second_session);
        first.inject_synthetic_voice_final_for_test(first_session, "first");
        second.inject_synthetic_voice_final_for_test(second_session, "second");
        assert!(second
            .take_synthetic_voice_final(first_session, PrivacyFact::KnownNonSensitive)
            .is_none());
        assert_eq!(
            second
                .take_synthetic_voice_final(second_session, PrivacyFact::KnownNonSensitive)
                .unwrap()
                .text,
            "second"
        );
        assert_eq!(
            first
                .take_synthetic_voice_final(first_session, PrivacyFact::KnownNonSensitive)
                .unwrap()
                .text,
            "first"
        );
        drop(guard);
    }

    #[test]
    fn uninitialized_host_rejects_speech_admission() {
        let root = std::env::temp_dir().join(format!(
            "lingxi-host-voice-invalid-{}",
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&root).unwrap();
        let missing = root.join("missing");
        let mut host = WindowsHost::create(
            DesktopConfig::default(),
            HostPaths {
                resources: ResourcePaths {
                    base: missing.join("base.lx"),
                    domain: missing.join("domain.lx"),
                    english: OptionalResourcePath {
                        path: None,
                        error: String::new(),
                    },
                    emoji_search: None,
                    statistics_levels: None,
                    auxiliary: Vec::new(),
                    auxiliary_errors: Default::default(),
                    extensions: Vec::new(),
                    extension_errors: Default::default(),
                    emoji: OptionalResourcePath {
                        path: None,
                        error: String::new(),
                    },
                },
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        );
        assert_eq!(
            host.start_synthetic_voice(
                1,
                PrivacyFact::KnownNonSensitive,
                pcm(),
                Instant::now() + Duration::from_secs(1),
                1,
            ),
            Err(VoiceError::Native)
        );
    }
}
