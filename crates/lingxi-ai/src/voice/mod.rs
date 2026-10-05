//! 语音引擎模块。

pub(crate) mod frame;
pub(crate) mod normalize;
pub(crate) mod session;
pub(crate) mod transcript;
pub(crate) mod types;

// Public re-exports
pub use frame::{FinalOrigin, FinalText, SessionSummary, VoiceEffect, VoiceFrame, VoiceStats};
pub use normalize::normalize_final;
pub(crate) use transcript::Transcript;
pub use types::{
    DropReason, FailureCode, VoiceFailure, VoiceInput, VoiceOutcome, VoicePayload, VoiceRejection,
    VoiceResource, VoiceStage, VoiceState,
};
