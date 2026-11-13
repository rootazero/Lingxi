//! Additive auxiliary-code configuration and frozen window metadata.

use std::fs::File;
use std::io::Read;
use std::mem::size_of;
use std::ptr;

use engine::{AuxiliaryConfig, AuxiliaryImportStats, AuxiliaryIndex, AuxiliaryWordRule, Frame};

use super::{
    LxHost, LxHostInner, clear_ai_borrow, clear_slice_borrow, ffi_guard, read_optional_path,
};
use crate::abi::{LxBytes, LxStatus};

pub const LX_AUXILIARY_VERSION: u32 = 1;
pub const LX_AUXILIARY_ENABLED: u32 = 1;
pub const LX_AUXILIARY_AVAILABLE: u32 = 2;
pub const LX_AUXILIARY_ACTIVE: u32 = 4;
pub const LX_AUXILIARY_ANNOTATIONS: u32 = 8;
pub const LX_AUXILIARY_KEEP_EMPTY: u32 = 16;
pub const LX_AUXILIARY_RULE_NONE: u32 = 0;
pub const LX_AUXILIARY_RULE_FIRST_LAST: u32 = 1;
pub const LX_AUXILIARY_RULE_STROKE: u32 = 2;
const MAX_TABLE_BYTES: u64 = 16 * 1024 * 1024;

/// Versioned runtime options; does not change LxHostConfig.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAuxiliaryConfig {
    pub size: u32,
    pub version: u32,
    pub enabled: u32,
    pub trigger: u32,
    pub show_annotations: u32,
    pub keep_empty: u32,
    pub reserved0: u32,
    pub reserved1: u32,
}

/// Import preview counts. Inspecting a table never changes a host.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAuxiliaryImportStats {
    pub size: u32,
    pub version: u32,
    pub read: u32,
    pub usable: u32,
    pub skipped: u32,
    pub reserved: u32,
}

/// Borrowed metadata for exactly one already-published candidate window.
/// Copy strings before any subsequent mutable call on this host.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAuxiliaryView {
    pub size: u32,
    pub version: u32,
    pub generation: u64,
    pub window_start: u32,
    pub row_count: u32,
    pub flags: u32,
    pub trigger: u32,
    pub code: LxBytes,
    pub annotations: *const LxBytes,
}

pub(super) struct AuxiliaryStore {
    code: String,
    labels: Vec<String>,
    rows: Vec<LxBytes>,
    view: LxAuxiliaryView,
}

impl Default for AuxiliaryStore {
    fn default() -> Self {
        Self {
            code: String::new(),
            labels: Vec::new(),
            rows: Vec::new(),
            view: LxAuxiliaryView {
                size: size_of::<LxAuxiliaryView>() as u32,
                version: LX_AUXILIARY_VERSION,
                generation: 0,
                window_start: 0,
                row_count: 0,
                flags: LX_AUXILIARY_KEEP_EMPTY,
                trigger: u32::from(b';'),
                code: bytes(&[]),
                annotations: ptr::null(),
            },
        }
    }
}

impl AuxiliaryStore {
    pub(super) fn freeze(
        &mut self,
        engine: &engine::Engine,
        frame: &Frame,
        generation: u64,
        start: u32,
        count: u32,
    ) {
        let snapshot = engine.auxiliary_snapshot();
        self.code = snapshot.code;
        self.labels = frame
            .candidates
            .iter()
            .map(|candidate| {
                if !matches!(
                    candidate.kind,
                    engine::CandidateKind::Sentence
                        | engine::CandidateKind::Word
                        | engine::CandidateKind::Char
                        | engine::CandidateKind::PersonalExpression { .. }
                        | engine::CandidateKind::Completion
                ) {
                    return String::new();
                }
                engine
                    .auxiliary_annotation(engine.resolve(&candidate.text))
                    .unwrap_or_default()
            })
            .collect();
        self.rows = self
            .labels
            .iter()
            .map(|label| bytes(label.as_bytes()))
            .collect();
        self.view = LxAuxiliaryView {
            size: size_of::<LxAuxiliaryView>() as u32,
            version: LX_AUXILIARY_VERSION,
            generation,
            window_start: start,
            row_count: count,
            flags: (u32::from(snapshot.enabled) * LX_AUXILIARY_ENABLED)
                | (u32::from(snapshot.available) * LX_AUXILIARY_AVAILABLE)
                | (u32::from(snapshot.active) * LX_AUXILIARY_ACTIVE)
                | (u32::from(snapshot.show_annotations) * LX_AUXILIARY_ANNOTATIONS)
                | (u32::from(snapshot.keep_empty) * LX_AUXILIARY_KEEP_EMPTY),
            trigger: u32::from(snapshot.trigger),
            code: bytes(self.code.as_bytes()),
            annotations: if count == 0 {
                ptr::null()
            } else {
                self.rows[start as usize..].as_ptr()
            },
        };
    }
}

