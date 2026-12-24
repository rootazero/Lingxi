use crate::ai::{AiPreferences, ProviderPreference, CLOUD_L2_FIELD_SCOPE};
use crate::dictionary_library::DictionaryCatalog;
use crate::l2::{self, L2Adapter, OwnedL2Wake};
pub(crate) use crate::l2::{DELETE_INPUT_KIND, KEY_INPUT_KIND};
use crate::resources::{OptionalResourcePath, ResourcePaths};
use crate::types::{
    CandidateItem, DesktopConfig, DesktopInfo, DesktopSnapshot, LearningStatistics, PreeditItem,
    SupplementalSourceStatus, SupplementalSources,
};
#[cfg(windows)]
use crate::types::{UtilityToolItem, UtilityToolbar};
use ai::L2ProviderMode;
use engine::{EmojiIndex, EnglishIndex, MAX_EMOJI_FILE_BYTES, MAX_ENGLISH_FILE_BYTES};
use ffi::abi::{LX_CANDIDATE_ABI_VERSION, LX_LEARNING_STATISTICS_VERSION};
use ffi::ai_abi::lx_host_set_first_row_count;
use ffi::ai_abi::{
    lx_host_clear_expression_memory, lx_host_display_pinyin, lx_host_observe_expression_output,
};
use ffi::host::{lx_host_clear_learning_statistics, lx_host_clear_personal_expressions};
use crate::distribution::InstalledRelease;
use ffi::{
    lx_host_create_with_domain, lx_host_current_frame, lx_host_destroy, lx_host_dictionary_info,
    lx_host_learning_statistics, lx_host_persist, lx_host_process_with_selection_intent,
    lx_host_scheme_info, lx_host_set_fuzzy_mask, lx_host_set_jianpin, lx_host_set_learning_enabled,
    lx_host_set_page_size, lx_host_set_scheme, lx_host_set_selection_threshold, lx_host_settings,
    LxBytes, LxDictionaryInfo, LxEvent, LxFrame, LxHost, LxHostConfig, LxHostSettings,
    LxLearningStatistics, LxSchemeInfo, LxStatus, LX_ABI_VERSION, LX_DICTIONARY_INFO_VERSION,
    LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_ENTER, LX_EV_ESCAPE, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION,
    LX_EV_SELECT, LX_EV_SPACE, LX_FUZZY_AN_ANG, LX_FUZZY_C_CH, LX_FUZZY_EN_ENG, LX_FUZZY_F_H,
    LX_FUZZY_IAN_IANG, LX_FUZZY_IN_ING, LX_FUZZY_N_L, LX_FUZZY_R_L, LX_FUZZY_S_SH,
    LX_FUZZY_UAN_UANG, LX_FUZZY_Z_ZH, LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT,
    LX_PREEDIT_KIND_RAW, LX_SCHEME_INFO_VERSION, LX_SETTINGS_VERSION,
};
use std::fs::File;
use std::io::Read;
use std::mem::size_of;
use std::path::Path;
use std::ptr::{self, NonNull};
use std::time::Instant;

/// Mirrors the snake_case metadata written by the release generator; unknown keys are ignored.
#[derive(serde::Deserialize)]
struct AuxiliaryManifest {
    schema_version: u32,
    id: String,
    display_name: String,
    table_sha256: String,
    source_kind: String,
    #[serde(default)]
    source_name: Option<String>,
    redistribution: String,
    license_evidence: String,
    word_rule: AuxiliaryWordRule,
    format: String,
    record_counts: crate::resources::AuxiliaryRecordCounts,
}

#[derive(serde::Deserialize, Clone, Copy)]
#[serde(rename_all = "snake_case")]
enum AuxiliaryWordRule {
    None,
    FirstLast,
    Stroke,
}

/// Checks the formats the release cannot work without. Optional resources are checked one at a
/// time where they are loaded, so a bad one only disables itself.
pub(crate) fn validate_dictionary_release(installed: &InstalledRelease) -> Result<(), String> {
    let required = installed.manifest.required_ids();
    for resource in installed
        .manifest
        .resources
        .iter()
        .filter(|r| required.contains(&r.id))
    {
        validate_resource(installed, resource)?;
    }
    Ok(())
}

/// The native format check for one installed resource.
pub(crate) fn validate_resource(
    installed: &InstalledRelease,
    resource: &crate::distribution::Resource,
) -> Result<(), String> {
    let kind = match resource.kind.as_str() {
        "base" | "extension" => Some(ffi::LX_RESOURCE_KIND_LX),
        "english" => Some(ffi::LX_RESOURCE_KIND_ENGLISH),
        "emoji" => Some(ffi::LX_RESOURCE_KIND_EMOJI),
        "emoji_search" => Some(ffi::LX_RESOURCE_KIND_EMOJI_SEARCH),
        "levels" => Some(ffi::LX_RESOURCE_KIND_LEVELS),
        _ => None,
    };
    let path = path_text(&installed.path(resource))?;
    let bytes = borrowed_bytes(&path)?;
    if let Some(kind) = kind {
        // SAFETY: bytes borrows this UTF-8 path for the duration of the parser call.
        if unsafe { ffi::lx_resource_validate_file(kind, bytes) } != LxStatus::Ok {
            return Err(format!("Invalid native dictionary format: {}", resource.id));
        }
    }
    if resource.kind == "auxiliary" {
        audited_auxiliary(installed, resource)?;
    }
    Ok(())
}

pub(crate) struct AuditedAuxiliary {
    pub(crate) rule: crate::AuxiliaryRule,
    pub(crate) display_name: String,
    pub(crate) record_counts: crate::resources::AuxiliaryRecordCounts,
}

pub(crate) struct AuxiliaryDescription {
    pub(crate) display_name: String,
    pub(crate) record_counts: crate::resources::AuxiliaryRecordCounts,
    pub(crate) source: Option<String>,
}

/// What the audited metadata says about a table, which may not be downloaded yet.
pub(crate) fn auxiliary_description(
    installed: &InstalledRelease,
    resource: &crate::distribution::Resource,
) -> Result<AuxiliaryDescription, String> {
    let metadata = auxiliary_metadata(installed, resource)?;
    Ok(AuxiliaryDescription {
        display_name: metadata.display_name,
        record_counts: metadata.record_counts,
        source: metadata.source_name,
    })
}

fn auxiliary_metadata(
    installed: &InstalledRelease,
    resource: &crate::distribution::Resource,
) -> Result<AuxiliaryManifest, String> {
    let metadata = resource
        .dependencies
        .iter()
        .filter_map(|id| {
            installed
                .manifest
                .resources
                .iter()
                .find(|r| &r.id == id && r.kind == "metadata")
        })
        .filter_map(|r| std::fs::read(installed.path(r)).ok())
        .filter_map(|bytes| serde_json::from_slice::<AuxiliaryManifest>(&bytes).ok())
        .find(|m| m.id == resource.id)
        .ok_or("Missing audited auxiliary metadata")?;
    if metadata.schema_version != 1
        || metadata.table_sha256 != resource.sha256
        || metadata.source_kind != "bundled"
        || metadata.redistribution != "bundled_audited"
        || metadata.license_evidence.trim().is_empty()
        || metadata.format != "lingxi-aux-tsv-v1"
    {
        return Err("Invalid auxiliary redistribution or format metadata".into());
    }
    // An audited table must say how words are coded.
    if matches!(metadata.word_rule, AuxiliaryWordRule::None) {
        return Err("Unsupported auxiliary word rule".into());
    }
    Ok(metadata)
}

pub(crate) fn audited_auxiliary(
    installed: &InstalledRelease,
    resource: &crate::distribution::Resource,
) -> Result<AuditedAuxiliary, String> {
    let path = path_text(&installed.path(resource))?;
    let bytes = borrowed_bytes(&path)?;
    let metadata = auxiliary_metadata(installed, resource)?;
    let (rule, native_rule) = match metadata.word_rule {
        AuxiliaryWordRule::None => return Err("Unsupported auxiliary word rule".into()),
        AuxiliaryWordRule::FirstLast => (
            crate::AuxiliaryRule::FirstLast,
            ffi::LX_AUXILIARY_RULE_FIRST_LAST,
        ),
        AuxiliaryWordRule::Stroke => (crate::AuxiliaryRule::Stroke, ffi::LX_AUXILIARY_RULE_STROKE),
    };
    let mut stats = ffi::LxAuxiliaryImportStats {
        size: size_of::<ffi::LxAuxiliaryImportStats>() as u32,
        version: 1,
        read: 0,
        usable: 0,
        skipped: 0,
        reserved: 0,
    };
    // SAFETY: bytes remains live and stats is an initialized writable result.
    let status = unsafe { ffi::lx_auxiliary_inspect_table(bytes, native_rule, &mut stats) };
    if status != LxStatus::Ok || stats.usable == 0 || stats.skipped != 0 {
        return Err("Invalid auxiliary table content".into());
    }
    Ok(AuditedAuxiliary {
        rule,
        display_name: metadata.display_name,
        record_counts: metadata.record_counts,
    })
}

