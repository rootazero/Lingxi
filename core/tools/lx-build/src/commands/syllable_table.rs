use std::io::{self, Write};

use crate::error::{Error, Result};
use pinyin::{BuiltinDoublePinyin, syllable::SYLLABLES};

pub fn run(scheme: &str) -> Result<()> {
    let table = BuiltinDoublePinyin::from_name(scheme)
        .ok_or_else(|| Error::Invalid(format!("unknown double pinyin scheme {scheme}")))?
        .table();
    let mut out = io::stdout().lock();
    for (id, name) in SYLLABLES.iter().enumerate() {
        let keys = table
            .encode(id as u16)
            .ok_or_else(|| Error::Invalid(format!("unencodable syllable {name}")))?;
        writeln!(
            out,
            "{name}\t{}{}",
            char::from(keys[0]),
            char::from(keys[1])
        )
        .map_err(|e| Error::Invalid(format!("cannot write syllable table: {e}")))?;
    }
    Ok(())
}
