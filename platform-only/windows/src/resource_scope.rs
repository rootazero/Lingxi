//! Which resources of a release must be installed, with the same meaning as the Apple clients.
use crate::distribution::{
    atomic_json, Installation, InstalledRelease, ReleaseManifest, Resource, Result,
};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeSet, fs, path::PathBuf};

impl ReleaseManifest {
    /// The IDs plus everything they depend on. IDs absent from this manifest are ignored.
    pub(crate) fn closure<'a>(
        &self,
        ids: impl IntoIterator<Item = &'a String>,
    ) -> BTreeSet<String> {
        let mut found = BTreeSet::new();
        let mut pending: Vec<&String> = ids.into_iter().collect();
        while let Some(id) = pending.pop() {
            let Some(resource) = self.resources.iter().find(|r| &r.id == id) else {
                continue;
            };
            if found.insert(id.clone()) {
                pending.extend(&resource.dependencies);
            }
        }
        found
    }
    /// Default resources with their dependencies, plus every metadata and license file.
    pub fn required_ids(&self) -> BTreeSet<String> {
        let descriptors = self
            .resources
            .iter()
            .filter(|r| matches!(r.kind.as_str(), "metadata" | "license"))
            .map(|r| &r.id);
        self.closure(self.default_resource_ids.iter().chain(descriptors))
    }
    pub fn optional_resources(&self) -> impl Iterator<Item = &Resource> {
        let required = self.required_ids();
        self.resources.iter().filter(move |r| {
            matches!(r.kind.as_str(), "extension" | "auxiliary" | "wubi86")
                && !required.contains(&r.id)
        })
    }
    pub fn expected_ids(&self, wanted: &BTreeSet<String>) -> BTreeSet<String> {
        let mut expected = self.required_ids();
        expected.extend(self.closure(wanted));
        expected
    }
}

/// `optional-resources.json`: the optional resources the user asked to keep.
#[derive(Serialize, Deserialize)]
struct WantedResources {
    schema_version: u32,
    resource_ids: Vec<String>,
}

impl Installation {
    fn wanted_file(&self) -> PathBuf {
        self.root.join("optional-resources.json")
    }
    /// `None` when there is no usable list. A list with another schema is an error, so that it
    /// is never replaced.
    pub(crate) fn recorded_wanted(&self) -> Result<Option<BTreeSet<String>>> {
        let bytes = match fs::read(self.wanted_file()) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.to_string()),
        };
        let Ok(value) = serde_json::from_slice::<serde_json::Value>(&bytes) else {
            return Ok(None);
        };
        if let Some(version) = value["schema_version"].as_i64() {
            if version != 1 {
                return Err(format!(
                    "Unsupported optional resource list schema {version}"
                ));
            }
        }
        Ok(serde_json::from_value::<WantedResources>(value)
            .ok()
            .map(|list| list.resource_ids.into_iter().collect()))
    }
    /// Read-only. Without a usable list, the optional resources the active release has
    /// installed and verified.
    pub fn wanted(&self) -> Result<BTreeSet<String>> {
        if let Some(recorded) = self.recorded_wanted()? {
            return Ok(recorded);
        }
        Ok(self
            .active()?
            .map(|active| self.installed_optional_ids(&active))
            .unwrap_or_default())
    }
    pub(crate) fn wanted_for(&self, release: &InstalledRelease) -> Result<BTreeSet<String>> {
        Ok(self
            .recorded_wanted()?
            .unwrap_or_else(|| self.installed_optional_ids(release)))
    }
    pub fn record_wanted(&self, ids: &BTreeSet<String>) -> Result<()> {
        let mut wanted = self.wanted()?;
        wanted.extend(ids.iter().cloned());
        self.save_wanted(&wanted)
    }
    pub(crate) fn save_wanted(&self, ids: &BTreeSet<String>) -> Result<()> {
        atomic_json(
            &self.wanted_file(),
            &WantedResources {
                schema_version: 1,
                resource_ids: ids.iter().cloned().collect(),
            },
        )
    }
    pub(crate) fn installed_optional_ids(&self, release: &InstalledRelease) -> BTreeSet<String> {
        let manifest = &release.manifest;
        let required = manifest.required_ids();
        manifest
            .optional_resources()
            .filter(|optional| {
                let own = manifest.closure([&optional.id]);
                manifest
                    .resources
                    .iter()
                    .filter(|r| own.contains(&r.id) && !required.contains(&r.id))
                    .all(|r| release.intact(r).is_ok())
            })
            .map(|r| r.id.clone())
            .collect()
    }
    /// Keeps what an older install already had before the active pointer leaves the only
    /// evidence of it. A list this version cannot read stays untouched.
    pub(crate) fn adopt_installed_optionals(&self, outgoing: Option<&str>) -> Result<()> {
        if !matches!(self.recorded_wanted(), Ok(None)) {
            return Ok(());
        }
        let Some(outgoing) = outgoing else {
            return Ok(());
        };
        match self.release(outgoing) {
            Ok(Some(release)) => self.save_wanted(&self.installed_optional_ids(&release)),
            _ => Ok(()),
        }
    }
}

