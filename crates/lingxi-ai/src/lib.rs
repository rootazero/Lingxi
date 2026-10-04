//! AI 编排运行时公共领域类型。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod continuation;
pub mod error;
pub mod privacy;
pub mod provider;
mod route;
pub mod scheduler;
pub mod session;
pub mod transaction;
pub mod types;

pub use continuation::Continuation;
pub use error::AiError;
pub use privacy::{PrivacyPolicy, RejectReason, RouteDecision};
pub use provider::{LanguageModelProvider, MockProvider, ProviderCapabilities, SpeechProvider};
pub use scheduler::{AiRuntime, Scheduler, SchedulerConfig, SchedulerEffect};
pub use session::{SessionOutput, SessionState};
pub use transaction::{
    AppliedEdit, Cursor, EditTransaction, PendingTransaction, TargetSnapshot, TransactionId,
};
pub use types::{
    Generation, Intent, PrivacyContext, ProviderKind, ProviderRequest, ProviderResult, RequestId,
    Sequence, SessionId, Source, Track, VoiceEvent, VoicePhase,
};
