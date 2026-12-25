use lingxi_windows_offline_settings::{
    AuxiliaryResource, AuxiliaryRule, OfflineSettingsSnapshot, ResourceIdentity,
    MAX_DICTIONARY_FILE_BYTES,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
};

const MAX_MANIFEST_BYTES: u64 = 1024 * 1024;
const RELEASED_EXTENSION_PREFIX: &str = "released-extension-";
/// Auxiliary tables and text resources keep the engine's table limit.
const MAX_TABLE_BYTES: u64 = engine::constants::AUX_TABLE_MAX_BYTES as u64;

#[derive(Deserialize)]
struct Manifest {
    schema_version: u32,
    release_id: String,
    default_resource_ids: Vec<String>,
    resources: Vec<Resource>,
}

#[derive(Deserialize)]
struct Resource {
    id: String,
    kind: String,
    filename: String,
    format_version: u32,
}

fn valid_release(id: &str) -> bool {
    let parts: Vec<_> = id.split('.').collect();
    parts.len() == 4
        && parts[0].len() == 4
        && parts[1].len() == 2
        && parts[2].len() == 2
        && parts[3].len() <= 16
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
}

#[cfg(test)]
pub(crate) fn base_path(root: &Path, active: &str, json: &str) -> Option<PathBuf> {
    official_path(root, active, json, "base", None)
}

