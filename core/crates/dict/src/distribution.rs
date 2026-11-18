//! Read-only adapter for the shipped release-level dictionary layout.
//!
//! Cross-language contract (Task 5/6 handoff): `VerificationReceipt` is the platform-owned
//! record `{resource_id: String, release_id: Option<String>, relative_path: String,
//! byte_length: u64, sha256: String, file_identity: FileIdentity}`. `relative_path` is
//! relative to the distribution root, uses `/`, and is never an absolute path. `FileIdentity`
//! is the portable `(modified_seconds, modified_nanoseconds)` snapshot supplied by Swift;
//! Rust compares it and `byte_length`, but never computes SHA-256. `ImportedResource` is the
//! platform local import record `{id, kind, path, byte_length, entry_count, receipt}` and its
//! `id` is in the `imported` namespace. Official IDs are in the `official` namespace.
//! Swift writes receipts/import records and `active.json`; Rust only consumes them. SHA-256
//! remains host-owned. A concrete official receipt is `resource_id=official-base,
//! release_id=Some("2026.11.18.1"), relative_path="base/official/2026.11.18.1/base.lx"`;
//! an imported record is `id=user-base, kind=base, path=base/imported/user-base.lx`.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Component, Path, PathBuf};

use crate::catalog::{CatalogError, LexiconSnapshot, MAX_LEXICONS, io_error};
use crate::manifest::{LexiconId, LexiconKind, LexiconManifest, LexiconOrigin};
use crate::payload::PayloadFingerprint;

