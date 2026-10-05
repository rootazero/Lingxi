//! 语音引擎模块。

pub(crate) mod frame;
pub(crate) mod normalize;
pub(crate) mod transcript;
pub(crate) mod types;

// Public re-exports
pub use frame::{FinalOrigin, FinalText, SessionSummary, VoiceEffect, VoiceFrame, VoiceStats};
// TRANSITIONAL: Session (Task 6) will construct Transcript; remove allow + line when integrated.
#[allow(unused_imports)]
pub(crate) use transcript::Transcript;
pub use normalize::normalize_final;
pub use types::{
    DropReason, FailureCode, VoiceInput, VoiceFailure, VoicePayload, VoiceRejection,
    VoiceResource, VoiceStage, VoiceState, VoiceOutcome,
};