#[derive(Clone, Copy)]
pub(crate) enum HostEvent {
    Char(u8),
    Backspace,
    Space,
    Enter,
    Escape,
    Select(u32),
    MoveSelection(i16),
    MovePage(i16),
}

pub(crate) struct FfiHost {
    handle: NonNull<LxHost>,
    started: Instant,
    learning_enabled: bool,
    learning_write_disabled: bool,
    selection_threshold: u32,
    auxiliary_settings: crate::types::AuxiliarySettings,
    l2: L2Adapter,
    #[cfg(windows)]
    utility_settings: Option<(bool, bool)>,
    #[cfg(windows)]
    utility_target: u64,
    #[cfg(windows)]
    utility_toolbar: Option<UtilityToolbar>,
}

pub(crate) struct FfiHostError {
    pub(crate) status: &'static str,
    pub(crate) message: String,
}

impl FfiHostError {
    fn new(status: &'static str, message: String) -> Self {
        Self { status, message }
    }
}

impl FfiHost {
    #[cfg(test)]
    pub(crate) fn create(
        config: &DesktopConfig,
        resources: &ResourcePaths,
        learning_dir: &Path,
    ) -> Result<(Self, DesktopSnapshot), FfiHostError> {
        Self::create_with_catalog(
            config,
            resources,
            learning_dir,
            &DictionaryCatalog {
                base: resources.base.clone(),
                extensions: vec![resources.domain.clone()],
            },
        )
    }

