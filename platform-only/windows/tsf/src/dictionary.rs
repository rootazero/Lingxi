use serde::Deserialize;
use std::path::{Path, PathBuf};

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

pub(crate) fn base_path(root: &Path, active: &str, json: &str) -> Option<PathBuf> {
    let manifest: Manifest = serde_json::from_str(json).ok()?;
    if manifest.schema_version != 1 || manifest.release_id != active || !valid_release(active) {
        return None;
    }
    let mut bases = manifest.resources.iter().filter(|r| r.kind == "base");
    let base = bases.next()?;
    if bases.next().is_some()
        || base.format_version != 1
        || !manifest.default_resource_ids.contains(&base.id)
    {
        return None;
    }
    let name = base.filename.strip_suffix(".lx")?;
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
        root.join("base")
            .join("official")
            .join(active)
            .join(&base.filename),
    )
}

#[cfg(windows)]
pub(crate) fn load() -> Option<crate::l1::LocalPinyin> {
    #[derive(Deserialize)]
    struct Active {
        active: String,
    }
    let root = PathBuf::from(std::env::var_os("APPDATA")?)
        .join("Lingxi")
        .join("dict");
    if !root.is_absolute() {
        return None;
    }
    let active: Active =
        serde_json::from_slice(&std::fs::read(root.join("active.json")).ok()?).ok()?;
    if !valid_release(&active.active) {
        return None;
    }
    let manifest = std::fs::read_to_string(
        root.join("releases")
            .join(&active.active)
            .join("manifest.json"),
    )
    .ok()?;
    let base = base_path(&root, &active.active, &manifest)?;
    Some(crate::l1::LocalPinyin::new(engine::Base::open(&base).ok()?))
}
