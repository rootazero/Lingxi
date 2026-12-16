//! Shared dictionary loading for querying, evaluation, and teaching.
use std::path::{Path, PathBuf};

use engine::{Base, Dictionary, EmojiIndex, EmojiSearchIndex, EnglishIndex};

use super::CommandResult;

pub fn open(dict: &Path, domain: Option<&Path>) -> Result<Base, Box<dyn std::error::Error>> {
    open_with_extensions(dict, domain, &[])
}

/// Like [`open`], plus further extension books merged into the domain slot the way the host
/// merges several enabled extensions.
pub fn open_with_extensions(
    dict: &Path,
    domain: Option<&Path>,
    extensions: &[PathBuf],
) -> Result<Base, Box<dyn std::error::Error>> {
    let mut base = Base::open(dict)?;
    let books = domain
        .into_iter()
        .chain(extensions.iter().map(PathBuf::as_path))
        .map(Dictionary::open)
        .collect::<Result<Vec<_>, _>>()?;
    if !books.is_empty() {
        base = base.with_domain(Dictionary::merge(books)?);
    }
    Ok(base)
}

pub(crate) fn validate_resources(
    base: &Path,
    domain: &Path,
    english: &Path,
    emoji: &Path,
    emoji_search: Option<&Path>,
    levels: Option<&Path>,
) -> CommandResult {
    let dictionaries = Base::open_with_domain(base, Some(domain)).map_err(|error| {
        format!(
            "base/domain ({} / {}): {error}",
            base.display(),
            domain.display()
        )
    })?;
    if dictionaries.dict.is_empty()
        || dictionaries
            .domain
            .as_ref()
            .is_none_or(Dictionary::is_empty)
    {
        return Err(format!(
            "empty base/domain: {} / {}",
            base.display(),
            domain.display()
        )
        .into());
    }
    drop(dictionaries);

    let english_bytes =
        std::fs::read(english).map_err(|error| format!("{}: {error}", english.display()))?;
    let index = EnglishIndex::from_bytes(&english_bytes)
        .map_err(|error| format!("{}: {error}", english.display()))?;
    if index.is_empty() {
        return Err(format!("{}: empty English index", english.display()).into());
    }

    let emoji_bytes =
        std::fs::read(emoji).map_err(|error| format!("{}: {error}", emoji.display()))?;
    EmojiIndex::parse_bytes(&emoji_bytes)
        .map_err(|error| format!("{}: {error}", emoji.display()))?;
    // The parser allows an empty index; a complete pack must contain at least one row.
    if !emoji_bytes
        .split(|&byte| byte == b'\n')
        .skip(1)
        .any(|line| {
            let line = line.strip_suffix(b"\r").unwrap_or(line);
            !line.is_empty() && !line.starts_with(b"#")
        })
    {
        return Err(format!("{}: empty Emoji index", emoji.display()).into());
    }
    if let Some(path) = emoji_search {
        let bytes = std::fs::read(path).map_err(|error| format!("{}: {error}", path.display()))?;
        EmojiSearchIndex::parse_bytes(&bytes)
            .map_err(|error| format!("{}: {error}", path.display()))?;
        if !std::str::from_utf8(&bytes)?
            .lines()
            .skip(1)
            .any(|line| !line.trim().is_empty() && !line.starts_with('#'))
        {
            return Err(format!("{}: empty Emoji search index", path.display()).into());
        }
    }
    if let Some(path) = levels {
        let text = std::fs::read_to_string(path)
            .map_err(|error| format!("{}: {error}", path.display()))?;
        statistics::LevelTable::parse(&text)
            .map_err(|error| format!("{}: {error}", path.display()))?;
    }
    Ok(())
}
