//! `import-tsv`：计划 1 的三列 TSV → vocab.tsv。先验按同文本权重占比。
use std::path::Path;

use lingxi_dict::tsv::parse_tsv;

use crate::error::{Result, read_to_string};
use crate::vocab::{VocabEntry, assign_priors, write_vocab};

pub fn run(input: &Path, out: &Path) -> Result<()> {
    let src = read_to_string(input)?;
    let mut entries: Vec<VocabEntry> = parse_tsv(&src)?
        .into_iter()
        .map(|e| VocabEntry {
            text: e.text,
            syllables: e.syllables,
            weight: e.weight,
            prior: 1.0,
            flags: 0,
        })
        .collect();
    assign_priors(&mut entries);
    write_vocab(out, &entries)?;
    println!("wrote {} entries to {}", entries.len(), out.display());
    Ok(())
}
