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

mod json;

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use crate::catalog::{CatalogError, LexiconSnapshot, MAX_LEXICONS, io_error};
use crate::manifest::{LexiconId, LexiconKind, LexiconManifest, LexiconOrigin};
use crate::payload::PayloadFingerprint;

use self::json::JsonValue;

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

/// Provenance from the host-validated v1 release manifest, not a flat resource manifest.
/// V1 has no attribution field; the named license sidecars are evidence references.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OfficialProvenance {
    pub resource_id: String,
    pub filename: String,
    pub release_id: String,
    pub source_revision: Option<String>,
    pub tool_revision: Option<String>,
    pub version: String,
    pub url: Option<String>,
    pub license: Option<String>,
    pub license_dependencies: Vec<String>,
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
        CatalogError::Snapshot(error.to_string())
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

pub struct OfficialWubi86Resource {
    pub id: String,
    pub path: PathBuf,
    pub sha256: String,
}

impl<'a> DistributionAdapter<'a> {
    /// Locate an official Wubi table only through the active manifest and its receipt.
    /// The caller still needs to open and validate the binary table.
    pub fn wubi86_path(&self) -> Result<Option<PathBuf>, CatalogError> {
        Ok(self.wubi86_resource()?.map(|resource| resource.path))
    }

    /// Return the manifest identity and receipt-checked path for native validation.
    pub fn wubi86_resource(&self) -> Result<Option<OfficialWubi86Resource>, CatalogError> {
        let Some(active) = self.active_release_id else {
            return Ok(None);
        };
        let manifest = ReleaseManifest::parse(self.manifest_bytes)?;
        if manifest.release_id != active {
            return Err(
                DistributionError::Manifest("active release identity mismatch".into()).into(),
            );
        }
        validate_path_component(active)?;
        let Some(resource) = manifest.resources.iter().find(|r| r.kind == "wubi86") else {
            return Ok(None);
        };
        let relative = official_path("wubi86", active, &resource.filename)?;
        let path = confined(self.root, &relative)?;
        validate_official_receipt(&path, &relative, resource, active, self.receipts)?;
        Ok(Some(OfficialWubi86Resource {
            id: resource.id.clone(),
            path,
            sha256: resource.sha256.clone(),
        }))
    }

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

/// Build a snapshot from platform metadata and, when supplied, a release manifest.
/// Empty manifest bytes are allowed only with no active official release.
/// `previous_release_id` is accepted for compatibility but never selects a release.
/// A missing candidate set returns an empty snapshot.
pub fn build_snapshot(
    root: &Path,
    manifest_bytes: &[u8],
    active_release_id: Option<&str>,
    previous_release_id: Option<&str>,
    imported_selection_ids: &[String],
    imported: &[ImportedResource],
    receipts: &[VerificationReceipt],
) -> Result<LexiconSnapshot, CatalogError> {
    build_snapshot_with_diagnostics(
        root,
        manifest_bytes,
        active_release_id,
        previous_release_id,
        imported_selection_ids,
        imported,
        receipts,
    )
    .map(|(snapshot, _)| snapshot)
}

/// Build a snapshot and retain identifiable diagnostics for skipped optional extensions.
pub fn build_snapshot_with_diagnostics(
    root: &Path,
    manifest_bytes: &[u8],
    active_release_id: Option<&str>,
    _previous_release_id: Option<&str>,
    imported_selection_ids: &[String],
    imported: &[ImportedResource],
    receipts: &[VerificationReceipt],
) -> Result<(LexiconSnapshot, Vec<String>), CatalogError> {
    build_snapshot_with_extension_exclusions(
        root,
        manifest_bytes,
        active_release_id,
        imported_selection_ids,
        imported,
        receipts,
        &[],
    )
}

/// Apply host-owned extension choices without discarding the active release or its sidecars.
/// Each exclusion must name an official extension at its exact release path.
pub fn build_snapshot_with_extension_exclusions(
    root: &Path,
    manifest_bytes: &[u8],
    active_release_id: Option<&str>,
    imported_selection_ids: &[String],
    imported: &[ImportedResource],
    receipts: &[VerificationReceipt],
    excluded_extensions: &[(String, PathBuf)],
) -> Result<(LexiconSnapshot, Vec<String>), CatalogError> {
    let mut diagnostics = Vec::new();
    let active = active_release_id;
    let manifest = match (manifest_bytes, active) {
        ([], None) => None,
        ([], Some(_)) => {
            return Err(
                DistributionError::Manifest("active release requires a manifest".into()).into(),
            );
        }
        _ => Some(ReleaseManifest::parse(manifest_bytes).map_err(CatalogError::from)?),
    };
    let mut excluded: BTreeMap<_, _> = excluded_extensions
        .iter()
        .map(|(id, path)| (id.as_str(), path.as_path()))
        .collect();
    if excluded.len() != excluded_extensions.len() {
        return Err(DistributionError::Manifest("duplicate extension exclusion".into()).into());
    }
    let mut entries = Vec::new();
    let mut provenance = BTreeMap::new();
    let mut base_seen = false;
    if let (Some(release_id), Some(manifest)) = (active, manifest) {
        if release_id != manifest.release_id {
            return Err(
                DistributionError::Manifest("active release identity mismatch".into()).into(),
            );
        }
        validate_path_component(release_id)?;
        let license_ids: BTreeSet<_> = manifest
            .resources
            .iter()
            .filter(|resource| resource.kind == "license")
            .map(|resource| resource.id.as_str())
            .collect();
        let release_ids = release_lexicon_ids(&manifest.resources, imported_selection_ids)?;
        for resource in &manifest.resources {
            let kind = match resource.kind.as_str() {
                "base" => LexiconKind::Base,
                "extension" => LexiconKind::Domain,
                _ => continue,
            };
            if kind == LexiconKind::Base && std::mem::replace(&mut base_seen, true) {
                return Err(DistributionError::Duplicate(resource.id.clone()).into());
            }
            let resource_id = resource.id.clone();
            if kind == LexiconKind::Domain
                && let Some(path) = excluded.remove(resource_id.as_str())
            {
                let relative = official_path(&resource.kind, release_id, &resource.filename)?;
                if root.join(relative) != path {
                    return Err(DistributionError::Manifest(
                        "extension exclusion path mismatch".into(),
                    )
                    .into());
                }
                continue;
            }
            let result: Result<(LexiconManifest, PayloadFingerprint, PathBuf), CatalogError> =
                (|| {
                    validate_path_component(&resource.filename)?;
                    let relative = official_path(&resource.kind, release_id, &resource.filename)?;
                    let path = confined(root, &relative)?;
                    let fingerprint = validate_receipt_and_payload(
                        &path, &relative, resource, release_id, receipts,
                    )?;
                    Ok((
                        lex_manifest(resource, kind, &release_ids)?,
                        fingerprint,
                        path,
                    ))
                })();
            match result {
                Ok(entry) => {
                    provenance.insert(
                        entry.0.id.clone(),
                        OfficialProvenance {
                            resource_id: resource.id.clone(),
                            filename: resource.filename.clone(),
                            release_id: manifest.release_id.clone(),
                            source_revision: manifest.source_revision.clone(),
                            tool_revision: manifest.tool_revision.clone(),
                            version: resource.version.clone(),
                            url: resource.url.clone(),
                            license: resource.license.clone(),
                            license_dependencies: resource
                                .dependencies
                                .iter()
                                .filter(|id| license_ids.contains(id.as_str()))
                                .cloned()
                                .collect(),
                        },
                    );
                    entries.push(entry);
                }
                Err(error) if kind == LexiconKind::Domain => {
                    diagnostics.push(format!("{}: {error}", resource_id));
                }
                Err(error) => return Err(error),
            }
        }
    }
    if !excluded.is_empty() {
        return Err(
            DistributionError::Manifest("unknown official extension exclusion".into()).into(),
        );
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
        if item.kind == LexiconKind::Base && std::mem::replace(&mut base_seen, true) {
            return Err(DistributionError::Duplicate(item.id.clone()).into());
        }
        match imported_entry(root, item) {
            Ok(entry) => entries.push(entry),
            Err(error) if matches!(item.kind, LexiconKind::Domain | LexiconKind::User) => {
                diagnostics.push(format!("{}: {error}", item.id));
            }
            Err(error) => return Err(error),
        }
    }
    if entries.len() > MAX_LEXICONS {
        return Err(CatalogError::Snapshot(
            "too many distribution resources".into(),
        ));
    }
    let enabled = entries.iter().map(|(m, _, _)| m.id.clone()).collect();
    Ok((
        LexiconSnapshot::with_payload_paths(1, entries, enabled)?
            .with_official_provenance(provenance),
        diagnostics,
    ))
}

fn imported_entry(
    root: &Path,
    item: &ImportedResource,
) -> Result<(LexiconManifest, PayloadFingerprint, PathBuf), CatalogError> {
    let relative = Path::new(&item.receipt.relative_path);
    if item.path != root.join(relative) {
        return Err(DistributionError::Receipt {
            id: item.id.clone(),
            reason: "import record path differs from receipt path",
        }
        .into());
    }
    let id = LexiconId::parse(&item.id).map_err(|e| DistributionError::Manifest(e.to_string()))?;
    let path = confined(root, relative)?;
    let fingerprint = validate_receipt(
        &path,
        relative,
        &item.id,
        None,
        item.byte_length,
        &item.receipt,
        None,
    )?;
    validate_lexicon_payload(&path)?;
    let manifest = local_manifest(id, item.kind, &item.path, item.entry_count)?;
    Ok((manifest, fingerprint, path))
}

fn validate_path_component(value: &str) -> Result<(), DistributionError> {
    if value.is_empty() || value == "." || value == ".." || value.contains(['/', '\\', ':', '\0']) {
        return Err(DistributionError::Path {
            path: value.into(),
            reason: "expected a single path component",
        });
    }
    Ok(())
}

fn official_path(kind: &str, release: &str, filename: &str) -> Result<PathBuf, DistributionError> {
    let category = match kind {
        "base" => "base",
        "extension" => "extensions",
        "wubi86" => "wubi86",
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
    let fingerprint = validate_official_receipt(path, relative, resource, release, receipts)?;
    validate_lexicon_payload(path)?;
    Ok(fingerprint)
}

fn validate_official_receipt(
    path: &Path,
    relative: &Path,
    resource: &Resource,
    release: &str,
    receipts: &[VerificationReceipt],
) -> Result<PayloadFingerprint, CatalogError> {
    // Receipts use distribution-relative paths, independent of native separators.
    let receipt = receipts.iter().find(|r| {
        r.resource_id == resource.id
            && r.release_id.as_deref() == Some(release)
            && Path::new(&r.relative_path) == relative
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
        Some(&resource.sha256),
    )
}

fn validate_receipt(
    path: &Path,
    relative: &Path,
    id: &str,
    release: Option<&str>,
    len: u64,
    receipt: &VerificationReceipt,
    expected_sha: Option<&str>,
) -> Result<PayloadFingerprint, CatalogError> {
    if receipt.sha256.len() != 64
        || !receipt
            .sha256
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err(DistributionError::Receipt {
            id: id.into(),
            reason: "invalid receipt SHA metadata",
        }
        .into());
    }
    if let Some(expected_sha) = expected_sha
        && receipt.sha256 != expected_sha
    {
        return Err(DistributionError::Receipt {
            id: id.into(),
            reason: "receipt SHA metadata differs from declared SHA",
        }
        .into());
    }
    if receipt.resource_id != id
        || receipt.release_id.as_deref() != release
        || Path::new(&receipt.relative_path) != relative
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
    Ok(PayloadFingerprint {
        len: meta.len(),
        modified: meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| (d.as_secs(), d.subsec_nanos())),
    })
}

fn validate_lexicon_payload(path: &Path) -> Result<(), CatalogError> {
    crate::Dictionary::open(path)
        .map(|_| ())
        .map_err(|error| CatalogError::Payload {
            path: path.display().to_string(),
            reason: error.to_string(),
        })
}

fn release_lexicon_ids(
    resources: &[Resource],
    selected_imports: &[String],
) -> Result<BTreeMap<String, LexiconId>, CatalogError> {
    let imported_ids: BTreeSet<_> = selected_imports.iter().map(String::as_str).collect();
    let reserved: BTreeSet<_> = resources
        .iter()
        .map(|resource| resource.id.as_str())
        .chain(imported_ids.iter().copied())
        .collect();
    let needs_alias: BTreeSet<String> = resources
        .iter()
        .filter(|resource| matches!(resource.kind.as_str(), "base" | "extension"))
        .filter(|resource| {
            LexiconId::parse(&resource.id).is_err() || imported_ids.contains(resource.id.as_str())
        })
        .map(|resource| resource.id.clone())
        .collect();
    let mut generated = BTreeMap::new();
    let mut ordinal = 0u32;
    for resource_id in needs_alias {
        let id = loop {
            let candidate = format!("release-{ordinal:x}");
            ordinal = ordinal
                .checked_add(1)
                .ok_or_else(|| CatalogError::Snapshot("release ID namespace exhausted".into()))?;
            if !reserved.contains(candidate.as_str()) {
                break LexiconId::parse(&candidate)
                    .map_err(|_| CatalogError::Snapshot("invalid generated release ID".into()))?;
            }
        };
        generated.insert(resource_id, id);
    }
    Ok(generated)
}

fn lex_manifest(
    resource: &Resource,
    kind: LexiconKind,
    release_ids: &BTreeMap<String, LexiconId>,
) -> Result<LexiconManifest, CatalogError> {
    let id = match release_ids.get(&resource.id) {
        Some(alias) => alias.clone(),
        None => LexiconId::parse(&resource.id)?,
    };
    // The explicit payload path and official provenance are authoritative. Keep the
    // internal flat record valid without normalizing or truncating publisher evidence.
    let file_name = format!("{id}.lx");
    let manifest = LexiconManifest {
        schema_version: 1,
        id,
        kind,
        origin: LexiconOrigin::Bundled,
        name: file_name.clone(),
        license: "see official provenance".into(),
        attribution: String::new(),
        source: String::new(),
        source_revision: String::new(),
        data_version: "1".into(),
        sha256: Some(resource.sha256.clone()),
        entry_count: resource.entry_count,
        file_name,
    };
    manifest.validate()?;
    Ok(manifest)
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
        .ok_or(CatalogError::Snapshot("invalid payload filename".into()))?
        .to_string();
    let m = LexiconManifest {
        schema_version: 1,
        id,
        kind,
        origin: LexiconOrigin::UserInstalled,
        name: file_name.clone(),
        // The frozen V1 import input carries verification metadata, not legal declarations.
        license: "unknown".into(),
        attribution: "unknown".into(),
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
    license: Option<String>,
    version: String,
    url: Option<String>,
    dependencies: Vec<String>,
}

impl Resource {
    fn from_value(value: &JsonValue) -> Result<Self, DistributionError> {
        let object = value.object()?;
        let required = |key: &'static str| {
            object
                .get(key)
                .ok_or_else(|| DistributionError::Manifest(format!("missing resource field {key}")))
        };
        let text = |key: &'static str| required(key)?.string().map(str::to_owned);
        let number = |key: &'static str| {
            required(key)?.number_opt().ok_or_else(|| {
                DistributionError::Manifest(format!("resource field {key} must be an integer"))
            })
        };
        let optional_text = |key| optional_string(object, key);
        let entry_count = object
            .get("entry_count")
            .map(|value| {
                value
                    .number_opt()
                    .and_then(|n| u32::try_from(n).ok())
                    .ok_or_else(|| {
                        DistributionError::Manifest("entry_count must fit in u32".into())
                    })
            })
            .transpose()?;
        let dependencies = object
            .get("dependencies")
            .map(|value| {
                value
                    .array()
                    .ok_or_else(|| {
                        DistributionError::Manifest("dependencies must be an array".into())
                    })?
                    .iter()
                    .map(|value| value.string().map(str::to_owned))
                    .collect::<Result<Vec<_>, _>>()
            })
            .transpose()?
            .unwrap_or_default();
        let id = text("id")?;
        // Mirrors distribution/release.py:safe_name; this grammar is broader than LexiconId.
        if !id.as_bytes().first().is_some_and(u8::is_ascii_alphanumeric)
            || !id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
        {
            return Err(DistributionError::Manifest(format!(
                "invalid resource id `{id}`"
            )));
        }
        Ok(Self {
            id,
            kind: text("kind")?,
            filename: text("filename")?,
            byte_length: number("byte_length")?,
            sha256: text("sha256")?,
            // Shipped v1 has no entry_count. Zero is the flat-manifest projection's
            // unknown value, not evidence that the host validated a zero-entry LX.
            entry_count: entry_count.unwrap_or_default(),
            license: optional_text("license")?,
            version: optional_text("version")?.unwrap_or_default(),
            url: optional_text("url")?,
            dependencies,
        })
    }
}

