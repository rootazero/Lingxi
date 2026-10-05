//! `import-seed`：pinyin-data + phrase-pinyin-data → vocab-seed.tsv。
use std::path::Path;

use crate::error::Result;
use crate::seed::build_seed;
use crate::vocab::write_vocab;

pub fn run(
    tghz: &Path,
    primary: &Path,
    phrases: &Path,
    out: &Path,
    primary_prior: f32,
) -> Result<()> {
    let (entries, stats) = build_seed(tghz, primary, phrases, primary_prior)?;
    write_vocab(out, &entries)?;
    println!(
        "wrote {} entries to {}\nchars: {} ({} readings), phrases: {} ({} readings), unmappable: {}, mismatch: {}, too_long: {}, reserved_text: {}",
        entries.len(),
        out.display(),
        stats.chars,
        stats.char_readings,
        stats.phrases,
        stats.phrase_readings,
        stats.unmappable,
        stats.mismatch,
        stats.too_long,
        stats.reserved_text
    );
    Ok(())
}
