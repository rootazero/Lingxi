//! 引擎门面：按键 → Frame。平台无关；整句转换、上屏与联想在此 crate，学习在 lingxi-learning（分期 4）。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod base;
pub mod candidates;
pub mod composition;
pub mod config;
pub mod constants;
pub mod dag;
pub mod engine;
pub mod error;
pub mod explain;
pub mod lattice;
pub mod preedit;
pub mod scorer;
pub mod types;

#[cfg(any(test, feature = "testkit"))]
pub mod testkit;

pub use base::Base;
pub use config::EngineConfig;
pub use engine::Engine;
pub use error::Error;
pub use explain::{ArcTrace, Explain};
pub use lingxi_pinyin::{FUZZY_RULES, FuzzyRule, InputScheme};
pub use types::{Candidate, CandidateKind, Frame, KeyEvent, PreeditKind, PreeditSegment, TextRef};