fn optional_string(
    object: &BTreeMap<String, JsonValue>,
    key: &str,
) -> Result<Option<String>, DistributionError> {
    object
        .get(key)
        .map(|value| value.string().map(str::to_owned))
        .transpose()
}

#[derive(Debug)]
struct ReleaseManifest {
    release_id: String,
    source_revision: Option<String>,
    tool_revision: Option<String>,
    resources: Vec<Resource>,
}

impl ReleaseManifest {
    fn parse(bytes: &[u8]) -> Result<Self, DistributionError> {
        Self::parse_structured(bytes)
    }

    fn parse_structured(bytes: &[u8]) -> Result<Self, DistributionError> {
        if bytes.len() > MAX_BYTES {
            return Err(DistributionError::Manifest("manifest too large".into()));
        }
        let value = json::parse(
            std::str::from_utf8(bytes)
                .map_err(|_| DistributionError::Manifest("manifest is not UTF-8".into()))?,
        )?;
        let object = value.object()?;
        let schema = object
            .get("schema_version")
            .and_then(JsonValue::number_opt)
            .ok_or_else(|| DistributionError::Manifest("missing schema_version".into()))?;
        if schema != RELEASE_SCHEMA as u64 {
            return Err(DistributionError::Manifest(
                "unsupported release schema".into(),
            ));
        }
        let release_id = object
            .get("release_id")
            .and_then(JsonValue::string_opt)
            .ok_or_else(|| DistributionError::Manifest("missing release_id".into()))?
            .to_string();
        let resources = object
            .get("resources")
            .and_then(JsonValue::array)
            .ok_or_else(|| DistributionError::Manifest("missing resources".into()))?
            .iter()
            .map(Resource::from_value)
            .collect::<Result<Vec<_>, _>>()?;
        let wubi_capability = object
            .get("capabilities")
            .map(JsonValue::object)
            .transpose()?
            .and_then(|caps| caps.get("wubi86"));
        let mut wubi = resources.iter().filter(|r| r.kind == "wubi86");
        let valid_wubi = match wubi.next() {
            None => wubi_capability.is_none(),
            Some(r) => {
                wubi.next().is_none()
                    && wubi_capability.and_then(JsonValue::number_opt) == Some(1)
                    && r.filename.ends_with(".lx")
                    && r.version == release_id
            }
        };
        if !valid_wubi {
            return Err(DistributionError::Manifest(
                "invalid Wubi 86 resource or capability".into(),
            ));
        }
        let mut ids = BTreeMap::new();
        for resource in &resources {
            if resource.filename == "manifest.json" {
                return Err(DistributionError::Path {
                    path: resource.filename.clone(),
                    reason: "manifest.json is not a payload",
                });
            }
            if ids.insert(&resource.id, ()).is_some() {
                return Err(DistributionError::Duplicate(resource.id.clone()));
            }
        }
        Ok(Self {
            release_id,
            source_revision: optional_string(object, "source_revision")?,
            tool_revision: optional_string(object, "tool_revision")?,
            resources,
        })
    }
}