    pub(crate) fn create_with_catalog(
        config: &DesktopConfig,
        resources: &ResourcePaths,
        learning_dir: &Path,
        catalog: &DictionaryCatalog,
    ) -> Result<(Self, DesktopSnapshot), FfiHostError> {
        if !(1..=64).contains(&config.page_size) {
            return Err(FfiHostError::new(
                "configError",
                format!("page_size must be in 1..=64, got {}", config.page_size),
            ));
        }
        if config.selection_threshold > 4 {
            return Err(FfiHostError::new(
                "configError",
                format!(
                    "selection_threshold must be in 0..=4 (0 is off), got {}",
                    config.selection_threshold
                ),
            ));
        }
        let scheme = scheme_code(&config.input_scheme)
            .map_err(|message| FfiHostError::new("configError", message))?;
        if !catalog.base.is_file() {
            return Err(FfiHostError::new(
                "resourceError",
                format!(
                    "dictionary resource is not a file: {}",
                    catalog.base.display()
                ),
            ));
        }
        for path in &catalog.extensions {
            if !path.is_file() {
                return Err(FfiHostError::new(
                    "resourceError",
                    format!("dictionary resource is not a file: {}", path.display()),
                ));
            }
        }
        let resource_path = |path: &Path| {
            path_text(path).map_err(|message| FfiHostError::new("resourceError", message))
        };
        let base = resource_path(&catalog.base)?;
        // The FFI domain contract uses newline-separated owned paths; bundled domain identity stays separate.
        let domain = catalog
            .extensions
            .iter()
            .map(|path| resource_path(path))
            .collect::<Result<Vec<_>, _>>()?
            .join("\n");
        // Own the path strings until lx_host_create_with_domain has consumed the config.
        let english = resources
            .english
            .path
            .as_deref()
            .filter(|_| config.english_candidates_enabled)
            .map(resource_path)
            .transpose()?;
        let emoji = resources
            .emoji
            .path
            .as_deref()
            .filter(|_| config.emoji_candidates_enabled)
            .map(resource_path)
            .transpose()?;
        let optional_bytes = |path: &Option<String>| {
            path.as_deref()
                .map(borrowed_bytes)
                .transpose()
                .map(|bytes| bytes.unwrap_or_else(empty_bytes))
                .map_err(|message| FfiHostError::new("resourceError", message))
        };
        let learning_enabled = config.workbench_learning_enabled();
        // Core only attaches persistent statistics if the owned directory exists at
        // startup. Failure keeps L1 usable and statistics report unavailable.
        let _ = std::fs::create_dir_all(learning_dir);
        let learning =
            path_text(learning_dir).map_err(|message| FfiHostError::new("engineError", message))?;
        let raw = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: borrowed_bytes(&base)
                .map_err(|message| FfiHostError::new("resourceError", message))?,
            learn_dir: borrowed_bytes(&learning)
                .map_err(|message| FfiHostError::new("engineError", message))?,
            page_size: u32::from(config.page_size),
            scheme,
            jianpin_enabled: u32::from(config.jianpin_enabled),
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: fuzzy_mask(config),
            reserved0: 0,
            reserved1: 0,
            english_path: optional_bytes(&english)?,
            emoji_path: optional_bytes(&emoji)?,
            english_candidates_enabled: u32::from(config.english_candidates_enabled),
            emoji_candidates_enabled: u32::from(config.emoji_candidates_enabled),
        };
        let domain_bytes = borrowed_bytes(&domain)
            .map_err(|message| FfiHostError::new("resourceError", message))?;
        let mut handle = ptr::null_mut();
        // SAFETY: all config byte buffers outlive this call, and handle is writable.
        let status = unsafe { lx_host_create_with_domain(&raw, domain_bytes, &mut handle) };
        if status != LxStatus::Ok {
            let error_status = match status {
                LxStatus::InvalidArgument | LxStatus::NotFound => "resourceError",
                _ => "engineError",
            };
            return Err(FfiHostError::new(
                error_status,
                format!("lx_host_create_with_domain returned {status:?}"),
            ));
        }
        let handle = NonNull::new(handle).ok_or_else(|| {
            FfiHostError::new(
                "engineError",
                "lx_host_create_with_domain returned a null handle".to_owned(),
            )
        })?;
        // SAFETY: handle is live and exclusively owned by this adapter.
        let learning_status =
            unsafe { lx_host_set_learning_enabled(handle.as_ptr(), u32::from(learning_enabled)) };
        if learning_status != LxStatus::Ok {
            // SAFETY: handle was just created and has not been destroyed.
            unsafe { lx_host_destroy(handle.as_ptr()) };
            return Err(FfiHostError::new(
                "engineError",
                format!("lx_host_set_learning_enabled returned {learning_status:?}"),
            ));
        }
        let mut host = Self {
            handle,
            started: Instant::now(),
            learning_enabled,
            // Rejected temporary handles must never publish learning on Drop.
            learning_write_disabled: true,
            selection_threshold: config.selection_threshold,
            auxiliary_settings: crate::types::AuxiliarySettings::default(),
            l2: L2Adapter::new(),
            #[cfg(windows)]
            utility_settings: None,
            #[cfg(windows)]
            utility_target: 1,
            #[cfg(windows)]
            utility_toolbar: None,
        };
        host.set_selection_threshold(config.selection_threshold)?;
        host.configure_auxiliary(&config.auxiliary).map_err(engine_error)?;
        if let Some(path) = resources.statistics_levels.as_ref().and_then(|path| path.to_str()) {
            if let Ok(path) = borrowed_bytes(path) {
                // SAFETY: Core reads the verified resource path during this call only.
                let _ = unsafe { ffi::host::lx_host_set_statistics_levels_path(host.handle.as_ptr(), path) };
            }
        }
        #[cfg(windows)]
        {
            host.configure_utilities((config.date_time_candidates_enabled, config.v_shortcuts_enabled))
                .map_err(|message| FfiHostError::new("engineError", message))?;
            if let Some(file) = resources.emoji_search.as_ref().and_then(|path| File::open(path).ok()) {
                let mut resource = String::new();
                let mut bounded = file.take((MAX_EMOJI_FILE_BYTES + 1) as u64);
                if bounded.read_to_string(&mut resource).is_ok() && resource.len() <= MAX_EMOJI_FILE_BYTES {
                    let _ = host.utility_command("load_emoji_search", serde_json::json!({"resource": resource}));
                }
            }
        }
        let snapshot = host
            .current_frame()
            .map_err(|message| FfiHostError::new("engineError", message))?;
        // The caller grants write ownership only after accepting this handle.
        Ok((host, snapshot))
    }

    pub(crate) fn supplemental_sources(
        config: &DesktopConfig,
        resources: &ResourcePaths,
    ) -> SupplementalSources {
        SupplementalSources {
            english: source_status(
                &resources.english,
                config.english_candidates_enabled,
                MAX_ENGLISH_FILE_BYTES,
                |bytes| {
                    EnglishIndex::from_bytes(bytes)
                        .map(|_| ())
                        .map_err(|error| error.to_string())
                },
            ),
            emoji: source_status(
                &resources.emoji,
                config.emoji_candidates_enabled,
                MAX_EMOJI_FILE_BYTES,
                |bytes| {
                    EmojiIndex::parse_bytes(bytes)
                        .map(|_| ())
                        .map_err(|error| error.to_string())
                },
            ),
            ..SupplementalSources::default()
        }
    }

    pub(crate) fn configure_l2(
        &mut self,
        config_revision: u64,
        enabled: bool,
        preferences: &AiPreferences,
    ) -> Result<(), String> {
        self.l2.configure(config_revision, enabled);
        self.refresh_l2_input_scope()?;
        let identity = self.l2.identity();
        let mode = match preferences.provider {
            ProviderPreference::Local => L2ProviderMode::Local,
            ProviderPreference::Cloud => L2ProviderMode::Cloud,
        };
        let cloud_policy = match preferences.provider {
            ProviderPreference::Local => 1,
            ProviderPreference::Cloud => preferences
                .cloud_consent
                .as_ref()
                .filter(|consent| consent.granted && consent.field_scope == CLOUD_L2_FIELD_SCOPE)
                .map_or(0, |_| 2),
        };
        let consent_revision = match preferences.provider {
            ProviderPreference::Local => 1,
            ProviderPreference::Cloud => preferences
                .cloud_consent
                .as_ref()
                .map_or(0, |consent| consent.policy_revision.max(1)),
        };
        let config = ai::L2ConfigV2 {
            config_revision: config_revision.max(1),
            capability_revision: 1,
            ai_enabled: enabled,
            mode,
            continuation_enabled: false,
            tail_slots: u32::from(preferences.replacement_slots.clamp(1, 2)),
            cloud_policy,
            consent_revision,
            cloud_ready: preferences.cloud_send_ready(),
            local_model_identity: None,
        };
        let payload =
            ffi::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(config))
                .map_err(|error| format!("L2 config encoding failed: {error:?}"))?;
        let effects =
            l2::process_event(self.handle.as_ptr(), identity, 21, self.now_ms(), &payload)?;
        self.l2.remember_effects(&effects);
        Ok(())
    }

    pub(crate) fn invalidate_l2(&mut self) {
        self.l2.invalidate();
    }

    pub(crate) fn freeze_pending_l2(&mut self) {
        self.l2.freeze_pending();
    }

    pub(crate) fn deactivate_l2_input_scope(&mut self) -> Result<(), String> {
        let identity = self.l2.identity();
        let mut payload = Vec::with_capacity(16);
        payload.extend_from_slice(&1_u32.to_le_bytes());
        payload.extend_from_slice(&identity.activation_token.to_le_bytes());
        payload.extend_from_slice(&4_u32.to_le_bytes()); // Reason::Deactivate
        let result = l2::process_event(self.handle.as_ptr(), identity, 10, self.now_ms(), &payload);
        self.l2.advance_scope();
        result.map(|_| ())
    }

    pub(crate) fn refresh_l2_input_scope(&mut self) -> Result<(), String> {
        if self.l2.scope_active() {
            return Ok(());
        }
        let identity = self.l2.identity();
        let activate = l2::encode_activate(identity);
        let effects = l2::process_event(
            self.handle.as_ptr(),
            identity,
            l2::ACTIVATE_KIND,
            self.now_ms(),
            &activate,
        )?;
        self.l2.remember_effects(&effects);
        self.l2.mark_scope_active();
        Ok(())
    }

    pub(crate) fn process_l2_input(
        &mut self,
        kind: u32,
        arg0: u32,
        observed_frame_generation: u64,
    ) -> Result<(), String> {
        if !self.l2.enabled() {
            return Ok(());
        }
        let (session_id, client_token, activation_token, input_epoch) = self.l2.input_scope();
        let effects = l2::process_input(
            self.handle.as_ptr(),
            session_id,
            client_token,
            activation_token,
            input_epoch,
            kind,
            arg0,
            observed_frame_generation,
            self.now_ms(),
        )?;
        self.l2.remember_effects(&effects);
        Ok(())
    }

    pub(crate) fn pending_l2_wake(&self) -> Option<OwnedL2Wake> {
        self.l2.pending_wake()
    }

    pub(crate) fn fire_l2_wake(&mut self, now_ms: u64) -> Result<(), String> {
        let wake = self
            .l2
            .pending_wake()
            .ok_or_else(|| "no L2 wake is pending".to_owned())?;
        if now_ms < wake.deadline_ms {
            return Err("L2 wake is early".to_owned());
        }
        let payload = l2::encode_timer(wake.deadline_ms, wake.timer_token);
        let effects = l2::process_event(
            self.handle.as_ptr(),
            wake.identity,
            l2::TIMER_KIND,
            now_ms,
            &payload,
        )?;
        self.l2.clear_wake();
        self.l2.remember_effects(&effects);
        Ok(())
    }

    pub(crate) fn pending_l2_request(&self) -> Option<ffi::ai_wire::L2RequestEnvelope> {
        self.l2.request()
    }

    pub(crate) fn deliver_l2_result(&mut self, payload: &[u8], now_ms: u64) -> Result<(), String> {
        let identity = self
            .l2
            .current_request_identity()
            .ok_or_else(|| "no L2 request is pending".to_owned())?;
        let effects = l2::deliver_result(self.handle.as_ptr(), identity, now_ms, payload)?;
        self.l2.clear_request();
        self.l2.remember_effects(&effects);
        let generation = self.current_frame()?.generation;
        l2::apply_local_promotion(self.handle.as_ptr(), generation)?;
        Ok(())
    }

    pub(crate) fn set_l2_first_row_count(
        &mut self,
        generation: u64,
        count: u32,
    ) -> Result<(), String> {
        let status =
            unsafe { lx_host_set_first_row_count(self.handle.as_ptr(), generation, count) };
        if status == LxStatus::Ok {
            Ok(())
        } else {
            Err(format!("lx_host_set_first_row_count returned {status:?}"))
        }
    }

    pub(crate) fn l2_overlay(&self) -> Option<ffi::ai_wire::l2_overlay::L2OverlayView> {
        let publication = self.l2.overlay()?;
        if publication.token_ids.is_empty() {
            // Empty publications carry a completed decision, not a selectable target.
            return Some(publication.clone());
        }
        // SAFETY: this host owns the live handle and all calls are serial.
        unsafe { ffi::host::current_l2_overlay(self.handle.as_ptr()) }
    }

    pub(crate) fn select_l2(
        &mut self,
        token_id: u64,
        generation: u64,
    ) -> Result<DesktopSnapshot, String> {
        let frame = l2::select_l2(self.handle.as_ptr(), token_id, generation)?;
        self.l2.clear_overlay();
        copy_frame(self.handle, frame)
    }

    pub(crate) fn l2_promotion_installed(&self) -> bool {
        self.current_frame()
            .is_ok_and(|frame| l2::promotion_installed(self.handle.as_ptr(), frame.generation))
    }

    pub(crate) fn now_ms(&self) -> u64 {
        u64::try_from(self.started.elapsed().as_millis()).unwrap_or(u64::MAX)
    }

    pub(crate) fn process(
        &mut self,
        event: HostEvent,
        selection_intent: u32,
    ) -> Result<DesktopSnapshot, String> {
        let (kind, arg0, arg1) = match event {
            HostEvent::Char(character) => (LX_EV_CHAR, u64::from(character), 0),
            HostEvent::Backspace => (LX_EV_BACKSPACE, 0, 0),
            HostEvent::Space => (LX_EV_SPACE, 0, 0),
            HostEvent::Enter => (LX_EV_ENTER, 0, 0),
            HostEvent::Escape => (LX_EV_ESCAPE, 0, 0),
            HostEvent::Select(index) => (LX_EV_SELECT, u64::from(index), 0),
            HostEvent::MoveSelection(delta) => (LX_EV_MOVE_SELECTION, 0, i64::from(delta) as u64),
            HostEvent::MovePage(delta) => (LX_EV_MOVE_PAGE, 0, i64::from(delta) as u64),
        };
        let elapsed = self.started.elapsed().as_millis();
        let event = LxEvent {
            size: size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: u64::try_from(elapsed).unwrap_or(u64::MAX),
            arg0,
            arg1,
        };
        let mut frame = ptr::null();
        // SAFETY: the handle is live, event is readable, and frame is writable.
        let status = unsafe {
            lx_host_process_with_selection_intent(
                self.handle.as_ptr(),
                &event,
                selection_intent,
                &mut frame,
            )
        };
        if status != LxStatus::Ok {
            return Err(format!(
                "lx_host_process_with_selection_intent returned {status:?}"
            ));
        }
        copy_frame(self.handle, frame)
    }

    #[cfg(windows)]
    pub(crate) fn close_utility_toolbar(&mut self) {
        if self.utility_toolbar.take().is_some() {
            // Close invalidates selection tokens without cancelling a normal L1 draft.
            let _ = self.utility_command("close", serde_json::json!({}));
        }
    }

    #[cfg(windows)]
    fn configure_utilities(&mut self, settings: (bool, bool)) -> Result<(), String> {
        if self.utility_settings != Some(settings) {
            self.utility_command("configure", serde_json::json!({
                "dates_enabled": settings.0, "v_shortcuts_enabled": settings.1,
            }))?;
            self.utility_settings = Some(settings);
        }
        Ok(())
    }

    #[cfg(windows)]
    pub(crate) fn process_utility(
        &mut self,
        event: HostEvent,
        selection_intent: u32,
        settings: (bool, bool),
        date_query: bool,
        append: impl FnOnce(&str) -> bool,
    ) -> Result<DesktopSnapshot, String> {
        use serde_json::json;
        self.configure_utilities(settings)?;
        if settings.0 && date_query {
            use windows::Win32::System::SystemInformation::GetLocalTime;
            // SAFETY: GetLocalTime returns a value and requires no caller-owned pointers.
            let time = unsafe { GetLocalTime() };
            self.utility_command("datetime", json!({
                "year": time.wYear, "month": time.wMonth, "day": time.wDay,
                "weekday": if time.wDayOfWeek == 0 { 7 } else { time.wDayOfWeek },
                "hour": time.wHour, "minute": time.wMinute, "second": time.wSecond,
                "timezone": "local",
            }))?;
        }
        let intent = if selection_intent == ffi::LX_SELECTION_INTENT_EXPLICIT { "explicit" } else { "passive" };
        let (command, payload) = match event {
            HostEvent::Char(value) => ("input", json!({"event": "char", "value": value})),
            HostEvent::Backspace => ("input", json!({"event": "backspace"})),
            HostEvent::Space => ("input", json!({"event": "space", "selection_intent": intent})),
            HostEvent::Enter => ("input", json!({"event": "enter"})),
            HostEvent::Escape => ("input", json!({"event": "escape"})),
            HostEvent::Select(index) => ("input", json!({"event": "select", "index": index, "selection_intent": intent})),
            HostEvent::MoveSelection(delta) => ("move", json!({"delta": delta})),
            HostEvent::MovePage(delta) => ("page", json!({"delta": delta})),
        };
        let (frame, payload) = self.utility_command(command, payload)?;
        if payload["mode"] == "tool" {
            return self.open_utility_toolbar("emoji");
        }
        self.acknowledge_utility_commit(frame, &payload, append)
    }

    #[cfg(windows)]
    fn acknowledge_utility_commit(
        &mut self,
        mut frame: DesktopSnapshot,
        payload: &serde_json::Value,
        append: impl FnOnce(&str) -> bool,
    ) -> Result<DesktopSnapshot, String> {
        use serde_json::json;
        if let Some(plan) = payload.get("commit_plan").filter(|plan| !plan.is_null()) {
            let plan_id = plan["id"].as_u64().ok_or("utility plan has no ID")?;
            let valid = plan["target_token"].as_u64() == Some(self.utility_target);
            let text = plan["text"].as_str().ok_or("utility plan has no text")?;
            let applied = valid && append(text);
            self.utility_command("commit_applied", json!({"plan_id": plan_id, "applied": applied}))?;
            if !applied {
                return Err("utility output was not applied".to_owned());
            }
            frame.commit = text.to_owned();
        }
        Ok(frame)
    }

    #[cfg(windows)]
    fn open_utility_toolbar(&mut self, kind: &str) -> Result<DesktopSnapshot, String> {
        let (frame, payload) = self.utility_command("open", serde_json::json!({"kind": kind}))?;
        Ok(self.install_utility_toolbar(frame, kind, &payload))
    }

    #[cfg(windows)]
    fn install_utility_toolbar(&mut self, mut frame: DesktopSnapshot, kind: &str, payload: &serde_json::Value) -> DesktopSnapshot {
        let items = payload["items"].as_array().into_iter().flatten().filter_map(|item| {
            Some(UtilityToolItem {
                token: item["token"].as_u64()?.to_string(),
                label: item["label"].as_str()?.to_owned(),
                text: item["text"].as_str()?.to_owned(),
            })
        }).collect();
        let notice = match payload["notice"].as_str() {
            Some("Emoji resource is unavailable") => "Emoji／符号资源不可用",
            Some(message) => message,
            None => "",
        };
        self.utility_toolbar = Some(UtilityToolbar {
            kind: kind.to_owned(), query: payload["query"].as_str().unwrap_or_default().to_owned(),
            items, has_more: payload["has_more"].as_bool().unwrap_or(false), notice: notice.to_owned(),
        });
        frame.utility_toolbar.clone_from(&self.utility_toolbar);
        frame.commit.clear();
        frame
    }

    #[cfg(windows)]
    pub(crate) fn utility_toolbar_action(
        &mut self,
        action: &str,
        value: &str,
        append: impl FnOnce(&str) -> bool,
    ) -> Result<DesktopSnapshot, String> {
        use serde_json::json;
        let current = self.utility_toolbar.as_ref().ok_or("输入工具栏未打开")?;
        let kind = current.kind.clone();
        match action {
            "open" if matches!(value, "emoji" | "symbol") => self.open_utility_toolbar(value),
            "search" if value.len() <= 256 => {
                let (frame, payload) = self.utility_command("search", json!({"query": value}))?;
                Ok(self.install_utility_toolbar(frame, &kind, &payload))
            }
            "previous" | "next" => {
                let delta = if action == "previous" { -1 } else { 1 };
                let (frame, payload) = self.utility_command("page", json!({"delta": delta}))?;
                Ok(self.install_utility_toolbar(frame, &kind, &payload))
            }
            "select" if current.items.iter().any(|item| item.token == value) => {
                let token = value.parse::<u64>().map_err(|_| "无效的输入工具候选")?;
                let (frame, payload) = self.utility_command("select", json!({"token": token}))?;
                let mut frame = self.acknowledge_utility_commit(frame, &payload, append)?;
                if frame.commit.is_empty() {
                    return Err("输入工具候选已失效".to_owned());
                }
                self.utility_command("close", json!({}))?;
                self.utility_toolbar = None;
                frame.utility_toolbar = None;
                Ok(frame)
            }
            "close" => {
                let (mut frame, _) = self.utility_command("close", json!({}))?;
                self.utility_toolbar = None;
                frame.commit.clear();
                Ok(frame)
            }
            _ => Err("无效的输入工具操作".to_owned()),
        }
    }

    #[cfg(windows)]
    fn utility_command(
        &mut self,
        command: &str,
        payload: serde_json::Value,
    ) -> Result<(DesktopSnapshot, serde_json::Value), String> {
        let bytes = serde_json::to_vec(&serde_json::json!({
            "version": ffi::LX_UTILITIES_VERSION, "command": command, "payload": payload,
            "target_token": self.utility_target, "now_ms": self.now_ms(), "secure": false,
        })).map_err(|error| error.to_string())?;
        let len = u32::try_from(bytes.len()).map_err(|_| "utility command is too large")?;
        let mut frame = ptr::null();
        // SAFETY: the handle and command bytes remain live. The frame is borrowed from Core.
        let status = unsafe { ffi::host::lx_host_utilities_v1(self.handle.as_ptr(), bytes.as_ptr(), len, &mut frame) };
        if status != LxStatus::Ok || frame.is_null() {
            return Err(format!("lx_host_utilities_v1 ({command}) returned {status:?}"));
        }
        // SAFETY: the successful ABI result is valid until the next host call. Copy the payload
        // first since copy_frame also calls back into the ABI.
        let frame = unsafe { *frame };
        if frame.payload.is_null() || frame.payload_len == 0 {
            return Err("utility frame has no payload".to_owned());
        }
        let payload = unsafe { std::slice::from_raw_parts(frame.payload, frame.payload_len as usize) };
        let payload = serde_json::from_slice(payload).map_err(|error| error.to_string())?;
        Ok((copy_frame(self.handle, frame.frame)?, payload))
    }

    pub(crate) fn current_frame(&self) -> Result<DesktopSnapshot, String> {
        let mut frame = ptr::null();
        // SAFETY: the handle is live and frame is writable.
        let status = unsafe { lx_host_current_frame(self.handle.as_ptr(), &mut frame) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_current_frame returned {status:?}"));
        }
        let mut snapshot = copy_frame(self.handle, frame)?;
        #[cfg(windows)]
        snapshot.utility_toolbar.clone_from(&self.utility_toolbar);
        Ok(snapshot)
    }

    pub(crate) fn observe_expression_output(
        &mut self,
        receipt_id: u64,
        generation: u64,
        field_scope: u64,
    ) -> Result<(), String> {
        let now_ms = u64::try_from(self.started.elapsed().as_millis()).unwrap_or(u64::MAX);
        let status = unsafe {
            lx_host_observe_expression_output(
                self.handle.as_ptr(),
                receipt_id,
                generation,
                field_scope,
                now_ms,
                1,
            )
        };
        if status == LxStatus::Ok {
            Ok(())
        } else {
            Err(format!(
                "lx_host_observe_expression_output returned {status:?}"
            ))
        }
    }

    pub(crate) fn clear_expression_memory(&mut self) -> Result<(), String> {
        let status = unsafe { lx_host_clear_expression_memory(self.handle.as_ptr()) };
        if status == LxStatus::Ok {
            Ok(())
        } else {
            Err(format!(
                "lx_host_clear_expression_memory returned {status:?}"
            ))
        }
    }

    pub(crate) fn persist(&mut self) -> Result<(), String> {
        // SAFETY: the handle is live and serially accessed through &mut self.
        let status = unsafe { lx_host_persist(self.handle.as_ptr()) };
        if status == LxStatus::Ok {
            Ok(())
        } else {
            Err(format!("lx_host_persist returned {status:?}"))
        }
    }

    #[cfg(windows)]
    pub(crate) fn local_statistics_day() -> u32 {
        // SAFETY: GetLocalTime returns an owned system-time value.
        let time = unsafe { windows::Win32::System::SystemInformation::GetLocalTime() };
        u32::from(time.wYear) * 10_000 + u32::from(time.wMonth) * 100 + u32::from(time.wDay)
    }

    #[cfg(not(windows))]
    pub(crate) fn local_statistics_day() -> u32 {
        0
    }

    pub(crate) fn set_statistics_day(&mut self, day: u32) -> bool {
        // SAFETY: this adapter owns the live handle and has exclusive access.
        unsafe { ffi::lx_host_set_statistics_day(self.handle.as_ptr(), day) == LxStatus::Ok }
    }

    pub(crate) fn begin_statistics_commit(&mut self, day: u32) {
        // SAFETY: the host is exclusively owned by this adapter.
        unsafe { ffi::host::begin_deferred_statistics(self.handle.as_ptr(), day) };
    }

    pub(crate) fn finish_statistics_commit(&mut self, verified_generation: Option<u64>) {
        // SAFETY: the host is exclusively owned by this adapter.
        unsafe { ffi::host::finish_deferred_statistics(self.handle.as_ptr(), verified_generation) };
    }

    pub(crate) fn record_direct_statistics(&mut self, day: u32, text: &str) {
        let Ok(len) = u32::try_from(text.len()) else { return };
        if day == 0 || !self.set_statistics_day(day) { return; }
        let text = ffi::abi::LxBytes { ptr: text.as_ptr(), len, _pad: 0 };
        // SAFETY: the bytes remain live for the duration of the owned host call.
        unsafe { ffi::lx_host_record_text_commit(self.handle.as_ptr(), text, 1) };
        self.set_statistics_day(0);
    }

    pub(crate) fn record_visible_english(&mut self, day: u32, frame: &DesktopSnapshot) {
        if day == 0 || !frame.candidates.iter().any(|item| item.flags & ffi::abi::LX_CAND_FLAG_ENGLISH != 0)
            || !self.set_statistics_day(day)
        {
            return;
        }
        for item in &frame.candidates {
            if item.flags & ffi::abi::LX_CAND_FLAG_ENGLISH == 0 { continue; }
            let Ok(len) = u32::try_from(item.text.len()) else { continue };
            let word = ffi::abi::LxBytes { ptr: item.text.as_ptr(), len, _pad: 0 };
            // SAFETY: the word is live and drawn from this host's visible frame.
            unsafe { ffi::lx_host_record_english_exposure(self.handle.as_ptr(), frame.generation, word) };
        }
        self.set_statistics_day(0);
    }

    pub(crate) fn detailed_statistics(&mut self, day: u32) -> Option<ffi::abi::LxStatisticsSummary> {
        let mut summary = ffi::abi::LxStatisticsSummary {
            size: size_of::<ffi::abi::LxStatisticsSummary>() as u32,
            version: ffi::abi::LX_STATISTICS_VERSION,
            ..Default::default()
        };
        if !self.set_statistics_day(day) {
            return None;
        }
        // SAFETY: summary is writable, initialized, and uses the required ABI version.
        let status = unsafe { ffi::lx_host_statistics(self.handle.as_ptr(), &mut summary) };
        let _ = self.set_statistics_day(0);
        (status == LxStatus::Ok && summary.available != 0).then_some(summary)
    }

    pub(crate) fn learning_statistics(&mut self) -> Result<LearningStatistics, String> {
        let mut raw = LxLearningStatistics {
            size: size_of::<LxLearningStatistics>() as u32,
            version: LX_LEARNING_STATISTICS_VERSION,
            learning_enabled: 0,
            statistics_clear_pending: 0,
            user_words: 0,
            counts: 0,
            ngrams: 0,
            tick: 0,
            dropped_entries: 0,
            skipped_lines: 0,
            blocked_files: 0,
            corrupt_files: 0,
        };
        // SAFETY: the handle is live and raw has the required initialized versioned header.
        let status = unsafe { lx_host_learning_statistics(self.handle.as_ptr(), &mut raw) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_learning_statistics returned {status:?}"));
        }
        Ok(learning_statistics(raw))
    }

    pub(crate) fn clear_learning_statistics(
        &mut self,
    ) -> Result<(LearningStatistics, DesktopSnapshot), String> {
        let mut frame = ptr::null();
        // SAFETY: the handle is live and frame is writable.
        let status = unsafe { lx_host_clear_learning_statistics(self.handle.as_ptr(), &mut frame) };
        if status != LxStatus::Ok {
            return Err(format!(
                "lx_host_clear_learning_statistics returned {status:?}"
            ));
        }
        let snapshot = copy_frame(self.handle, frame)?;
        let statistics = self.learning_statistics()?;
        Ok((statistics, snapshot))
    }

    pub(crate) fn clear_personal_expressions(
        &mut self,
    ) -> Result<(LearningStatistics, DesktopSnapshot), String> {
        let mut frame = ptr::null();
        // SAFETY: the handle is live and frame is writable.
        let status =
            unsafe { lx_host_clear_personal_expressions(self.handle.as_ptr(), &mut frame) };
        if status != LxStatus::Ok {
            return Err(format!(
                "lx_host_clear_personal_expressions returned {status:?}"
            ));
        }
        let snapshot = copy_frame(self.handle, frame)?;
        let statistics = self.learning_statistics()?;
        Ok((statistics, snapshot))
    }

    pub(crate) fn validate_settings(config: &DesktopConfig) -> Result<u32, FfiHostError> {
        if !(1..=64).contains(&config.page_size) {
            return Err(FfiHostError::new(
                "configError",
                format!("page_size must be in 1..=64, got {}", config.page_size),
            ));
        }
        if config.selection_threshold > 4 {
            return Err(FfiHostError::new(
                "configError",
                format!(
                    "selection_threshold must be in 0..=4 (0 is off), got {}",
                    config.selection_threshold
                ),
            ));
        }
        scheme_code(&config.input_scheme)
            .map_err(|message| FfiHostError::new("configError", message))
    }

    fn configure_auxiliary(&mut self, settings: &crate::types::AuxiliarySettings) -> Result<(), String> {
        let config = ffi::LxAuxiliaryConfig {
            size: size_of::<ffi::LxAuxiliaryConfig>() as u32,
            version: ffi::LX_AUXILIARY_VERSION,
            enabled: u32::from(settings.enabled),
            trigger: u32::from(settings.trigger_byte()),
            show_annotations: u32::from(settings.show_annotations),
            keep_empty: u32::from(settings.keep_empty),
            reserved0: 0,
            reserved1: 0,
        };
        let status = unsafe { ffi::lx_host_set_auxiliary_config(self.handle.as_ptr(), &config) };
        if status != LxStatus::Ok {
            return Err(format!("辅助码设置无法应用：{status:?}"));
        }
        self.auxiliary_settings = settings.clone();
        Ok(())
    }

    pub(crate) fn load_auxiliary(&mut self, path: Option<&Path>, rule: u32) -> Result<DesktopSnapshot, String> {
        let path = path.map(path_text).transpose()?;
        let path = path.as_deref().map(borrowed_bytes).transpose()?.unwrap_or_else(empty_bytes);
        let mut stats = std::mem::MaybeUninit::uninit();
        // SAFETY: exclusive handle, live path bytes, and writable stats storage.
        let status = unsafe { ffi::lx_host_load_auxiliary_table(self.handle.as_ptr(), path, rule, stats.as_mut_ptr()) };
        if status != LxStatus::Ok {
            return Err(format!("辅助词库无法载入：{status:?}"));
        }
        self.current_frame()
    }

    pub(crate) fn accepts_input_key(&self, key: u8) -> bool {
        let mut accepted = 0;
        // SAFETY: exclusive adapter owns the live handle; query does not mutate composition.
        let status = unsafe { ffi::host::lx_host_can_accept_input_key(self.handle.as_ptr(), key, &mut accepted) };
        status == LxStatus::Ok && accepted != 0
    }

    pub(crate) fn apply_settings(
        &mut self,
        next: &DesktopConfig,
    ) -> Result<Option<DesktopSnapshot>, FfiHostError> {
        let scheme = Self::validate_settings(next)?;
        let old = self.raw_settings().map_err(engine_error)?;
        let old_threshold = self.selection_threshold;
        let fuzzy_mask = fuzzy_mask(next);
        let learning_enabled = next.workbench_learning_enabled();
        let result = self.apply_changed_settings(
            &old,
            scheme,
            next.jianpin_enabled,
            u32::from(next.page_size),
            fuzzy_mask,
            learning_enabled,
            next.selection_threshold,
        );
        let result = result.and_then(|frame| {
            if self.auxiliary_settings == next.auxiliary {
                return Ok(frame);
            }
            self.configure_auxiliary(&next.auxiliary).map_err(engine_error)?;
            Ok(Some(self.current_frame().map_err(engine_error)?))
        });
        match result {
            Ok(frame) => {
                self.learning_enabled = learning_enabled;
                Ok(frame)
            }
            Err(error) => {
                self.restore_settings(&old, old_threshold);
                self.learning_enabled = old.learning_enabled != 0;
                Err(error)
            }
        }
    }

    fn apply_changed_settings(
        &mut self,
        old: &LxHostSettings,
        scheme: u32,
        jianpin: bool,
        page_size: u32,
        fuzzy: u32,
        learning: bool,
        selection_threshold: u32,
    ) -> Result<Option<DesktopSnapshot>, FfiHostError> {
        let mut frame = None;
        if old.scheme != scheme {
            frame = Some(self.set_scheme(scheme)?);
        }
        if old.jianpin_enabled != u32::from(jianpin) {
            frame = Some(self.set_jianpin(jianpin)?);
        }
        if old.page_size != page_size {
            frame = Some(self.set_page_size(page_size)?);
        }
        if old.fuzzy_mask != fuzzy {
            frame = Some(self.set_fuzzy_mask(fuzzy)?);
        }
        if (old.learning_enabled != 0) != learning {
            self.set_learning(learning)?;
        }
        if self.selection_threshold != selection_threshold {
            self.set_selection_threshold(selection_threshold)?;
        }
        Ok(frame)
    }

    fn restore_settings(&mut self, old: &LxHostSettings, old_threshold: u32) {
        let _ = self.set_scheme(old.scheme);
        let _ = self.set_jianpin(old.jianpin_enabled != 0);
        let _ = self.set_page_size(old.page_size);
        let _ = self.set_fuzzy_mask(old.fuzzy_mask);
        let _ = self.set_learning(old.learning_enabled != 0);
        let _ = self.set_selection_threshold(old_threshold);
    }

    fn set_selection_threshold(&mut self, threshold: u32) -> Result<(), FfiHostError> {
        if threshold > 4 {
            return Err(FfiHostError::new(
                "configError",
                format!("selection_threshold must be in 0..=4 (0 is off), got {threshold}"),
            ));
        }
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status = unsafe { lx_host_set_selection_threshold(self.handle.as_ptr(), threshold) };
        if status == LxStatus::Ok {
            self.selection_threshold = threshold;
            Ok(())
        } else {
            Err(FfiHostError::new(
                "engineError",
                format!("lx_host_set_selection_threshold returned {status:?}"),
            ))
        }
    }

    fn set_scheme(&mut self, scheme: u32) -> Result<DesktopSnapshot, FfiHostError> {
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status = unsafe { lx_host_set_scheme(self.handle.as_ptr(), scheme) };
        self.frame_after_setter("lx_host_set_scheme", status)
    }

    fn set_jianpin(&mut self, enabled: bool) -> Result<DesktopSnapshot, FfiHostError> {
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status = unsafe { lx_host_set_jianpin(self.handle.as_ptr(), u32::from(enabled)) };
        self.frame_after_setter("lx_host_set_jianpin", status)
    }

    fn set_page_size(&mut self, page_size: u32) -> Result<DesktopSnapshot, FfiHostError> {
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status = unsafe { lx_host_set_page_size(self.handle.as_ptr(), page_size) };
        self.frame_after_setter("lx_host_set_page_size", status)
    }

    fn set_fuzzy_mask(&mut self, mask: u32) -> Result<DesktopSnapshot, FfiHostError> {
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status = unsafe { lx_host_set_fuzzy_mask(self.handle.as_ptr(), mask) };
        self.frame_after_setter("lx_host_set_fuzzy_mask", status)
    }

    fn frame_after_setter(
        &self,
        setter: &str,
        status: LxStatus,
    ) -> Result<DesktopSnapshot, FfiHostError> {
        if status != LxStatus::Ok {
            return Err(FfiHostError::new(
                "engineError",
                format!("{setter} returned {status:?}"),
            ));
        }
        // This deep copy must immediately follow each successful non-learning setter.
        self.current_frame().map_err(engine_error)
    }

    pub(crate) fn set_learning(&mut self, enabled: bool) -> Result<(), FfiHostError> {
        if self.learning_enabled == enabled {
            return Ok(());
        }
        // SAFETY: the handle is live and exclusively accessed through this adapter.
        let status =
            unsafe { lx_host_set_learning_enabled(self.handle.as_ptr(), u32::from(enabled)) };
        if status == LxStatus::Ok {
            self.learning_enabled = enabled;
            Ok(())
        } else {
            Err(FfiHostError::new(
                "engineError",
                format!("lx_host_set_learning_enabled returned {status:?}"),
            ))
        }
    }

    fn raw_settings(&self) -> Result<LxHostSettings, String> {
        let mut settings = LxHostSettings {
            size: size_of::<LxHostSettings>() as u32,
            version: LX_SETTINGS_VERSION,
            scheme: 0,
            jianpin_enabled: 0,
            page_size: 0,
            max_candidates: 0,
            fuzzy_mask: 0,
            learning_enabled: 0,
            runtime_mutable_mask: 0,
            restart_required_mask: 0,
            reserved0: 0,
            reserved1: 0,
        };
        // SAFETY: the handle is live and settings points to writable storage.
        let status = unsafe { lx_host_settings(self.handle.as_ptr(), &mut settings) };
        if status == LxStatus::Ok {
            Ok(settings)
        } else {
            Err(format!("lx_host_settings returned {status:?}"))
        }
    }

    pub(crate) fn reconcile_settings(
        &self,
        retained: &DesktopConfig,
    ) -> Result<DesktopConfig, String> {
        let settings = self.raw_settings()?;
        let mut reconciled = retained.clone();
        reconciled.input_scheme = scheme_name(settings.scheme)?.to_owned();
        reconciled.jianpin_enabled = settings.jianpin_enabled != 0;
        reconciled.page_size = u8::try_from(settings.page_size)
            .map_err(|_| "lx_host_settings returned an invalid page size".to_owned())?;
        reconciled.fuzzy = config_fuzzy(settings.fuzzy_mask);
        if !retained.privacy_mode {
            reconciled.learning_paused = settings.learning_enabled == 0;
        }
        reconciled.selection_threshold = self.selection_threshold;
        Ok(reconciled)
    }

    pub(crate) fn info(&self) -> Result<DesktopInfo, String> {
        let mut dictionary = LxDictionaryInfo {
            size: size_of::<LxDictionaryInfo>() as u32,
            version: LX_DICTIONARY_INFO_VERSION,
            entry_count: 0,
            key_count: 0,
            has_language_model: 0,
            has_learner: 0,
            dict_path: empty_bytes(),
        };
        // SAFETY: the handle is live and dictionary points to writable storage.
        let status = unsafe { lx_host_dictionary_info(self.handle.as_ptr(), &mut dictionary) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_dictionary_info returned {status:?}"));
        }
        // The path is borrowed only until the next call on this handle; copy it now.
        let dictionary_path = copy_bytes(dictionary.dict_path)?;
        let settings = self.raw_settings()?;
        let mut scheme = LxSchemeInfo {
            size: size_of::<LxSchemeInfo>() as u32,
            version: LX_SCHEME_INFO_VERSION,
            code: 0,
            reserved0: 0,
            protocol_key: empty_bytes(),
        };
        // SAFETY: the handle is live and scheme points to writable storage.
        let status =
            unsafe { lx_host_scheme_info(self.handle.as_ptr(), settings.scheme, &mut scheme) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_scheme_info returned {status:?}"));
        }
        let scheme_name = copy_bytes(scheme.protocol_key)?;
        Ok(DesktopInfo {
            dictionary_path,
            entry_count: dictionary.entry_count,
            key_count: dictionary.key_count,
            has_language_model: dictionary.has_language_model != 0,
            has_learner: dictionary.has_learner != 0,
            scheme: scheme_name,
            scheme_code: scheme.code,
        })
    }

    pub(crate) fn set_learning_write_disabled(&mut self, disabled: bool) {
        self.learning_write_disabled = disabled;
    }
}