fn bytes(value: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if value.is_empty() {
            ptr::null()
        } else {
            value.as_ptr()
        },
        len: value.len() as u32,
        _pad: 0,
    }
}

fn stats(value: AuxiliaryImportStats) -> LxAuxiliaryImportStats {
    LxAuxiliaryImportStats {
        size: size_of::<LxAuxiliaryImportStats>() as u32,
        version: LX_AUXILIARY_VERSION,
        read: value.read,
        usable: value.usable,
        skipped: value.skipped,
        reserved: 0,
    }
}

unsafe fn load_index(path: LxBytes, rule: u32) -> Result<AuxiliaryIndex, LxStatus> {
    let rule = match rule {
        LX_AUXILIARY_RULE_NONE => AuxiliaryWordRule::None,
        LX_AUXILIARY_RULE_FIRST_LAST => AuxiliaryWordRule::FirstLast,
        LX_AUXILIARY_RULE_STROKE => AuxiliaryWordRule::Stroke,
        _ => return Err(LxStatus::InvalidArgument),
    };
    // SAFETY: caller provides readable path bytes for this call; helper validates UTF-8/absolute path.
    let path = unsafe { read_optional_path(path) }?.ok_or(LxStatus::InvalidArgument)?;
    let file = File::open(path).map_err(|_| LxStatus::NotFound)?;
    if file.metadata().map_err(|_| LxStatus::Internal)?.len() > MAX_TABLE_BYTES {
        return Err(LxStatus::InvalidArgument);
    }
    let mut input = Vec::new();
    file.take(MAX_TABLE_BYTES + 1)
        .read_to_end(&mut input)
        .map_err(|_| LxStatus::Internal)?;
    if input.len() as u64 > MAX_TABLE_BYTES {
        return Err(LxStatus::InvalidArgument);
    }
    let input = std::str::from_utf8(&input).map_err(|_| LxStatus::InvalidUtf8)?;
    AuxiliaryIndex::parse(input, rule).map_err(|_| LxStatus::InvalidArgument)
}

impl LxHostInner {
    fn publish_auxiliary_change(&mut self) -> Result<(), LxStatus> {
        self.invalidate_candidates();
        self.generation = self.generation.wrapping_add(1);
        self.window_start = 0;
        self.highlight = 0;
        self.view_limit = 0;
        let frame = self.engine.frame();
        self.preedit.clone_from(&frame.preedit);
        self.truncated = frame.truncated;
        self.publish_frame(&frame, self.window_limit())?;
        Ok(())
    }
}

/// Apply validated runtime auxiliary settings and publish the resulting frame.
///
/// # Safety
/// host is a live, exclusively used handle; config points to at least its size/version prefix,
/// and to the complete structure when size matches LxAuxiliaryConfig.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_auxiliary_config(
    host: *mut LxHost,
    config: *const LxAuxiliaryConfig,
) -> LxStatus {
    // SAFETY: null handles are accepted by borrow-clear helpers; other handles satisfy caller contract.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if host.is_null() || config.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: caller guarantees a readable two-u32 prefix.
            let prefix = unsafe { ptr::read(config.cast::<[u32; 2]>()) };
            if prefix != [size_of::<LxAuxiliaryConfig>() as u32, LX_AUXILIARY_VERSION] {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: size/version matched, caller guarantees full readable config.
            let config = unsafe { ptr::read(config) };
            if config.enabled > 1
                || config.show_annotations > 1
                || config.keep_empty > 1
                || config.trigger > u8::MAX as u32
                || config.reserved0 != 0
                || config.reserved1 != 0
            {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: live exclusive host checked above.
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let config = AuxiliaryConfig {
                enabled: config.enabled != 0,
                trigger: config.trigger as u8,
                show_annotations: config.show_annotations != 0,
                keep_empty: config.keep_empty != 0,
            };
            let before = inner.engine.auxiliary_snapshot();
            if inner.engine.configure_auxiliary(config).is_err() {
                return LxStatus::InvalidArgument;
            }
            let after = inner.engine.auxiliary_snapshot();
            if before.enabled == after.enabled
                && before.trigger == after.trigger
                && before.show_annotations == after.show_annotations
                && before.keep_empty == after.keep_empty
            {
                return LxStatus::Ok;
            }
            inner
                .publish_auxiliary_change()
                .map_or_else(|status| status, |()| LxStatus::Ok)
        },
        LxStatus::Internal,
    )
}

