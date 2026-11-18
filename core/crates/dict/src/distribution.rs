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

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use crate::catalog::{CatalogError, LexiconSnapshot, MAX_LEXICONS, io_error};
use crate::manifest::{LexiconId, LexiconKind, LexiconManifest, LexiconOrigin};
use crate::payload::PayloadFingerprint;

const RELEASE_SCHEMA: u32 = 1;
const MAX_BYTES: usize = 256 * 1024;
const MAX_JSON_DEPTH: usize = 64;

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
/// never selects it. A missing candidate set returns an empty snapshot.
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
    let mut diagnostics = Vec::new();
    let active = active_release_id;
    let manifest = ReleaseManifest::parse(manifest_bytes).map_err(CatalogError::from)?;
    let mut entries = Vec::new();
    let mut provenance = BTreeMap::new();
    let mut base_seen = false;
    if let Some(release_id) = active {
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
            let result: Result<(LexiconManifest, PayloadFingerprint, PathBuf), CatalogError> =
                (|| {
                    validate_path_component(&resource.filename)?;
                    if !resource.filename.ends_with(".lx") {
                        return Err(DistributionError::Resource {
                            id: resource.id.clone(),
                            reason: "lexicon resource must use .lx payload",
                        }
                        .into());
                    }
                    let relative = official_path(&resource.kind, release_id, &resource.filename)?;
                    let path = confined(root, &relative)?;
                    let fingerprint = validate_receipt_and_payload(
                        &path, &relative, resource, release_id, receipts,
                    )?;
                    Ok((lex_manifest(&manifest, resource, kind)?, fingerprint, path))
                })();
            match result {
                Ok(entry) => {
                    provenance.insert(
                        entry.0.id.clone(),
                        OfficialProvenance {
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

fn lex_manifest(
    release: &ReleaseManifest,
    resource: &Resource,
    kind: LexiconKind,
) -> Result<LexiconManifest, CatalogError> {
    let id =
        LexiconId::parse(&resource.id).map_err(|e| DistributionError::Manifest(e.to_string()))?;
    let file_name = Path::new(&resource.filename)
        .file_name()
        .and_then(|value| value.to_str())
        .ok_or_else(|| CatalogError::Snapshot("invalid payload filename".into()))?
        .to_owned();
    let manifest = LexiconManifest {
        schema_version: 1,
        id,
        kind,
        origin: LexiconOrigin::Bundled,
        name: file_name.clone(),
        license: resource
            .license
            .clone()
            .unwrap_or_else(|| "unspecified".into()),
        attribution: String::new(),
        source: resource.url.clone().unwrap_or_default(),
        source_revision: release.source_revision.clone().unwrap_or_default(),
        data_version: resource.version.clone(),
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
        Ok(Self {
            id: text("id")?,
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

#[derive(Clone, Debug)]
enum JsonValue {
    Object(BTreeMap<String, JsonValue>),
    Array(Vec<JsonValue>),
    String(String),
    Number(u64),
    Bool,
    OtherNumber,
    Null,
}
impl JsonValue {
    fn object(&self) -> Result<&BTreeMap<String, JsonValue>, DistributionError> {
        match self {
            Self::Object(value) => Ok(value),
            _ => Err(DistributionError::Manifest("expected object".into())),
        }
    }
    fn array(&self) -> Option<&Vec<JsonValue>> {
        match self {
            Self::Array(value) => Some(value),
            _ => None,
        }
    }
    fn string(&self) -> Result<&str, DistributionError> {
        match self {
            Self::String(value) => Ok(value),
            _ => Err(DistributionError::Manifest("expected string".into())),
        }
    }
    fn string_opt(&self) -> Option<&str> {
        match self {
            Self::String(value) => Some(value),
            _ => None,
        }
    }
    fn number_opt(&self) -> Option<u64> {
        match self {
            Self::Number(value) => Some(*value),
            _ => None,
        }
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
struct JsonValueParser<'a> {
    text: &'a [u8],
    pos: usize,
}
impl<'a> JsonValueParser<'a> {
    fn new(text: &'a str) -> Self {
        Self {
            text: text.as_bytes(),
            pos: 0,
        }
    }
    fn ws(&mut self) {
        while matches!(self.text.get(self.pos), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.pos += 1;
        }
    }
    fn value(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        if depth > MAX_JSON_DEPTH {
            return Err(self.error("JSON nesting too deep"));
        }
        self.ws();
        match self.text.get(self.pos) {
            Some(b'{') => self.object(depth),
            Some(b'[') => self.array(depth),
            Some(b'"') => Ok(JsonValue::String(self.string()?)),
            Some(b'-' | b'0'..=b'9') => self.number(),
            Some(b't') if self.take(b"true") => Ok(JsonValue::Bool),
            Some(b'f') if self.take(b"false") => Ok(JsonValue::Bool),
            Some(b'n') if self.take(b"null") => Ok(JsonValue::Null),
            _ => Err(self.error("invalid JSON value")),
        }
    }
    fn object(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        self.pos += 1;
        let mut out = BTreeMap::new();
        self.ws();
        if self.take_byte(b'}') {
            return Ok(JsonValue::Object(out));
        }
        loop {
            self.ws();
            let key = self.string()?;
            self.ws();
            if !self.take_byte(b':') {
                return Err(self.error("expected colon"));
            }
            let value = self.value(depth + 1)?;
            if out.insert(key.clone(), value).is_some() {
                return Err(DistributionError::Manifest(format!(
                    "duplicate field {key}"
                )));
            }
            self.ws();
            if self.take_byte(b'}') {
                return Ok(JsonValue::Object(out));
            }
            if !self.take_byte(b',') {
                return Err(self.error("expected comma"));
            }
        }
    }
    fn array(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        self.pos += 1;
        let mut out = Vec::new();
        self.ws();
        if self.take_byte(b']') {
            return Ok(JsonValue::Array(out));
        }
        loop {
            out.push(self.value(depth + 1)?);
            self.ws();
            if self.take_byte(b']') {
                return Ok(JsonValue::Array(out));
            }
            if !self.take_byte(b',') {
                return Err(self.error("expected comma"));
            }
        }
    }
    fn string(&mut self) -> Result<String, DistributionError> {
        if !self.take_byte(b'"') {
            return Err(self.error("expected string"));
        }
        let mut out = String::new();
        while let Some(byte) = self.text.get(self.pos).copied() {
            match byte {
                b'"' => {
                    self.pos += 1;
                    return Ok(out);
                }
                b'\\' => {
                    self.pos += 1;
                    let escaped = *self
                        .text
                        .get(self.pos)
                        .ok_or_else(|| self.error("unterminated escape"))?;
                    self.pos += 1;
                    match escaped {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{0008}'),
                        b'f' => out.push('\u{000c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => self.unicode_escape(&mut out)?,
                        _ => return Err(self.error("unsupported escape")),
                    }
                }
                b if b.is_ascii_control() => {
                    return Err(self.error("control character in string"));
                }
                _ => {
                    let start = self.pos;
                    while let Some(byte) = self.text.get(self.pos).copied() {
                        if byte == b'"' || byte == b'\\' || byte.is_ascii_control() {
                            break;
                        }
                        self.pos += 1;
                    }
                    let raw = std::str::from_utf8(&self.text[start..self.pos])
                        .map_err(|_| self.error("invalid UTF-8 in string"))?;
                    out.push_str(raw);
                }
            }
        }
        Err(self.error("unterminated string"))
    }
    fn unicode_escape(&mut self, out: &mut String) -> Result<(), DistributionError> {
        let first = self.hex_quad()?;
        match first {
            0xD800..=0xDBFF => {
                if !self.take(b"\\u") {
                    return Err(self.error("high surrogate without low surrogate"));
                }
                let second = self.hex_quad()?;
                if !(0xDC00..=0xDFFF).contains(&second) {
                    return Err(self.error("invalid low surrogate"));
                }
                let codepoint = 0x1_0000 + ((first - 0xD800) << 10) + (second - 0xDC00);
                out.push(
                    char::from_u32(codepoint)
                        .ok_or_else(|| self.error("invalid Unicode escape"))?,
                );
            }
            0xDC00..=0xDFFF => return Err(self.error("unexpected low surrogate")),
            value => {
                out.push(char::from_u32(value).ok_or_else(|| self.error("invalid Unicode escape"))?)
            }
        }
        Ok(())
    }
    fn hex_quad(&mut self) -> Result<u32, DistributionError> {
        let start = self.pos;
        if self.pos + 4 > self.text.len() {
            return Err(self.error("incomplete Unicode escape"));
        }
        self.pos += 4;
        let mut value = 0;
        for byte in &self.text[start..self.pos] {
            value = (value << 4)
                | match byte {
                    b'0'..=b'9' => u32::from(byte - b'0'),
                    b'a'..=b'f' => u32::from(byte - b'a' + 10),
                    b'A'..=b'F' => u32::from(byte - b'A' + 10),
                    _ => return Err(self.error("invalid Unicode escape")),
                };
        }
        Ok(value)
    }
    fn number(&mut self) -> Result<JsonValue, DistributionError> {
        let start = self.pos;
        self.take_byte(b'-');
        if self.take_byte(b'0') {
            if self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                return Err(self.error("leading zero in number"));
            }
        } else if !matches!(self.text.get(self.pos), Some(b'1'..=b'9')) {
            return Err(self.error("invalid number"));
        } else {
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
        }
        if self.take_byte(b'.') {
            let fraction = self.pos;
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
            if self.pos == fraction {
                return Err(self.error("invalid number fraction"));
            }
        }
        if matches!(self.text.get(self.pos), Some(b'e' | b'E')) {
            self.pos += 1;
            if self.take_byte(b'+') {
                // The sign is optional and mutually exclusive.
            } else {
                self.take_byte(b'-');
            }
            let exponent = self.pos;
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
            if self.pos == exponent {
                return Err(self.error("invalid number exponent"));
            }
        }
        let raw = std::str::from_utf8(&self.text[start..self.pos])
            .map_err(|_| self.error("invalid number encoding"))?;
        match raw.parse() {
            Ok(value) => Ok(JsonValue::Number(value)),
            Err(_) => Ok(JsonValue::OtherNumber),
        }
    }
    fn take(&mut self, bytes: &[u8]) -> bool {
        if self.text.get(self.pos..self.pos + bytes.len()) == Some(bytes) {
            self.pos += bytes.len();
            true
        } else {
            false
        }
    }
    fn take_byte(&mut self, byte: u8) -> bool {
        if self.text.get(self.pos) == Some(&byte) {
            self.pos += 1;
            true
        } else {
            false
        }
    }
    fn finish(&mut self) -> Result<(), DistributionError> {
        self.ws();
        if self.pos == self.text.len() {
            Ok(())
        } else {
            Err(self.error("trailing JSON content"))
        }
    }
    fn error(&self, reason: &'static str) -> DistributionError {
        DistributionError::Manifest(format!("JSON at {}: {reason}", self.pos))
    }
}

impl ReleaseManifest {
    fn parse(bytes: &[u8]) -> Result<Self, DistributionError> {
        Self::parse_structured(bytes)
    }

    fn parse_structured(bytes: &[u8]) -> Result<Self, DistributionError> {
        if bytes.len() > MAX_BYTES {
            return Err(DistributionError::Manifest("manifest too large".into()));
        }
        let mut parser = JsonValueParser::new(
            std::str::from_utf8(bytes)
                .map_err(|_| DistributionError::Manifest("manifest is not UTF-8".into()))?,
        );
        let value = parser.value(0)?;
        parser.finish()?;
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