impl Drop for FfiHost {
    fn drop(&mut self) {
        // Core's panic-hook guard cannot be entered while this thread is already unwinding.
        if std::thread::panicking() {
            return;
        }
        if self.learning_enabled && !self.learning_write_disabled {
            let _ = self.persist();
        }
        // SAFETY: this is the unique owning adapter and Drop runs exactly once.
        unsafe { lx_host_destroy(self.handle.as_ptr()) };
    }
}

fn source_status(
    resource: &OptionalResourcePath,
    requested: bool,
    limit: usize,
    validate: fn(&[u8]) -> Result<(), String>,
) -> SupplementalSourceStatus {
    let mut status = SupplementalSourceStatus {
        path: resource
            .path
            .as_ref()
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_default(),
        error: resource.error.clone(),
        ..SupplementalSourceStatus::default()
    };
    let result = (|| {
        let path = resource.path.as_ref().ok_or_else(|| {
            if resource.error.is_empty() {
                "resource is unavailable".to_owned()
            } else {
                resource.error.clone()
            }
        })?;
        let text = path_text(path)?;
        if !path.is_absolute() || text.contains('\0') {
            return Err("resource path must be absolute UTF-8 without NUL".to_owned());
        }
        let file = File::open(path).map_err(|_| "resource could not be read".to_owned())?;
        if file
            .metadata()
            .map_err(|_| "resource metadata is unavailable".to_owned())?
            .len()
            > limit as u64
        {
            return Err(format!("resource exceeds {limit}-byte limit"));
        }
        let mut bytes = Vec::new();
        file.take(limit as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| "resource could not be read".to_owned())?;
        if bytes.len() > limit {
            return Err(format!("resource exceeds {limit}-byte limit"));
        }
        validate(&bytes)
    })();
    match result {
        Ok(()) => {
            status.available = true;
            status.enabled = requested;
            status.error.clear();
        }
        Err(error) => status.error = error,
    }
    status
}