/// Preview a complete auxiliary table without changing any host state.
///
/// # Safety
/// path bytes are readable for this call; out_stats points to writable LxAuxiliaryImportStats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_auxiliary_inspect_table(
    path: LxBytes,
    rule: u32,
    out_stats: *mut LxAuxiliaryImportStats,
) -> LxStatus {
    ffi_guard(
        || {
            if out_stats.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: path and writable output satisfy the caller contract.
            match unsafe { load_index(path, rule) } {
                Ok(index) => {
                    unsafe { ptr::write(out_stats, stats(index.stats())) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// Install a previously previewed table; a zero-length path unloads the optional table.
/// Parsing failure leaves the previously installed table and published frame unchanged.
///
/// # Safety
/// host is live/exclusive; path is readable; out_stats points to writable stats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_load_auxiliary_table(
    host: *mut LxHost,
    path: LxBytes,
    rule: u32,
    out_stats: *mut LxAuxiliaryImportStats,
) -> LxStatus {
    // SAFETY: same handle contract as set config.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if host.is_null() || out_stats.is_null() || rule > LX_AUXILIARY_RULE_STROKE {
                return LxStatus::InvalidArgument;
            }
            let index = if path.len == 0 {
                None
            } else {
                // SAFETY: caller provides readable path bytes.
                match unsafe { load_index(path, rule) } {
                    Ok(index) => Some(index),
                    Err(status) => return status,
                }
            };
            let counts =
                index
                    .as_ref()
                    .map(AuxiliaryIndex::stats)
                    .unwrap_or(AuxiliaryImportStats {
                        read: 0,
                        usable: 0,
                        skipped: 0,
                    });
            // SAFETY: live exclusive host and writable output checked above.
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.engine.set_auxiliary_index(index);
            match inner.publish_auxiliary_change() {
                Ok(()) => {
                    unsafe { ptr::write(out_stats, stats(counts)) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// Read only the metadata frozen with the expected published frame/window.
/// No candidate enumeration or buffer mutation occurs here.
///
/// # Safety
/// host is live/exclusive; out_view points to writable LxAuxiliaryView. All returned bytes
/// are borrowed until the next mutable call on host and must be copied by the caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_auxiliary_view(
    host: *mut LxHost,
    expected_generation: u64,
    out_view: *mut LxAuxiliaryView,
) -> LxStatus {
    ffi_guard(
        || {
            if host.is_null() || out_view.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: live host checked above; this query only reads its owned frozen snapshot.
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            if inner.generation != expected_generation
                || inner.auxiliary.view.generation != expected_generation
            {
                return LxStatus::StaleResult;
            }
            // SAFETY: output is writable per caller contract; copied header retains borrowed pointers.
            unsafe { ptr::write(out_view, inner.auxiliary.view) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Read annotations for an owned candidate slice from the same frozen projection.
///
/// # Safety
/// `host` must be live and exclusively accessed; `out_view` must be writable.
/// Copy all returned bytes before any mutable host call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_auxiliary_slice(
    host: *mut LxHost,
    expected_generation: u64,
    start: u32,
    count: u32,
    out_view: *mut LxAuxiliaryView,
) -> LxStatus {
    ffi_guard(
        || {
            if host.is_null() || out_view.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: caller guarantees a live host; the snapshot remains immutable.
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            if inner.generation != expected_generation
                || inner.auxiliary.view.generation != expected_generation
            {
                return LxStatus::StaleResult;
            }
            let rows = &inner.auxiliary.rows;
            let Some(end) = (start as usize).checked_add(count as usize) else {
                return LxStatus::InvalidArgument;
            };
            if end > rows.len() {
                return LxStatus::InvalidArgument;
            }
            let view = LxAuxiliaryView {
                window_start: start,
                row_count: count,
                annotations: if count == 0 {
                    ptr::null()
                } else {
                    rows[start as usize..end].as_ptr()
                },
                ..inner.auxiliary.view
            };
            // SAFETY: output is writable and points to host-owned frozen metadata.
            unsafe { ptr::write(out_view, view) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}
