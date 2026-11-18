#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Dict(#[from] dict::Error),
    #[error(transparent)]
    Catalog(#[from] dict::CatalogError),
    #[error(transparent)]
    Lm(#[from] lm::Error),
    #[error("language model has {lm} words but dictionary has {dict}")]
    LmWordCount { lm: usize, dict: usize },
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("unknown tunable `{name}`; valid names: {valid}")]
    UnknownTunable { name: String, valid: &'static str },
    #[error("bad value `{value}` for tunable `{name}`")]
    BadTunable { name: String, value: String },
    #[error("invalid lexicon snapshot: {0}")]
    InvalidSnapshot(&'static str),
    #[error("could not load selected {0} sidecar")]
    InvalidSidecar(&'static str),
    /// `Engine::persist` 的落盘失败；内存表照旧、脏标记保留（spec §8.3、§10）。
    #[error(transparent)]
    Learning(#[from] crate::learner::LearnError),
}

impl Error {
    /// Whether the failure came from filesystem I/O at the Engine/catalog boundary.
    pub fn is_io(&self) -> bool {
        matches!(
            self,
            Self::Io(_) | Self::Catalog(dict::CatalogError::Io { .. })
        )
    }
}