fn learning_statistics(raw: LxLearningStatistics) -> LearningStatistics {
    LearningStatistics {
        learning_enabled: raw.learning_enabled != 0,
        statistics_clear_pending: raw.statistics_clear_pending != 0,
        user_words: raw.user_words,
        counts: raw.counts,
        ngrams: raw.ngrams,
        tick: raw.tick,
        dropped_entries: raw.dropped_entries,
        skipped_lines: raw.skipped_lines,
        blocked_files: raw.blocked_files,
        corrupt_files: raw.corrupt_files,
    }
}

fn copy_frame(handle: NonNull<LxHost>, frame: *const LxFrame) -> Result<DesktopSnapshot, String> {
    if frame.is_null() {
        return Err("FFI returned a null frame".to_owned());
    }
    // SAFETY: a successful host call returns a frame valid until the next same-handle call.
    let frame = unsafe { &*frame };
    if frame.size as usize != size_of::<LxFrame>() || frame.version != LX_ABI_VERSION {
        return Err("FFI returned an invalid frame header".to_owned());
    }
    if frame.candidate_abi_version != LX_CANDIDATE_ABI_VERSION
        || frame.candidate_stride as usize != size_of::<ffi::LxCandidate>()
        || frame.candidate_count > LX_MAX_CANDIDATES_LIMIT
    {
        return Err("FFI returned an unsupported candidate layout".to_owned());
    }
    if frame.error_code != LxStatus::Ok as u32 {
        return Err(format!(
            "FFI frame contains error code {} at stage {}",
            frame.error_code, frame.error_stage
        ));
    }

    let mut preedit = Vec::new();
    if frame.preedit_count > 0 {
        if frame.preedit_ptr.is_null() {
            return Err("FFI frame has a null preedit array".to_owned());
        }
        // SAFETY: the validated live frame owns this array until the next host call.
        let items =
            unsafe { std::slice::from_raw_parts(frame.preedit_ptr, frame.preedit_count as usize) };
        preedit.reserve(items.len());
        for item in items {
            preedit.push(PreeditItem {
                text: copy_bytes(item.text)?,
                kind: item.kind,
            });
        }
    }
    let mut candidates = Vec::new();
    if frame.candidate_count > 0 {
        if frame.candidates_ptr.is_null() {
            return Err("FFI frame has a null candidate array".to_owned());
        }
        // SAFETY: the validated live frame owns this v2 array until the next host call.
        let items = unsafe {
            std::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize)
        };
        candidates.reserve(items.len());
        for item in items {
            candidates.push(CandidateItem {
                text: copy_bytes(item.text)?,
                auxiliary_annotation: String::new(),
                key_span: item.key_span,
                kind: item.kind,
                source: item.source,
                flags: item.flags,
            });
        }
    }
    let commit = copy_bytes(frame.commit)?;
    let generation = frame.generation;
    let window_start = frame.window_start;
    let highlight = frame.highlight;
    let has_more = frame.has_more != 0;
    let raw_kind = if preedit.iter().any(|item| item.kind == LX_PREEDIT_KIND_RAW) {
        LX_PREEDIT_KIND_RAW
    } else {
        ffi::LX_PREEDIT_KIND_PENDING
    };
    let raw_input = preedit
        .iter()
        .filter(|item| item.kind == raw_kind)
        .map(|item| item.text.as_str())
        .collect();
    let mut snapshot = DesktopSnapshot {
        generation,
        preedit,
        raw_input,
        candidates,
        window_start,
        highlight,
        has_more,
        commit,
        ..DesktopSnapshot::default()
    };

    let mut display = empty_bytes();
    // SAFETY: all frame borrows above were copied; output is writable for this call.
    let display_status =
        unsafe { lx_host_display_pinyin(handle.as_ptr(), generation, &mut display) };
    if display_status == LxStatus::Ok {
        snapshot.display_pinyin = copy_bytes(display)?;
    }

    let mut auxiliary = std::mem::MaybeUninit::uninit();
    // SAFETY: this generation is from the owned host; no mutation while copying view.
    if unsafe { ffi::lx_host_auxiliary_view(handle.as_ptr(), generation, auxiliary.as_mut_ptr()) } == LxStatus::Ok {
        let view = unsafe { auxiliary.assume_init() };
        snapshot.auxiliary_available = view.flags & ffi::LX_AUXILIARY_AVAILABLE != 0;
        snapshot.auxiliary_active = view.flags & ffi::LX_AUXILIARY_ACTIVE != 0;
        snapshot.auxiliary_code = copy_bytes(view.code)?;
        if view.window_start == window_start && view.row_count as usize == snapshot.candidates.len()
            && view.row_count != 0 && !view.annotations.is_null()
        {
            let annotations = unsafe { std::slice::from_raw_parts(view.annotations, view.row_count as usize) };
            for (candidate, value) in snapshot.candidates.iter_mut().zip(annotations) {
                candidate.auxiliary_annotation = copy_bytes(*value)?;
            }
        }
    }
    Ok(snapshot)
}

