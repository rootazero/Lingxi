use std::io::{self, Write};

use crate::error::{Error, Result};
use lingxi_pinyin::{shuangpin::xiaohe::XIAOHE, syllable::SYLLABLES};

pub fn run() -> Result<()> {
    let mut out = io::stdout().lock();
    for (id, name) in SYLLABLES.iter().enumerate() {
        let keys = XIAOHE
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
