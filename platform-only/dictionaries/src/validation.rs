//! Format checks of installed resources, made by the engine that will load them.
use crate::distribution::{InstalledRelease, Resource};
use ffi::{LxBytes, LxStatus};
use serde::{Deserialize, Serialize};
use std::{mem::size_of, path::Path};

#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum AuxiliaryRule {
    #[default]
    None,
    FirstLast,
    Stroke,
}

impl AuxiliaryRule {
    pub fn core_code(self) -> u32 {
        match self {
            Self::None => ffi::LX_AUXILIARY_RULE_NONE,
            Self::FirstLast => ffi::LX_AUXILIARY_RULE_FIRST_LAST,
            Self::Stroke => ffi::LX_AUXILIARY_RULE_STROKE,
        }
    }
}

/// Row counts recorded by the generator for an audited auxiliary table.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
pub struct AuxiliaryRecordCounts {
    pub read: u64,
    pub usable: u64,
    pub skipped: u64,
}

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
    record_counts: AuxiliaryRecordCounts,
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
pub fn validate_dictionary_release(installed: &InstalledRelease) -> Result<(), String> {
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
pub fn validate_resource(installed: &InstalledRelease, resource: &Resource) -> Result<(), String> {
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

pub struct AuditedAuxiliary {
    pub rule: AuxiliaryRule,
    pub display_name: String,
    pub record_counts: AuxiliaryRecordCounts,
}

pub struct AuxiliaryDescription {
    pub display_name: String,
    pub record_counts: AuxiliaryRecordCounts,
    pub source: Option<String>,
}

/// What the audited metadata says about a table, which may not be downloaded yet.
pub fn auxiliary_description(
    installed: &InstalledRelease,
    resource: &Resource,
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
    resource: &Resource,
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

pub fn audited_auxiliary(
    installed: &InstalledRelease,
    resource: &Resource,
) -> Result<AuditedAuxiliary, String> {
    let path = path_text(&installed.path(resource))?;
    let bytes = borrowed_bytes(&path)?;
    let metadata = auxiliary_metadata(installed, resource)?;
    let (rule, native_rule) = match metadata.word_rule {
        AuxiliaryWordRule::None => return Err("Unsupported auxiliary word rule".into()),
        AuxiliaryWordRule::FirstLast => {
            (AuxiliaryRule::FirstLast, ffi::LX_AUXILIARY_RULE_FIRST_LAST)
        }
        AuxiliaryWordRule::Stroke => (AuxiliaryRule::Stroke, ffi::LX_AUXILIARY_RULE_STROKE),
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

pub fn path_text(path: &Path) -> Result<String, String> {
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

pub fn borrowed_bytes(text: &str) -> Result<LxBytes, String> {
    Ok(LxBytes {
        ptr: text.as_ptr(),
        len: u32::try_from(text.len()).map_err(|_| "path is too long".to_owned())?,
        _pad: 0,
    })
}
