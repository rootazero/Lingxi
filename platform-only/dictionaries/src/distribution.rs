//! Platform-owned wire protocol and portable, atomic dictionary installation.
use crate::files::replace_file;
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
/// `YY.M.D` without leading zeros.
/// IDs published up to 2026-12-27 look like `2026.12.27.1` and stay valid.
fn release_id(value: &str) -> bool {
    let p: Vec<_> = value.split('.').collect();
    if !p
        .iter()
        .all(|x| !x.is_empty() && x.bytes().all(|b| b.is_ascii_digit()))
    {
        return false;
    }
    let plain = |x: &&str| x.len() <= 2 && !x.starts_with('0');
    match p[0].len() {
        2 => p.len() == 3 && p[1..].iter().all(plain),
        4 => p.len() == 4 && p[1].len() == 2 && p[2].len() == 2,
        _ => false,
    }
}
/// Both forms as year, month, day and number, so that `26.12.28` is newer than `2026.12.27.1`.
fn release_order(id: &str) -> [u32; 4] {
    let mut order = [0, 0, 0, 1];
    for (slot, part) in order.iter_mut().zip(id.split('.')) {
        *slot = part.parse().unwrap_or_default();
    }
    order[0] %= 100;
    order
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
pub fn valid_url(value: &str) -> bool {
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
            .max_by_key(|entry| release_order(&entry.release_id))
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
    /// Resources this install should hold: the required ones plus those the user keeps.
    pub expected: BTreeSet<String>,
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
    pub fn intact(&self, resource: &Resource) -> Result<()> {
        verify_file(&self.path(resource), resource)
    }
    /// Damage in a required resource fails the release. An optional one only disables itself,
    /// so callers check those one at a time.
    pub fn verify(&self) -> Result<()> {
        let required = self.manifest.required_ids();
        for r in self
            .manifest
            .resources
            .iter()
            .filter(|r| required.contains(&r.id))
        {
            self.intact(r)?;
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
    /// Reads only the activation record, for callers that poll.
    pub fn active_id(&self) -> Result<Option<String>> {
        Ok(self.state()?.active)
    }
    pub fn has_previous(&self) -> Result<bool> {
        Ok(self.state()?.previous.is_some())
    }
    pub fn previous(&self) -> Result<Option<InstalledRelease>> {
        self.load(self.state()?.previous.as_deref())
    }
    pub fn blocked(&self) -> Result<BTreeSet<String>> {
        Ok(self.state()?.blocked)
    }
    pub fn release(&self, id: &str) -> Result<Option<InstalledRelease>> {
        self.load_record(Some(id))
    }
    fn load(&self, id: Option<&str>) -> Result<Option<InstalledRelease>> {
        let Some(mut release) = self.load_record(id)? else {
            return Ok(None);
        };
        // An unreadable list must not take the required dictionaries down with it.
        let wanted = self.wanted_for(&release).unwrap_or_else(|problem| {
            eprintln!("Optional resource list: {problem}");
            self.installed_optional_ids(&release)
        });
        release.expected = release.manifest.expected_ids(&wanted);
        Ok(Some(release))
    }
    /// The published manifest, expecting only its required resources.
    fn load_record(&self, id: Option<&str>) -> Result<Option<InstalledRelease>> {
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
            expected: manifest.required_ids(),
            manifest,
        }))
    }
    /// Publishes the resources in `ids` from `stage`. A release that is already installed only
    /// needs the missing or damaged files staged, and keeps every intact one.
    pub fn prepare(
        &self,
        stage: &Path,
        manifest: &ReleaseManifest,
        ids: &BTreeSet<String>,
    ) -> Result<InstalledRelease> {
        manifest.validate()?;
        if !ids.is_superset(&manifest.required_ids()) || manifest.closure(ids) != *ids {
            return Err("Incomplete dictionary resource selection".into());
        }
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
        let selected: Vec<_> = manifest
            .resources
            .iter()
            .filter(|r| ids.contains(&r.id))
            .collect();
        let directory = self.root.join("releases").join(&manifest.release_id);
        let prior = if directory.join("manifest.json").exists() {
            let prior = self
                .load_record(Some(&manifest.release_id))?
                .ok_or("Missing installed manifest")?;
            if prior.manifest != *manifest {
                return Err("Cannot overwrite immutable dictionary release".into());
            }
            Some(prior)
        } else {
            None
        };
        for resource in &selected {
            let file = stage.join(&resource.filename);
            if prior.is_none() || fs::symlink_metadata(&file).is_ok() {
                verify_file(&file, resource)?;
            }
        }
        if let Some(mut prior) = prior {
            let damaged: Vec<_> = selected
                .into_iter()
                .filter(|r| prior.intact(r).is_err())
                .collect();
            // Every replacement is checked before the first installed file changes.
            for resource in &damaged {
                verify_file(&stage.join(&resource.filename), resource)?;
            }
            for resource in damaged {
                let installed = prior.path(resource);
                let parent = installed.parent().ok_or("Missing resource parent")?;
                self.reject_links(parent)?;
                fs::create_dir_all(parent).map_err(error)?;
                replace_file(&stage.join(&resource.filename), &installed).map_err(error)?;
            }
            fs::remove_dir_all(stage).map_err(error)?;
            prior.expected = ids.clone();
            return Ok(prior);
        }
        let installed = InstalledRelease {
            root: self.root.clone(),
            manifest: manifest.clone(),
            expected: ids.clone(),
        };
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
        for resource in selected {
            fs::rename(stage.join(&resource.filename), installed.path(resource)).map_err(error)?;
        }
        atomic_json(&directory.join("manifest.json"), manifest)?;
        fs::remove_dir_all(stage).map_err(error)?;
        Ok(installed)
    }
    /// A linked directory below the root would redirect writes or deletions outside it.
    pub fn reject_links(&self, directory: &Path) -> Result<()> {
        let linked = directory
            .ancestors()
            .take_while(|path| *path != self.root)
            .any(|path| fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_symlink()));
        if linked {
            return Err("Linked dictionary directory".into());
        }
        Ok(())
    }
    pub fn activate(&self, release: &InstalledRelease) -> Result<()> {
        let prepared = self
            .load_record(Some(&release.manifest.release_id))?
            .ok_or("Release was not prepared")?;
        if prepared.manifest != release.manifest || release.root != self.root {
            return Err("Invalid prepared release".into());
        }
        let mut state = self.state()?;
        if state.active.as_ref() == Some(&release.manifest.release_id) {
            return Ok(());
        }
        self.adopt_installed_optionals(state.active.as_deref())?;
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
    pub fn rollback_prepared(&self, target: &InstalledRelease) -> Result<()> {
        let mut state = self.state()?;
        if state.previous.as_ref() != Some(&target.manifest.release_id) || target.root != self.root
        {
            return Err("Previous release changed before rollback".into());
        }
        self.adopt_installed_optionals(state.active.as_deref())?;
        if let Some(id) = state.active {
            state.blocked.insert(id);
        }
        state.previous = None;
        state.active = Some(target.manifest.release_id.clone());
        atomic_json(&self.root.join("active.json"), &state)
    }
}
static SERIAL: AtomicU64 = AtomicU64::new(0);
pub fn atomic_json<T: Serialize>(path: &Path, value: &T) -> Result<()> {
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
pub fn read_json<T: for<'a> Deserialize<'a> + Default>(path: &Path) -> Result<T> {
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
    /// Waits the normal day before the next automatic check, without counting a failure.
    pub fn postponed(&mut self, now: u64) {
        self.next_check = now + 86400;
    }
    pub fn failed(&mut self, now: u64, retry_after: Option<u64>) {
        let delay = [300, 1800, 7200, 86400][self.failure_count.min(3)];
        self.failure_count += 1;
        self.next_check = now + delay.max(retry_after.unwrap_or_default());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cases() -> BTreeMap<String, Vec<String>> {
        let file = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../distribution/fixtures/release-id/cases.json");
        serde_json::from_slice(&fs::read(file).unwrap()).unwrap()
    }

    fn entry(series: usize, id: &str) -> ChannelEntry {
        serde_json::from_value(serde_json::json!({
            "series": format!("s{series}"), "release_id": id, "capabilities": {"lx": 1},
            "manifest_url": "https://example.invalid/manifest.json", "manifest_sha256": "a".repeat(64),
        }))
        .unwrap()
    }

    fn newest(ids: &[&String]) -> Result<Option<String>> {
        let releases = ids.iter().enumerate().map(|(i, id)| entry(i, id)).collect();
        let channel = Channel {
            schema_version: 1,
            releases,
            withdrawn_release_ids: vec![],
        };
        Ok(channel.compatible_release()?.map(|entry| entry.release_id))
    }

    #[test]
    fn release_ids_match_the_shared_cases() {
        let cases = cases();
        for id in &cases["valid"] {
            assert_eq!(newest(&[id]).unwrap().as_ref(), Some(id));
        }
        for id in &cases["invalid"] {
            assert!(newest(&[id]).is_err(), "{id}");
        }
        for pair in cases["ascending"].windows(2) {
            let (older, newer) = (&pair[0], &pair[1]);
            assert_eq!(newest(&[older, newer]).unwrap().as_ref(), Some(newer));
            assert_eq!(newest(&[newer, older]).unwrap().as_ref(), Some(newer));
        }
    }
}