fn copy_bytes(bytes: LxBytes) -> Result<String, String> {
    if bytes.len == 0 {
        return Ok(String::new());
    }
    if bytes.ptr.is_null() {
        return Err("FFI returned null nonempty bytes".to_owned());
    }
    // SAFETY: the caller copies bytes only while their owning FFI result is valid.
    let bytes = unsafe { std::slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
    std::str::from_utf8(bytes)
        .map(str::to_owned)
        .map_err(|error| format!("FFI returned invalid UTF-8: {error}"))
}

fn path_text(path: &Path) -> Result<String, String> {
    let text = path
        .to_str()
        .ok_or_else(|| format!("path is not UTF-8: {}", path.display()))?;
    if text.contains('\0') || text.contains('\n') {
        return Err(format!(
            "path contains unsupported NUL or newline: {}",
            path.display()
        ));
    }
    Ok(text.to_owned())
}

fn borrowed_bytes(text: &str) -> Result<LxBytes, String> {
    Ok(LxBytes {
        ptr: text.as_ptr(),
        len: u32::try_from(text.len()).map_err(|_| "path is too long".to_owned())?,
        _pad: 0,
    })
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}
fn engine_error(message: String) -> FfiHostError {
    FfiHostError::new("engineError", message)
}

fn scheme_name(code: u32) -> Result<&'static str, String> {
    match code {
        0 => Ok("quanpin"),
        1 => Ok("xiaohe"),
        2 => Ok("ziranma"),
        3 => Ok("microsoft"),
        4 => Ok("sogou"),
        5 => Ok("abc"),
        6 => Ok("jiajia"),
        7 => Ok("ziguang"),
        _ => Err(format!(
            "lx_host_settings returned unsupported scheme: {code}"
        )),
    }
}

