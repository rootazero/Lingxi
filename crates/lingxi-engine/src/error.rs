#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