pub(crate) fn official_path(
    root: &Path,
    active: &str,
    json: &str,
    kind: &str,
    id: Option<&str>,
) -> Option<PathBuf> {
    let manifest: Manifest = serde_json::from_str(json).ok()?;
    if manifest.schema_version != 1 || manifest.release_id != active || !valid_release(active) {
        return None;
    }
    let mut resources = manifest
        .resources
        .iter()
        .filter(|r| r.kind == kind && id.is_none_or(|id| r.id == id))
        // Optional extensions are listed beside the default one and are only found by ID.
        .filter(|r| {
            kind != "extension" || id.is_some() || manifest.default_resource_ids.contains(&r.id)
        });
    let resource = resources.next()?;
    if resources.next().is_some()
        || resource.format_version != 1
        || (kind == "base" && !manifest.default_resource_ids.contains(&resource.id))
    {
        return None;
    }
    let (category, suffix) = match kind {
        "base" => ("base", ".lx"),
        "extension" => ("extensions", ".lx"),
        "english" | "emoji" => ("base", ".tsv"),
        "auxiliary" => ("auxiliary", ".tsv"),
        _ => return None,
    };
    let name = resource.filename.strip_suffix(suffix)?;
    let first = name.split('.').next()?.to_ascii_uppercase();
    if name.is_empty()
        || name.starts_with('.')
        || !name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
        || matches!(first.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || ["COM", "LPT"].iter().any(|prefix| {
            first
                .strip_prefix(prefix)
                .is_some_and(|n| n.len() == 1 && n.as_bytes()[0].is_ascii_digit())
        })
    {
        return None;
    }
    Some(
        root.join(category)
            .join("official")
            .join(active)
            .join(&resource.filename),
    )
}

pub(crate) fn user_root() -> Option<PathBuf> {
    let root = PathBuf::from(std::env::var_os("APPDATA")?).join("Lingxi");
    root.is_absolute().then_some(root)
}

fn bounded_text(path: &Path) -> Option<String> {
    let mut buffer = String::new();
    fs::File::open(path)
        .ok()?
        .take(MAX_MANIFEST_BYTES + 1)
        .read_to_string(&mut buffer)
        .ok()?;
    ((buffer.len() as u64) <= MAX_MANIFEST_BYTES).then_some(buffer)
}

fn resolve_dictionary(
    root: &Path,
    identity: &ResourceIdentity,
    is_base: bool,
) -> Option<(PathBuf, fs::File)> {
    let (built_in, kind) = if is_base {
        ("bundled-base", "base")
    } else {
        ("bundled-domain", "extension")
    };
    let path = if identity.id == built_in {
        active_resource(root, kind, None)?
    } else if let Some(id) = identity
        .id
        .strip_prefix(RELEASED_EXTENSION_PREFIX)
        .filter(|_| !is_base)
    {
        active_resource(root, kind, Some(id))?
    } else {
        private_resource(root, identity, kind, "lx")?
    };
    let file = open_verified(root, &path, &identity.sha256, MAX_DICTIONARY_FILE_BYTES)?;
    Some((path, file))
}

fn active_resource(root: &Path, kind: &str, id: Option<&str>) -> Option<PathBuf> {
    #[derive(Deserialize)]
    struct Active {
        active: String,
    }
    let dict = root.join("dict");
    let active: Active = serde_json::from_str(&bounded_text(&dict.join("active.json"))?).ok()?;
    if !valid_release(&active.active) {
        return None;
    }
    let manifest = bounded_text(
        &dict
            .join("releases")
            .join(&active.active)
            .join("manifest.json"),
    )?;
    official_path(&dict, &active.active, &manifest, kind, id)
}

fn private_resource(
    root: &Path,
    identity: &ResourceIdentity,
    kind: &str,
    extension: &str,
) -> Option<PathBuf> {
    let digest = identity.id.strip_prefix(kind)?.strip_prefix('-')?;
    if !digest.eq_ignore_ascii_case(&identity.sha256) {
        return None;
    }
    Some(
        root.join("dictionaries")
            .join("files")
            .join(format!("{}.{extension}", identity.id)),
    )
}

fn load_auxiliary(root: &Path, resource: &AuxiliaryResource) -> Option<engine::AuxiliaryIndex> {
    use std::io::{Seek, SeekFrom};
    let identity = &resource.identity;
    let path = if let Some(id) = identity.id.strip_prefix("released-auxiliary-") {
        active_resource(root, "auxiliary", Some(id))?
    } else {
        private_resource(root, identity, "auxiliary", "tsv")?
    };
    let mut lease = open_verified(root, &path, &identity.sha256, MAX_TABLE_BYTES)?;
    lease.seek(SeekFrom::Start(0)).ok()?;
    let mut input = String::new();
    lease
        .take(MAX_TABLE_BYTES + 1)
        .read_to_string(&mut input)
        .ok()?;
    let rule = match resource.rule {
        AuxiliaryRule::None => engine::AuxiliaryWordRule::None,
        AuxiliaryRule::FirstLast => engine::AuxiliaryWordRule::FirstLast,
        AuxiliaryRule::Stroke => engine::AuxiliaryWordRule::Stroke,
    };
    engine::AuxiliaryIndex::parse(&input, rule).ok()
}

fn open_verified(root: &Path, path: &Path, digest: &str, limit: u64) -> Option<fs::File> {
    use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
    use windows::Win32::Storage::FileSystem::FILE_SHARE_READ;
    const REPARSE_POINT: u32 = 0x400;
    let relative = path.strip_prefix(root).ok()?;
    let mut checked = root.to_owned();
    for component in relative.components() {
        checked.push(component);
        let metadata = fs::symlink_metadata(&checked).ok()?;
        if metadata.file_attributes() & REPARSE_POINT != 0 {
            return None;
        }
    }
    // Keep the file read-only and non-deletable across Core's path-based open.
    let mut file = fs::OpenOptions::new()
        .read(true)
        .share_mode(FILE_SHARE_READ.0)
        .open(path)
        .ok()?;
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() || metadata.len() > limit {
        return None;
    }
    let mut hash = Sha256::new();
    let bytes = std::io::copy(&mut file.by_ref().take(limit + 1), &mut hash).ok()?;
    (bytes == metadata.len() && format!("{:x}", hash.finalize()).eq_ignore_ascii_case(digest))
        .then_some(file)
}

fn read_verified(root: &Path, path: &Path, digest: &str) -> Option<Vec<u8>> {
    use std::io::{Seek, SeekFrom};
    let mut file = open_verified(root, path, digest, MAX_TABLE_BYTES)?;
    file.seek(SeekFrom::Start(0)).ok()?;
    let mut bytes = Vec::new();
    file.take(MAX_TABLE_BYTES + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    ((bytes.len() as u64) <= MAX_TABLE_BYTES).then_some(bytes)
}

pub(crate) fn load(
    root: &Path,
    snapshot: &OfflineSettingsSnapshot,
) -> Option<crate::l1::LocalPinyin> {
    let resources = &snapshot.resources;
    let (base, _base_lease) = resolve_dictionary(root, resources.base.as_ref()?, true)?;
    let extensions = resources
        .extensions
        .iter()
        .map(|entry| (entry, resolve_dictionary(root, entry, false)))
        // An unusable optional extension is left out; the other dictionaries still work.
        .filter(|(entry, file)| file.is_some() || !entry.id.starts_with(RELEASED_EXTENSION_PREFIX))
        .map(|(_, file)| file)
        .collect::<Option<Vec<_>>>()?;
    let domains = extensions
        .iter()
        .map(|(path, _lease)| path.as_path())
        .collect::<Vec<_>>();
    let mut base = engine::Base::open_with_domains(&base, &domains).ok()?;
    if let Some(identity) = resources
        .english
        .as_ref()
        .filter(|_| snapshot.options.english)
    {
        let path = active_resource(root, "english", None)?;
        let bytes = read_verified(root, &path, &identity.sha256)?;
        base = base.with_english(engine::EnglishIndex::from_bytes(&bytes).ok()?);
    }
    if let Some(identity) = resources.emoji.as_ref().filter(|_| snapshot.options.emoji) {
        let path = active_resource(root, "emoji", None)?;
        let bytes = read_verified(root, &path, &identity.sha256)?;
        base = base.with_emoji(engine::EmojiIndex::parse_bytes(&bytes).ok()?);
    }
    let mut engine = crate::l1::LocalPinyin::new(base);
    // A table that cannot be used only turns auxiliary codes off.
    if let Some(index) = resources
        .auxiliary
        .as_ref()
        .filter(|_| snapshot.options.auxiliary.enabled)
        .and_then(|resource| load_auxiliary(root, resource))
    {
        engine.load_auxiliary(index);
    }
    Some(engine)
}
