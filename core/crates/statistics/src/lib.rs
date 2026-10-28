#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod levels;
mod storage;
mod types;
pub use levels::{LevelTable, StatisticsError, VocabularyLevel};
pub use types::*;