const RELEASE_SCHEMA: u32 = 1;
const MAX_BYTES: usize = 256 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FileIdentity {
    pub modified_seconds: u64,
    pub modified_nanoseconds: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerificationReceipt {
    pub resource_id: String,
    pub release_id: Option<String>,
    pub relative_path: String,
    pub byte_length: u64,
    pub sha256: String,
    pub file_identity: FileIdentity,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ImportedResource {
    pub id: String,
    pub kind: LexiconKind,
    pub path: PathBuf,
    pub byte_length: u64,
    pub entry_count: u32,
    pub receipt: VerificationReceipt,
}

#[derive(Debug, thiserror::Error)]
pub enum DistributionError {
    #[error("invalid release manifest: {0}")]
    Manifest(String),
    #[error("distribution path `{path}` is invalid: {reason}")]
    Path { path: String, reason: &'static str },
    #[error("receipt mismatch for `{id}`: {reason}")]
    Receipt { id: String, reason: &'static str },
    #[error("duplicate distribution resource id `{0}`")]
    Duplicate(String),
    #[error("invalid distribution resource `{id}`: {reason}")]
    Resource { id: String, reason: &'static str },
}

impl From<DistributionError> for CatalogError {
    fn from(error: DistributionError) -> Self {
        CatalogError::Snapshot(Box::leak(error.to_string().into_boxed_str()))
    }
}

pub struct DistributionAdapter<'a> {
    pub root: &'a Path,
    pub manifest_bytes: &'a [u8],
    pub active_release_id: Option<&'a str>,
    pub previous_release_id: Option<&'a str>,
    pub imported_selection_ids: &'a [String],
    pub imported: &'a [ImportedResource],
    pub receipts: &'a [VerificationReceipt],
}

impl<'a> DistributionAdapter<'a> {
    pub fn snapshot(self) -> Result<LexiconSnapshot, CatalogError> {
        build_snapshot(
            self.root,
            self.manifest_bytes,
            self.active_release_id,
            self.previous_release_id,
            self.imported_selection_ids,
            self.imported,
            self.receipts,
        )
    }
}

/// Build a snapshot from an already validated release manifest and platform metadata.
/// `previous_release_id` is accepted for compatibility with active-state readers; it is not
/// selected when an active release is present. A missing candidate set returns an empty snapshot.
pub fn build_snapshot(
    root: &Path,
    manifest_bytes: &[u8],
    active_release_id: Option<&str>,
    previous_release_id: Option<&str>,
    imported_selection_ids: &[String],
    imported: &[ImportedResource],
    receipts: &[VerificationReceipt],
) -> Result<LexiconSnapshot, CatalogError> {
    let manifest = ReleaseManifest::parse(manifest_bytes).map_err(CatalogError::from)?;
    let mut entries = Vec::new();
    let active = active_release_id.or(previous_release_id);
    if let Some(release_id) = active {
        if release_id != manifest.release_id {
            return Err(
                DistributionError::Manifest("active release identity mismatch".into()).into(),
            );
        }
        for resource in manifest.resources {
            let Some(kind) = rust_kind(&resource.kind, &resource.filename) else {
                continue;
            };
            let result: Result<(LexiconManifest, PayloadFingerprint, PathBuf), CatalogError> =
                (|| {
                    let relative = official_path(&resource.kind, release_id, &resource.filename)?;
                    let path = confined(root, &relative)?;
                    let fingerprint = validate_receipt_and_payload(
                        &path, &relative, &resource, release_id, receipts,
                    )?;
                    Ok((lex_manifest(resource, kind)?, fingerprint, path))
                })();
            match result {
                Ok(entry) => entries.push(entry),
                Err(error) if kind == LexiconKind::Domain => {
                    let _diagnostic = error.to_string();
                }
                Err(error) => return Err(error),
            }
        }
    }
    let selected: BTreeMap<_, _> = imported_selection_ids
        .iter()
        .map(|id| (id.as_str(), ()))
        .collect();
    for item in imported {
        if !selected.contains_key(item.id.as_str()) {
            continue;
        }
        if active.is_some() && item.kind == LexiconKind::Base {
            continue;
        }
        let id =
            LexiconId::parse(&item.id).map_err(|e| DistributionError::Manifest(e.to_string()))?;
        let relative = item.receipt.relative_path.clone();
        let path = confined(root, Path::new(&relative))?;
        let fingerprint = validate_receipt(
            &path,
            Path::new(&relative),
            &item.id,
            None,
            item.byte_length,
            &item.receipt,
            receipts,
        )?;
        let manifest = local_manifest(id, item.kind, &item.path, item.entry_count)?;
        entries.push((manifest, fingerprint, path));
    }
    if entries.len() > MAX_LEXICONS {
        return Err(CatalogError::Snapshot("too many distribution resources"));
    }
    let enabled = entries.iter().map(|(m, _, _)| m.id.clone()).collect();
    LexiconSnapshot::with_payload_paths(1, entries, enabled)
}

fn rust_kind(kind: &str, filename: &str) -> Option<LexiconKind> {
    if !filename.ends_with(".lx") {
        return None;
    }
    match kind {
        "base" => Some(LexiconKind::Base),
        "extension" => Some(LexiconKind::Domain),
        _ => None,
    }
}

fn official_path(kind: &str, release: &str, filename: &str) -> Result<PathBuf, DistributionError> {
    let category = match kind {
        "base" => "base",
        "extension" => "extensions",
        _ => {
            return Err(DistributionError::Resource {
                id: filename.into(),
                reason: "non-lexicon resource",
            });
        }
    };
    Ok(PathBuf::from(category)
        .join("official")
        .join(release)
        .join(filename))
}

fn confined(root: &Path, relative: &Path) -> Result<PathBuf, DistributionError> {
    if relative.is_absolute()
        || relative
            .components()
            .any(|c| !matches!(c, Component::Normal(_)))
    {
        return Err(DistributionError::Path {
            path: relative.display().to_string(),
            reason: "path traversal or absolute path",
        });
    }
    let path = root.join(relative);
    let parent = path.parent().ok_or(DistributionError::Path {
        path: path.display().to_string(),
        reason: "missing parent",
    })?;
    let root_canon = fs::canonicalize(root).map_err(|_| DistributionError::Path {
        path: root.display().to_string(),
        reason: "distribution root is unavailable",
    })?;
    let parent_canon = fs::canonicalize(parent).map_err(|_| DistributionError::Path {
        path: parent.display().to_string(),
        reason: "payload parent is unavailable",
    })?;
    if !parent_canon.starts_with(&root_canon) {
        return Err(DistributionError::Path {
            path: path.display().to_string(),
            reason: "symlink escapes distribution root",
        });
    }
    let name = path.file_name().ok_or(DistributionError::Path {
        path: path.display().to_string(),
        reason: "missing filename",
    })?;
    if name == "manifest.json" {
        return Err(DistributionError::Path {
            path: path.display().to_string(),
            reason: "manifest.json is not a payload",
        });
    }
    Ok(path)
}

fn validate_receipt_and_payload(
    path: &Path,
    relative: &Path,
    resource: &Resource,
    release: &str,
    receipts: &[VerificationReceipt],
) -> Result<PayloadFingerprint, CatalogError> {
    if resource.sha256.len() != 64
        || !resource
            .sha256
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    {
        return Err(DistributionError::Resource {
            id: resource.id.clone(),
            reason: "invalid sha256 metadata",
        }
        .into());
    }
    let receipt = receipts.iter().find(|r| {
        r.resource_id == resource.id
            && r.release_id.as_deref() == Some(release)
            && r.relative_path == relative.to_string_lossy()
    });
    let Some(receipt) = receipt else {
        return Err(DistributionError::Receipt {
            id: resource.id.clone(),
            reason: "missing receipt",
        }
        .into());
    };
    validate_receipt(
        path,
        relative,
        &resource.id,
        Some(release),
        resource.byte_length,
        receipt,
        receipts,
    )
}

fn validate_receipt(
    path: &Path,
    relative: &Path,
    id: &str,
    release: Option<&str>,
    len: u64,
    receipt: &VerificationReceipt,
    _receipts: &[VerificationReceipt],
) -> Result<PayloadFingerprint, CatalogError> {
    if receipt.resource_id != id
        || receipt.release_id.as_deref() != release
        || receipt.relative_path != relative.to_string_lossy()
        || receipt.byte_length != len
    {
        return Err(DistributionError::Receipt {
            id: id.into(),
            reason: "identity or length mismatch",
        }
        .into());
    }
    let meta = fs::symlink_metadata(path).map_err(io_error(path))?;
    if !meta.file_type().is_file() {
        return Err(DistributionError::Receipt {
            id: id.into(),
            reason: "payload is not a regular file",
        }
        .into());
    }
    let modified = meta
        .modified()
        .ok()
        .and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| (d.as_secs(), d.subsec_nanos()));
    if modified
        != Some((
            receipt.file_identity.modified_seconds,
            receipt.file_identity.modified_nanoseconds,
        ))
        || meta.len() != len
    {
        return Err(DistributionError::Receipt {
            id: id.into(),
            reason: "file identity or length mismatch",
        }
        .into());
    }
    crate::Dictionary::open(path).map_err(|error| CatalogError::Payload {
        path: path.display().to_string(),
        reason: error.to_string(),
    })?;
    Ok(PayloadFingerprint {
        len: meta.len(),
        modified: meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| (d.as_secs(), d.subsec_nanos())),
    })
}

fn lex_manifest(resource: Resource, kind: LexiconKind) -> Result<LexiconManifest, CatalogError> {
    local_manifest(
        LexiconId::parse(&resource.id).map_err(|e| DistributionError::Manifest(e.to_string()))?,
        kind,
        Path::new(&resource.filename),
        resource.entry_count,
    )
}
fn local_manifest(
    id: LexiconId,
    kind: LexiconKind,
    path: &Path,
    count: u32,
) -> Result<LexiconManifest, CatalogError> {
    let file_name = path
        .file_name()
        .and_then(|v| v.to_str())
        .ok_or(CatalogError::Snapshot("invalid payload filename"))?
        .to_string();
    let m = LexiconManifest {
        schema_version: 1,
        id,
        kind,
        origin: LexiconOrigin::UserInstalled,
        name: file_name.clone(),
        license: "platform-validated".into(),
        attribution: String::new(),
        source: "distribution".into(),
        source_revision: String::new(),
        data_version: "1".into(),
        sha256: None,
        entry_count: count,
        file_name,
    };
    m.validate()?;
    Ok(m)
}

#[derive(Clone, Debug)]
struct Resource {
    id: String,
    kind: String,
    filename: String,
    byte_length: u64,
    sha256: String,
    entry_count: u32,
}
#[derive(Debug)]
struct ReleaseManifest {
    release_id: String,
    resources: Vec<Resource>,
}
impl ReleaseManifest {
    fn parse(bytes: &[u8]) -> Result<Self, DistributionError> {
        if bytes.len() > MAX_BYTES {
            return Err(DistributionError::Manifest("manifest too large".into()));
        }
        let text = std::str::from_utf8(bytes)
            .map_err(|_| DistributionError::Manifest("manifest is not UTF-8".into()))?;
        let schema = number(text, "schema_version")?;
        if schema != RELEASE_SCHEMA as u64 {
            return Err(DistributionError::Manifest(
                "unsupported release schema".into(),
            ));
        }
        let release_id = string(text, "release_id")?;
        let body = text
            .split_once("\"resources\"")
            .ok_or_else(|| DistributionError::Manifest("missing resources".into()))?
            .1;
        let mut resources = Vec::new();
        let mut cursor = body;
        while let Some(start) = cursor.find('{') {
            let end = cursor[start..]
                .find('}')
                .ok_or_else(|| DistributionError::Manifest("unterminated resource".into()))?
                + start;
            let object = &cursor[start..=end];
            if object.contains("\"id\"") {
                resources.push(Resource {
                    id: string(object, "id")?,
                    kind: string(object, "kind")?,
                    filename: string(object, "filename")?,
                    byte_length: number(object, "byte_length")?,
                    sha256: string(object, "sha256")?,
                    entry_count: number(object, "entry_count").unwrap_or(0) as u32,
                });
            }
            cursor = &cursor[end + 1..];
        }
        let mut ids = BTreeMap::new();
        for r in &resources {
            if ids.insert(&r.id, ()).is_some() {
                return Err(DistributionError::Duplicate(r.id.clone()));
            }
        }
        Ok(Self {
            release_id,
            resources,
        })
    }
}
fn string(text: &str, key: &str) -> Result<String, DistributionError> {
    let marker = format!("\"{key}\"");
    let rest = text
        .split_once(&marker)
        .ok_or_else(|| DistributionError::Manifest(format!("missing {key}")))?
        .1;
    let value = rest
        .split_once(':')
        .ok_or_else(|| DistributionError::Manifest("invalid field".into()))?
        .1
        .trim_start();
    if !value.starts_with('"') {
        return Err(DistributionError::Manifest(format!(
            "{key} is not a string"
        )));
    }
    let end = value[1..]
        .find('"')
        .ok_or_else(|| DistributionError::Manifest("unterminated string".into()))?
        + 1;
    Ok(value[1..end].to_string())
}
fn number(text: &str, key: &str) -> Result<u64, DistributionError> {
    let marker = format!("\"{key}\"");
    let rest = text
        .split_once(&marker)
        .ok_or_else(|| DistributionError::Manifest(format!("missing {key}")))?
        .1;
    let value = rest
        .split_once(':')
        .ok_or_else(|| DistributionError::Manifest("invalid field".into()))?
        .1
        .trim_start();
    let end = value
        .find(|c: char| !c.is_ascii_digit())
        .unwrap_or(value.len());
    value[..end]
        .parse()
        .map_err(|_| DistributionError::Manifest(format!("invalid {key}")))
}
