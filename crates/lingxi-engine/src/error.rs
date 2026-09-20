#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error(transparent)]
    Lm(#[from] lingxi_lm::Error),
    #[error("language model has {lm} words but dictionary has {dict}")]
    LmWordCount { lm: usize, dict: usize },
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
