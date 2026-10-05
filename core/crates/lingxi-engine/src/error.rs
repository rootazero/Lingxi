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
    #[error("unknown tunable `{name}`; valid names: {valid}")]
    UnknownTunable { name: String, valid: &'static str },
    #[error("bad value `{value}` for tunable `{name}`")]
    BadTunable { name: String, value: String },
    /// `Engine::persist` 的落盘失败；内存表照旧、脏标记保留（spec §8.3、§10）。
    #[error(transparent)]
    Learning(#[from] crate::learner::LearnError),
}
