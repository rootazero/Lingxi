use crate::distribution::InstalledRelease;
use crate::resources::ResourcePaths;
use crate::types::{CandidateItem, DesktopConfig, DesktopInfo, DesktopSnapshot, PreeditItem};
use ffi::abi::LX_CANDIDATE_ABI_VERSION;
use ffi::ai_abi::lx_host_display_pinyin;
use ffi::{
    lx_host_create_with_domain, lx_host_current_frame, lx_host_destroy, lx_host_dictionary_info,
    lx_host_persist, lx_host_process, lx_host_scheme_info, lx_host_set_fuzzy_mask,
    lx_host_set_jianpin, lx_host_set_learning_enabled, lx_host_set_page_size, lx_host_set_scheme,
    lx_host_settings, LxBytes, LxDictionaryInfo, LxEvent, LxFrame, LxHost, LxHostConfig,
    LxHostSettings, LxSchemeInfo, LxStatus, LX_ABI_VERSION, LX_DICTIONARY_INFO_VERSION,
    LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_ENTER, LX_EV_ESCAPE, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION,
    LX_EV_SELECT, LX_EV_SPACE, LX_FUZZY_AN_ANG, LX_FUZZY_C_CH, LX_FUZZY_EN_ENG, LX_FUZZY_F_H,
    LX_FUZZY_IAN_IANG, LX_FUZZY_IN_ING, LX_FUZZY_N_L, LX_FUZZY_R_L, LX_FUZZY_S_SH,
    LX_FUZZY_UAN_UANG, LX_FUZZY_Z_ZH, LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT,
    LX_PREEDIT_KIND_RAW, LX_SCHEME_INFO_VERSION, LX_SETTINGS_VERSION,
};
use std::mem::size_of;
use std::path::Path;
use std::ptr::{self, NonNull};
use std::time::Instant;

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct AuxiliaryManifest {
    schema_version: u32,
    id: String,
    #[serde(rename = "tableSHA256")]
    table_sha256: String,
    source_kind: String,
    redistribution: String,
    license_evidence: String,
    word_rule: u32,
    format: String,
}

pub(crate) fn validate_dictionary_release(installed: &InstalledRelease) -> Result<(), String> {
    for resource in &installed.manifest.resources {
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
        if resource.kind != "auxiliary" {
            continue;
        }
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
            || !matches!(metadata.word_rule, 1 | 2)
        {
            return Err("Invalid auxiliary redistribution or format metadata".into());
        }
        let mut stats = ffi::LxAuxiliaryImportStats {
            size: size_of::<ffi::LxAuxiliaryImportStats>() as u32,
            version: 1,
            read: 0,
            usable: 0,
            skipped: 0,
            reserved: 0,
        };
        // SAFETY: bytes remains live and stats is an initialized writable result.
        let status =
            unsafe { ffi::lx_auxiliary_inspect_table(bytes, metadata.word_rule, &mut stats) };
        if status != LxStatus::Ok || stats.usable == 0 || stats.skipped != 0 {
            return Err("Invalid auxiliary table content".into());
        }
    }
    Ok(())
}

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
    pub(crate) fn create(
        config: &DesktopConfig,
        resources: &ResourcePaths,
        learning_dir: &Path,
    ) -> Result<(Self, DesktopSnapshot), FfiHostError> {
        if !(1..=64).contains(&config.page_size) {
            return Err(FfiHostError::new(
                "configError",
                format!("page_size must be in 1..=64, got {}", config.page_size),
            ));
        }
        let scheme = scheme_code(&config.input_scheme)
            .map_err(|message| FfiHostError::new("configError", message))?;
        for path in [&resources.base, &resources.domain] {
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
        let base = resource_path(&resources.base)?;
        let domain = resource_path(&resources.domain)?;
        let sidecar = |name: &str| -> Result<String, FfiHostError> {
            resources
                .base
                .parent()
                .map(|root| root.join(name))
                .filter(|p| p.is_file())
                .map(|p| resource_path(&p))
                .transpose()
                .map(|p| p.unwrap_or_default())
        };
        let english = sidecar("english-words.tsv")?;
        let emoji = sidecar("emoji-annotations.tsv")?;
        let learning_enabled = !config.learning_paused;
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
            english_path: borrowed_bytes(&english)
                .map_err(|message| FfiHostError::new("resourceError", message))?,
            emoji_path: borrowed_bytes(&emoji)
                .map_err(|message| FfiHostError::new("resourceError", message))?,
            english_candidates_enabled: u32::from(!english.is_empty()),
            emoji_candidates_enabled: u32::from(!emoji.is_empty()),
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
        let host = Self {
            handle,
            started: Instant::now(),
            learning_enabled,
            learning_write_disabled: false,
        };
        let snapshot = host
            .current_frame()
            .map_err(|message| FfiHostError::new("engineError", message))?;
        Ok((host, snapshot))
    }

    pub(crate) fn process(&mut self, event: HostEvent) -> Result<DesktopSnapshot, String> {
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
        let status = unsafe { lx_host_process(self.handle.as_ptr(), &event, &mut frame) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_process returned {status:?}"));
        }
        copy_frame(self.handle, frame)
    }

    pub(crate) fn current_frame(&self) -> Result<DesktopSnapshot, String> {
        let mut frame = ptr::null();
        // SAFETY: the handle is live and frame is writable.
        let status = unsafe { lx_host_current_frame(self.handle.as_ptr(), &mut frame) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_current_frame returned {status:?}"));
        }
        copy_frame(self.handle, frame)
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

    pub(crate) fn validate_settings(config: &DesktopConfig) -> Result<u32, FfiHostError> {
        if !(1..=64).contains(&config.page_size) {
            return Err(FfiHostError::new(
                "configError",
                format!("page_size must be in 1..=64, got {}", config.page_size),
            ));
        }
        scheme_code(&config.input_scheme)
            .map_err(|message| FfiHostError::new("configError", message))
    }

    pub(crate) fn apply_settings(
        &mut self,
        next: &DesktopConfig,
    ) -> Result<Option<DesktopSnapshot>, FfiHostError> {
        let scheme = Self::validate_settings(next)?;
        let old = self.raw_settings().map_err(engine_error)?;
        let fuzzy_mask = fuzzy_mask(next);
        let learning_enabled = !next.learning_paused;
        let result = self.apply_changed_settings(
            &old,
            scheme,
            next.jianpin_enabled,
            u32::from(next.page_size),
            fuzzy_mask,
            learning_enabled,
        );
        match result {
            Ok(frame) => {
                self.learning_enabled = learning_enabled;
                Ok(frame)
            }
            Err(error) => {
                self.restore_settings(&old);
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
        Ok(frame)
    }

    fn restore_settings(&mut self, old: &LxHostSettings) {
        let _ = self.set_scheme(old.scheme);
        let _ = self.set_jianpin(old.jianpin_enabled != 0);
        let _ = self.set_page_size(old.page_size);
        let _ = self.set_fuzzy_mask(old.fuzzy_mask);
        let _ = self.set_learning(old.learning_enabled != 0);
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

    fn set_learning(&mut self, enabled: bool) -> Result<(), FfiHostError> {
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
        reconciled.learning_paused = settings.learning_enabled == 0;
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
    path.to_str()
        .map(str::to_owned)
        .ok_or_else(|| format!("path is not UTF-8: {}", path.display()))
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

fn fuzzy_mask(config: &DesktopConfig) -> u32 {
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
