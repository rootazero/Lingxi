#![forbid(unsafe_code)]

pub mod levels;
mod types;

pub use levels::{LevelTable, StatisticsError, VocabularyLevel};
pub use types::*;
