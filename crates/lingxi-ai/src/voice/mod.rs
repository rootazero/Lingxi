//! 语音引擎模块。

pub(crate) mod frame;
pub(crate) mod normalize;
pub(crate) mod types;

// Public re-exports
pub use frame::{FinalOrigin, FinalText, SessionSummary, VoiceEffect, VoiceFrame, VoiceOutcome, VoiceStats};
pub use normalize::normalize_final;
pub use types::{
    DropReason, FailureCode, VoiceInput, VoiceFailure, VoicePayload, VoiceRejection,
    VoiceResource, VoiceStage, VoiceState,
};
