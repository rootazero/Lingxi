//! 学习层（spec §8，2026-09-24 修订（分期 4））：用户词、热度、个人 n-gram 的内存表，TSV 加载与
//! 原子落盘；`FileLearner` 实现引擎的 `Learner`。文件 I/O 只在 `FileLearner::open` 与 `persist`。
//! 不读时钟、不起线程：时间是逻辑 tick（每次正向上屏加一）。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod calendar;
pub mod config;
pub mod constants;
pub mod counts;
pub mod expressions;
pub mod intern;
pub mod learner;
pub mod ngram;
pub mod preferences;
pub mod tables;
pub mod tsv;
pub mod words;
mod wubi;

#[cfg(any(test, feature = "testkit"))]
pub mod testkit;

pub use config::LearnerConfig;
pub use learner::FileLearner;
pub use tables::TableSizes;
pub use tsv::read::{LoadBlock, LoadBlockReason, LoadReport};
