#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("unknown syllable `{0}`")]
    InvalidSyllable(String),
    #[error("line {line}: {msg}")]
    Parse { line: usize, msg: String },
    #[error(
        "entry `{0}` is invalid: empty text, text over 255 bytes, 0 / over 8 syllables, or logp is NaN"
    )]
    InvalidEntry(String),
    #[error("dictionary has no entries")]
    Empty,
    #[error("syllable table mismatch: file has {file:#x}, engine has {engine:#x}")]
    SyllableTableMismatch { file: u64, engine: u64 },
    #[error("expected a Kind::Base (词库) container, found kind {0}")]
    WrongKind(u16),
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
}
