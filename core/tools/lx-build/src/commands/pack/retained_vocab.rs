use std::collections::{HashMap, HashSet};
use std::fs::Metadata;
use std::path::{Path, PathBuf};

use crate::error::{Error, Result, io_error};
use crate::score::Scored;
use crate::vocab::{VocabRow, read_vocab_rows, write_vocab_rows_atomic};

pub(super) fn write(input: &Path, output: &Path, scored: &Scored) -> Result<()> {
    reject_alias(output, &[input])?;
    let rows = read_vocab_rows(input)?;
    let selected: HashSet<(String, Vec<u16>)> = scored
        .entries
        .iter()
        .map(|entry| (entry.text.clone(), entry.syllables.clone()))
        .collect();
    let mut retained: Vec<VocabRow> = rows
        .iter()
        .filter(|row| selected.contains(&(row.entry.text.clone(), row.entry.syllables.clone())))
        .cloned()
        .collect();
    if retained.len() != selected.len() {
        return Err(Error::Invalid(format!(
            "retained vocabulary selection does not match source slots: selected {}, found {}",
            selected.len(),
            retained.len()
        )));
    }
    normalize_partial_readings(&rows, &mut retained)?;
    retained.sort_by(|left, right| {
        left.entry
            .text
            .cmp(&right.entry.text)
            .then(left.entry.syllables.cmp(&right.entry.syllables))
    });
    write_vocab_rows_atomic(output, &retained.iter().collect::<Vec<_>>())
}

fn normalize_partial_readings(source: &[VocabRow], retained: &mut [VocabRow]) -> Result<()> {
    let mut original_counts = HashMap::<&str, usize>::new();
    for row in source {
        *original_counts.entry(&row.entry.text).or_default() += 1;
    }
    let mut selected = HashMap::<String, (usize, f64)>::new();
    for row in retained.iter() {
        let group = selected.entry(row.entry.text.clone()).or_default();
        group.0 += 1;
        group.1 += f64::from(row.entry.prior);
    }
    for row in retained {
        let (count, sum) = selected[&row.entry.text];
        if original_counts.get(row.entry.text.as_str()) == Some(&count) {
            continue;
        }
        if sum <= 0.0 {
            return Err(Error::Invalid(format!(
                "no positive retained reading prior for {}",
                row.entry.text
            )));
        }
        row.entry.prior = (f64::from(row.entry.prior) / sum) as f32;
        row.line = row
            .line
            .split('\t')
            .enumerate()
            .map(|(index, field)| {
                if index == 3 {
                    format!("{:.9}", row.entry.prior)
                } else {
                    field.to_string()
                }
            })
            .collect::<Vec<_>>()
            .join("\t");
    }
    Ok(())
}

pub(super) fn reject_alias(output: &Path, inputs: &[&Path]) -> Result<()> {
    reject_unsafe_destination(output)?;
    let output = comparable_path(output)?;
    for input in inputs {
        let input_path = comparable_path(input)?;
        if output == input_path || same_existing_file(&output, &input_path)? {
            return Err(Error::Invalid(format!(
                "retained vocabulary output must differ from `{}`",
                input.display()
            )));
        }
    }
    Ok(())
}

fn reject_unsafe_destination(output: &Path) -> Result<()> {
    let metadata = match std::fs::symlink_metadata(output) {
        Ok(metadata) => metadata,
        Err(source) if source.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(source) => return Err(io_error(output, source)),
    };
    if metadata.file_type().is_symlink() {
        return Err(Error::Invalid(format!(
            "retained vocabulary output must not be a symbolic link: `{}`",
            output.display()
        )));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.nlink() > 1 {
            return Err(Error::Invalid(format!(
                "retained vocabulary output must not be a hard link: `{}`",
                output.display()
            )));
        }
    }
    Ok(())
}

fn same_existing_file(left: &Path, right: &Path) -> Result<bool> {
    if !left.exists() || !right.exists() {
        return Ok(false);
    }
    let left_metadata = std::fs::metadata(left).map_err(|source| io_error(left, source))?;
    let right_metadata = std::fs::metadata(right).map_err(|source| io_error(right, source))?;
    Ok(same_file_metadata(&left_metadata, &right_metadata))
}

fn same_file_metadata(left: &Metadata, right: &Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        left.dev() == right.dev() && left.ino() == right.ino()
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        return left.volume_serial_number() == right.volume_serial_number()
            && left.file_index() == right.file_index();
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = (left, right);
        false
    }
}

fn comparable_path(path: &Path) -> Result<PathBuf> {
    if path.exists() {
        return std::fs::canonicalize(path).map_err(|source| io_error(path, source));
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map_err(|source| io_error(Path::new("."), source))?
            .join(path)
    };
    let mut normalized = PathBuf::new();
    for component in absolute.components() {
        match component {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                normalized.pop();
            }
            _ => normalized.push(component.as_os_str()),
        }
        if normalized.exists() {
            normalized = std::fs::canonicalize(&normalized)
                .map_err(|source| io_error(&normalized, source))?;
        }
    }
    Ok(normalized)
}
