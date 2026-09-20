#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
    #[error("expected a Kind::Base container, found kind {0}")]
    WrongKind(u16),
    #[error("BOFF is empty; it must hold word_count + 1 offsets")]
    EmptyOffsets,
    #[error("BOFF[{index}] = {value} is not monotone or exceeds BSUC length {len}")]
    BadOffset {
        index: usize,
        value: u32,
        len: usize,
    },
    #[error("row {row}: {msg}")]
    BadRow { row: usize, msg: String },
}