fn config_fuzzy(mask: u32) -> crate::types::FuzzyConfig {
    crate::types::FuzzyConfig {
        fuzzy_z_zh: mask & LX_FUZZY_Z_ZH != 0,
        fuzzy_c_ch: mask & LX_FUZZY_C_CH != 0,
        fuzzy_s_sh: mask & LX_FUZZY_S_SH != 0,
        fuzzy_n_l: mask & LX_FUZZY_N_L != 0,
        fuzzy_f_h: mask & LX_FUZZY_F_H != 0,
        fuzzy_r_l: mask & LX_FUZZY_R_L != 0,
        fuzzy_an_ang: mask & LX_FUZZY_AN_ANG != 0,
        fuzzy_en_eng: mask & LX_FUZZY_EN_ENG != 0,
        fuzzy_in_ing: mask & LX_FUZZY_IN_ING != 0,
        fuzzy_ian_iang: mask & LX_FUZZY_IAN_IANG != 0,
        fuzzy_uan_uang: mask & LX_FUZZY_UAN_UANG != 0,
    }
}

fn scheme_code(scheme: &str) -> Result<u32, String> {
    match scheme {
        "quanpin" => Ok(0),
        "xiaohe" => Ok(1),
        "ziranma" => Ok(2),
        "microsoft" => Ok(3),
        "sogou" => Ok(4),
        "abc" => Ok(5),
        "jiajia" => Ok(6),
        "ziguang" => Ok(7),
        _ => Err(format!("unsupported input scheme: {scheme}")),
    }
}

