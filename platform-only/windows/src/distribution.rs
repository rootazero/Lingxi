//! Platform-owned wire protocol and portable, atomic dictionary installation.
use crate::config::replace_file;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

pub type Result<T> = std::result::Result<T, String>;
fn error(value: impl std::fmt::Display) -> String {
    value.to_string()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resource {
    pub id: String,
    pub kind: String,
    pub version: String,
    pub format_version: u32,
    pub url: String,
    pub filename: String,
    pub byte_length: u64,
    pub sha256: String,
    pub dependencies: Vec<String>,
    pub license: String,
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReleaseManifest {
    pub schema_version: u32,
    pub release_id: String,
    pub tool_revision: String,
    pub source_revision: String,
    pub capabilities: BTreeMap<String, u32>,
    pub default_resource_ids: Vec<String>,
    pub resources: Vec<Resource>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChannelEntry {
    pub series: String,
    pub release_id: String,
    pub manifest_url: String,
    pub manifest_sha256: String,
    pub capabilities: BTreeMap<String, u32>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Channel {
    pub schema_version: u32,
    pub releases: Vec<ChannelEntry>,
    pub withdrawn_release_ids: Vec<String>,
}

fn safe(value: &str) -> bool {
    !value.is_empty()
        && !value.starts_with('.')
        && value
            .bytes()
            .all(|x| x.is_ascii_alphanumeric() || b"._-".contains(&x))
}
fn release_id(value: &str) -> bool {
    let p: Vec<_> = value.split('.').collect();
    p.len() == 4
        && p[0].len() == 4
        && p[1].len() == 2
        && p[2].len() == 2
        && p.iter()
            .all(|x| !x.is_empty() && x.bytes().all(|b| b.is_ascii_digit()))
}
fn hash(value: &str, size: usize) -> bool {
    value.len() == size && value.bytes().all(|x| x.is_ascii_hexdigit())
}
fn capabilities(value: &BTreeMap<String, u32>) -> bool {
    !value.is_empty()
        && value.iter().all(|(key, version)| {
            matches!(
                key.as_str(),
                "lx" | "english" | "emoji" | "auxiliary" | "lexical_tables"
            ) && *version == 1
        })
}
pub(crate) fn valid_url(value: &str) -> bool {
    let Ok(url) = value.parse::<ureq::http::Uri>() else {
        return false;
    };
    url.scheme_str() == Some("https") && url.host().is_some()
        || url.scheme_str() == Some("http")
            && matches!(url.host(), Some("127.0.0.1" | "localhost" | "[::1]"))
}
impl ReleaseManifest {
    pub fn validate(&self) -> Result<()> {
        if self.schema_version != 1
            || !release_id(&self.release_id)
            || !hash(&self.tool_revision, 40)
            || !hash(&self.source_revision, 40)
            || !capabilities(&self.capabilities)
        {
            return Err("Unsupported dictionary release schema or capabilities".into());
        }
        let ids: BTreeSet<_> = self.resources.iter().map(|r| &r.id).collect();
        let files: BTreeSet<_> = self.resources.iter().map(|r| &r.filename).collect();
        if ids.len() != self.resources.len()
            || files.len() != self.resources.len()
            || self.resources.iter().filter(|r| r.kind == "base").count() != 1
            || self.default_resource_ids.is_empty()
            || self.default_resource_ids.iter().any(|id| !ids.contains(id))
        {
            return Err("Invalid resource identities or default dictionaries".into());
        }
        for resource in &self.resources {
            if !safe(&resource.id)
                || !safe(&resource.filename)
                || resource.version.trim().is_empty()
                || resource.format_version != 1
                || resource.byte_length == 0
                || !hash(&resource.sha256, 64)
                || !valid_url(&resource.url)
                || resource.license.trim().is_empty()
                || !matches!(
                    resource.kind.as_str(),
                    "base"
                        | "extension"
                        | "english"
                        | "emoji"
                        | "emoji_search"
                        | "levels"
                        | "auxiliary"
                        | "metadata"
                        | "license"
                )
            {
                return Err(format!("Invalid dictionary resource: {}", resource.id));
            }
            if resource.dependencies.iter().any(|id| !ids.contains(id))
                || resource.kind != "license"
                    && !resource.dependencies.iter().any(|id| {
                        self.resources
                            .iter()
                            .any(|r| &r.id == id && r.kind == "license")
                    })
            {
                return Err(format!(
                    "Missing resource or license dependency: {}",
                    resource.id
                ));
            }
            self.visit(&resource.id, &mut BTreeSet::new())?;
        }
        Ok(())
    }
    fn visit<'a>(&'a self, id: &'a str, path: &mut BTreeSet<&'a str>) -> Result<()> {
        if !path.insert(id) {
            return Err("Cyclic dictionary dependency".into());
        }
        let resource = self
            .resources
            .iter()
            .find(|r| r.id == id)
            .ok_or("Missing dependency")?;
        for child in &resource.dependencies {
            self.visit(child, path)?;
        }
        path.remove(id);
        Ok(())
    }
}
impl Channel {
    pub fn compatible_release(&self) -> Result<Option<ChannelEntry>> {
        if self.schema_version != 1 {
            return Err("Unsupported dictionary channel schema".into());
        }
        for entry in &self.releases {
            if entry.series.trim().is_empty()
                || !release_id(&entry.release_id)
                || !hash(&entry.manifest_sha256, 64)
                || !valid_url(&entry.manifest_url)
                || entry.capabilities.is_empty()
                || entry.capabilities.values().any(|v| *v == 0)
            {
                return Err("Invalid dictionary channel entry".into());
            }
        }
        Ok(self
            .releases
            .iter()
            .filter(|entry| {
                capabilities(&entry.capabilities)
                    && !self.withdrawn_release_ids.contains(&entry.release_id)
            })
            .max_by_key(|entry| {
                entry
                    .release_id
                    .split('.')
                    .map(|p| p.parse::<u32>().unwrap_or_default())
                    .collect::<Vec<_>>()
            })
            .cloned())
    }
}
pub fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}
pub fn sha256_file(file: &Path) -> Result<String> {
    let mut input = File::open(file).map_err(error)?;
    let mut digest = Sha256::new();
    let mut buffer = vec![0; 1024 * 1024];
    loop {
        let count = input.read(&mut buffer).map_err(error)?;
        if count == 0 {
            break;
        }
        digest.update(&buffer[..count]);
    }
    Ok(format!("{:x}", digest.finalize()))
}
#[derive(Debug, Clone)]
pub struct InstalledRelease {
    pub root: PathBuf,
    pub manifest: ReleaseManifest,
}
impl InstalledRelease {
    pub fn resource(&self, id: &str) -> Option<PathBuf> {
        self.manifest
            .resources
            .iter()
            .find(|r| r.id == id)
            .map(|r| self.path(r))
    }
    pub fn kind(&self, kind: &str) -> Option<PathBuf> {
        self.manifest
            .resources
            .iter()
            .find(|r| r.kind == kind)
            .map(|r| self.path(r))
    }
    pub fn path(&self, resource: &Resource) -> PathBuf {
        let category = match resource.kind.as_str() {
            "base" | "english" | "emoji" | "emoji_search" | "levels" => Some("base"),
            "extension" => Some("extensions"),
            "auxiliary" => Some("auxiliary"),
            _ => None,
        };
        let directory = category
            .map(|c| {
                self.root
                    .join(c)
                    .join("official")
                    .join(&self.manifest.release_id)
            })
            .unwrap_or_else(|| self.root.join("releases").join(&self.manifest.release_id));
        directory.join(&resource.filename)
    }
    pub(crate) fn verify(&self) -> Result<()> {
        for r in &self.manifest.resources {
            verify_file(&self.path(r), r)?;
        }
        Ok(())
    }
}
fn verify_file(file: &Path, resource: &Resource) -> Result<()> {
    let metadata = fs::symlink_metadata(file).map_err(error)?;
    if !metadata.is_file()
        || metadata.file_type().is_symlink()
        || metadata.len() != resource.byte_length
        || sha256_file(file)? != resource.sha256
    {
        return Err(format!("Dictionary size/hash mismatch: {}", resource.id));
    }
    Ok(())
}
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct ActiveState {
    active: Option<String>,
    previous: Option<String>,
    #[serde(default)]
    blocked: BTreeSet<String>,
}
#[derive(Debug, Clone)]
pub struct Installation {
    pub root: PathBuf,
}
impl Installation {
    pub fn new(root: PathBuf) -> Self {
        Self { root }
    }
    fn state(&self) -> Result<ActiveState> {
        read_json(&self.root.join("active.json"))
    }
    pub fn active(&self) -> Result<Option<InstalledRelease>> {
        self.load(self.state()?.active.as_deref())
    }
    pub fn previous(&self) -> Result<Option<InstalledRelease>> {
        self.load(self.state()?.previous.as_deref())
    }
    pub fn blocked(&self) -> Result<BTreeSet<String>> {
        Ok(self.state()?.blocked)
    }
    fn load(&self, id: Option<&str>) -> Result<Option<InstalledRelease>> {
        let Some(id) = id else { return Ok(None) };
        if !release_id(id) {
            return Err("Invalid installed release identity".into());
        }
        let manifest: ReleaseManifest = serde_json::from_slice(
            &fs::read(self.root.join("releases").join(id).join("manifest.json")).map_err(error)?,
        )
        .map_err(error)?;
        manifest.validate()?;
        if manifest.release_id != id {
            return Err("Mismatched installed release identity".into());
        }
        Ok(Some(InstalledRelease {
            root: self.root.clone(),
            manifest,
        }))
    }
    pub fn prepare(&self, stage: &Path, manifest: &ReleaseManifest) -> Result<InstalledRelease> {
        manifest.validate()?;
        if !fs::canonicalize(stage)
            .map_err(error)?
            .starts_with(fs::canonicalize(self.root.join("staging")).map_err(error)?)
            || fs::symlink_metadata(stage)
                .map_err(error)?
                .file_type()
                .is_symlink()
        {
            return Err("Invalid staging directory".into());
        }
        for resource in &manifest.resources {
            verify_file(&stage.join(&resource.filename), resource)?;
        }
        let installed = InstalledRelease {
            root: self.root.clone(),
            manifest: manifest.clone(),
        };
        let directory = self.root.join("releases").join(&manifest.release_id);
        if directory.join("manifest.json").exists() {
            let prior = self
                .load(Some(&manifest.release_id))?
                .ok_or("Missing installed manifest")?;
            if prior.manifest != *manifest {
                return Err("Cannot overwrite immutable dictionary release".into());
            }
            prior.verify()?;
            fs::remove_dir_all(stage).map_err(error)?;
            return Ok(prior);
        }
        for category in ["base", "extensions", "auxiliary"] {
            let destination = self
                .root
                .join(category)
                .join("official")
                .join(&manifest.release_id);
            if destination.exists() {
                fs::remove_dir_all(&destination).map_err(error)?;
            }
            fs::create_dir_all(&destination).map_err(error)?;
        }
        fs::create_dir_all(&directory).map_err(error)?;
        for resource in &manifest.resources {
            fs::rename(stage.join(&resource.filename), installed.path(resource)).map_err(error)?;
        }
        atomic_json(&directory.join("manifest.json"), manifest)?;
        fs::remove_dir_all(stage).map_err(error)?;
        Ok(installed)
    }
    pub fn activate(&self, release: &InstalledRelease) -> Result<()> {
        let prepared = self
            .load(Some(&release.manifest.release_id))?
            .ok_or("Release was not prepared")?;
        if prepared.manifest != release.manifest || release.root != self.root {
            return Err("Invalid prepared release".into());
        }
        let mut state = self.state()?;
        if state.active.as_ref() == Some(&release.manifest.release_id) {
            return Ok(());
        }
        state.previous = state.active;
        state.active = Some(release.manifest.release_id.clone());
        atomic_json(&self.root.join("active.json"), &state)
    }
    pub fn rollback(&self) -> Result<InstalledRelease> {
        let state = self.state()?;
        let target = self
            .load(state.previous.as_deref())?
            .ok_or("No previous dictionary version")?;
        target.verify()?;
        self.rollback_prepared(&target)?;
        Ok(target)
    }
    pub(crate) fn rollback_prepared(&self, target: &InstalledRelease) -> Result<()> {
        let mut state = self.state()?;
        if state.previous.as_ref() != Some(&target.manifest.release_id) || target.root != self.root
        {
            return Err("Previous release changed before rollback".into());
        }
        if let Some(id) = state.active {
            state.blocked.insert(id);
        }
        state.previous = None;
        state.active = Some(target.manifest.release_id.clone());
        atomic_json(&self.root.join("active.json"), &state)
    }
}
static SERIAL: AtomicU64 = AtomicU64::new(0);
pub(crate) fn atomic_json<T: Serialize>(path: &Path, value: &T) -> Result<()> {
    let parent = path.parent().ok_or("Missing record parent")?;
    fs::create_dir_all(parent).map_err(error)?;
    let temp = parent.join(format!(
        ".record-{}-{}.tmp",
        std::process::id(),
        SERIAL.fetch_add(1, Ordering::Relaxed)
    ));
    let result = (|| {
        let mut file = File::create(&temp).map_err(error)?;
        file.write_all(&serde_json::to_vec_pretty(value).map_err(error)?)
            .map_err(error)?;
        file.sync_all().map_err(error)?;
        drop(file);
        replace_file(&temp, path).map_err(error)
    })();
    if result.is_err() {
        let _ = fs::remove_file(temp);
    }
    result
}
pub(crate) fn read_json<T: for<'a> Deserialize<'a> + Default>(path: &Path) -> Result<T> {
    match fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(error),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(T::default()),
        Err(e) => Err(error(e)),
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct UpdatePolicy {
    pub automatic_checks: bool,
    pub automatic_install: bool,
    pub ignored_release_id: Option<String>,
    pub last_attempt: Option<u64>,
    pub last_success: Option<u64>,
    pub next_check: u64,
    pub failure_count: usize,
}
impl Default for UpdatePolicy {
    fn default() -> Self {
        Self {
            automatic_checks: true,
            automatic_install: false,
            ignored_release_id: None,
            last_attempt: None,
            last_success: None,
            next_check: 0,
            failure_count: 0,
        }
    }
}
impl UpdatePolicy {
    pub fn should_check(&self, now: u64, manual: bool) -> bool {
        manual || self.automatic_checks && now >= self.next_check
    }
    pub fn succeeded(&mut self, now: u64, jitter: u64) {
        self.last_success = Some(now);
        self.next_check = now + 86400 + jitter.min(7200);
        self.failure_count = 0;
    }
    pub fn failed(&mut self, now: u64, retry_after: Option<u64>) {
        let delay = [300, 1800, 7200, 86400][self.failure_count.min(3)];
        self.failure_count += 1;
        self.next_check = now + delay.max(retry_after.unwrap_or_default());
    }
}