impl Installation {
    /// The selected resources a download has to supply. A release that is not published yet
    /// needs all of them, because publishing it rebuilds its directories.
    pub(crate) fn missing(
        &self,
        manifest: &ReleaseManifest,
        ids: &BTreeSet<String>,
    ) -> Vec<Resource> {
        let published = self
            .root
            .join("releases")
            .join(&manifest.release_id)
            .join("manifest.json")
            .exists();
        let release = InstalledRelease {
            root: self.root.clone(),
            manifest: manifest.clone(),
            expected: ids.clone(),
        };
        manifest
            .resources
            .iter()
            .filter(|r| ids.contains(&r.id) && !(published && release.intact(r).is_ok()))
            .cloned()
            .collect()
    }
    /// Deletes these resources of one release. Absent files are already deleted.
    pub(crate) fn delete(&self, release: &InstalledRelease, ids: &BTreeSet<String>) -> Result<()> {
        for resource in release
            .manifest
            .resources
            .iter()
            .filter(|r| ids.contains(&r.id))
        {
            match fs::remove_file(release.path(resource)) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                    return Err(format!("Dictionary removal failed: {}: {e}", resource.id))
                }
                _ => {}
            }
        }
        Ok(())
    }
    /// Removes an optional resource from the active release and the wanted list. The list is
    /// written first, and restored when a file cannot be deleted so the removal can be repeated.
    /// True when something changed. Callers refuse resources that are in use.
    pub fn remove_optional(&self, id: &str) -> Result<bool> {
        let active = self.active()?.ok_or("Missing active dictionary release")?;
        let manifest = &active.manifest;
        if !manifest.optional_resources().any(|r| r.id == id) {
            return Err(format!("Not an optional dictionary resource: {id}"));
        }
        let wanted = self.wanted()?;
        let mut remaining = wanted.clone();
        remaining.remove(id);
        let id = id.to_owned();
        let unused: BTreeSet<_> = manifest
            .closure([&id])
            .difference(&manifest.expected_ids(&remaining))
            .cloned()
            .collect();
        let mut present = false;
        for resource in manifest.resources.iter().filter(|r| unused.contains(&r.id)) {
            let file = active.path(resource);
            self.reject_links(file.parent().ok_or("Missing resource parent")?)?;
            present |= fs::symlink_metadata(file).is_ok();
        }
        if !present && !wanted.contains(&id) {
            return Ok(false);
        }
        self.save_wanted(&remaining)?;
        if let Err(error) = self.delete(&active, &unused) {
            self.save_wanted(&wanted)?;
            return Err(error);
        }
        Ok(true)
    }
}
