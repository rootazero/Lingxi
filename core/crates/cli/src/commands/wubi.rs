use std::io::{BufRead, BufReader, Write};
use std::path::Path;

use dict::wubi::{Wubi86Row, Wubi86Table};

use super::CommandResult;

pub fn build(input: &Path, output: &Path, build_id: u64) -> CommandResult {
    let mut rows = Vec::new();
    for (index, line) in BufReader::new(std::fs::File::open(input)?)
        .lines()
        .enumerate()
    {
        let line = line?;
        let mut fields = line.split('\t');
        let (Some(text), Some(code), Some(weight), None) =
            (fields.next(), fields.next(), fields.next(), fields.next())
        else {
            return Err(format!("line {}: expected text<TAB>code<TAB>weight", index + 1).into());
        };
        let weight = if !weight.is_empty() && weight.bytes().all(|b| b.is_ascii_digit()) {
            weight.parse::<u32>().ok()
        } else {
            None
        }
        .ok_or_else(|| format!("line {}: expected an unsigned 32-bit weight", index + 1))?;
        rows.push(Wubi86Row {
            code: code.into(),
            text: text.into(),
            weight,
        });
    }
    let bytes = Wubi86Table::encode(&rows, build_id)?;
    let parent = output
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut staged = tempfile::NamedTempFile::new_in(parent)?;
    staged.write_all(&bytes)?;
    Wubi86Table::open(staged.path())?;
    staged.persist(output)?;
    Ok(())
}