pub(crate) fn fuzzy_mask(config: &DesktopConfig) -> u32 {
    let fuzzy = &config.fuzzy;
    [
        (fuzzy.fuzzy_z_zh, LX_FUZZY_Z_ZH),
        (fuzzy.fuzzy_c_ch, LX_FUZZY_C_CH),
        (fuzzy.fuzzy_s_sh, LX_FUZZY_S_SH),
        (fuzzy.fuzzy_n_l, LX_FUZZY_N_L),
        (fuzzy.fuzzy_f_h, LX_FUZZY_F_H),
        (fuzzy.fuzzy_r_l, LX_FUZZY_R_L),
        (fuzzy.fuzzy_an_ang, LX_FUZZY_AN_ANG),
        (fuzzy.fuzzy_en_eng, LX_FUZZY_EN_ENG),
        (fuzzy.fuzzy_in_ing, LX_FUZZY_IN_ING),
        (fuzzy.fuzzy_ian_iang, LX_FUZZY_IAN_IANG),
        (fuzzy.fuzzy_uan_uang, LX_FUZZY_UAN_UANG),
    ]
    .into_iter()
    .fold(
        0,
        |mask, (enabled, bit)| {
            if enabled {
                mask | bit
            } else {
                mask
            }
        },
    )
}

#[cfg(test)]
mod source_ownership_tests {
    use super::*;

    #[test]
    fn path_text_rejects_newline_delimiter() {
        assert!(path_text(Path::new("dictionary\nextension.lx")).is_err());
    }

    #[test]
    fn path_text_rejects_nul_delimiter() {
        assert!(path_text(Path::new("dictionary\0extension.lx")).is_err());
    }

    #[test]
    fn rejected_provisional_handle_drop_cannot_publish_shared_learning() {
        let directory = std::env::temp_dir().join(format!(
            "lingxi-rejected-provisional-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let config = DesktopConfig {
            english_candidates_enabled: false,
            emoji_candidates_enabled: false,
            ..DesktopConfig::default()
        };
        let (mut active, _) = FfiHost::create(&config, &resources, &directory)
            .unwrap_or_else(|error| panic!("{}", error.message));
        active.set_learning_write_disabled(false);
        for byte in b"nihao" {
            active
                .process(HostEvent::Char(*byte), ffi::LX_SELECTION_INTENT_PASSIVE)
                .unwrap();
        }
        active
            .process(HostEvent::Select(1), ffi::LX_SELECTION_INTENT_EXPLICIT)
            .unwrap();
        active.persist().unwrap();
        let before = std::fs::read(directory.join("learning-current")).unwrap();
        let (rejected, _) = FfiHost::create(&config, &resources, &directory)
            .unwrap_or_else(|error| panic!("{}", error.message));
        // A second real learner has read the shared state but has not acquired write ownership.
        drop(rejected);
        assert_eq!(
            std::fs::read(directory.join("learning-current")).unwrap(),
            before
        );
        active.set_learning_write_disabled(true);
        drop(active);
        assert_eq!(
            std::fs::read(directory.join("learning-current")).unwrap(),
            before
        );
        std::fs::remove_dir_all(directory).unwrap();
    }
}

#[cfg(test)]
mod scheme_mapping_tests {
    use super::{scheme_code, scheme_name};

    #[test]
    fn shuangpin_mappings_round_trip_and_reject_unknown_values() {
        for (name, code) in [
            ("xiaohe", 1),
            ("ziranma", 2),
            ("microsoft", 3),
            ("sogou", 4),
            ("abc", 5),
            ("jiajia", 6),
            ("ziguang", 7),
        ] {
            assert_eq!(scheme_name(code), Ok(name));
            assert_eq!(scheme_code(name), Ok(code));
            assert_eq!(scheme_code(scheme_name(code).unwrap()), Ok(code));
            assert_eq!(scheme_name(scheme_code(name).unwrap()), Ok(name));
        }

        assert!(scheme_name(8).is_err());
        assert!(scheme_name(u32::MAX).is_err());
        assert!(scheme_code("not-a-scheme").is_err());
    }
}
