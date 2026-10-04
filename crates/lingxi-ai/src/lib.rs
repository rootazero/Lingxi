//! AI 编排运行时公共领域类型。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod error;
mod route;
pub mod scheduler;
pub mod session;
pub mod types;

pub use error::AiError;
pub use scheduler::{Scheduler, SchedulerConfig, SchedulerEffect};
pub use session::{SessionOutput, SessionState};
pub use types::{
    Generation, Intent, PrivacyContext, ProviderKind, ProviderRequest, ProviderResult, RequestId,
    Sequence, SessionId, Source, Track, VoiceEvent, VoicePhase,
};
