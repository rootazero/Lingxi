//! lingxi-ai 的结构化错误。

use thiserror::Error;

/// AI 编排层公共错误。
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum AiError {
    /// 某个语音阶段必须携带文本，但事件没有提供。
    #[error("voice phase {phase} requires text")]
    VoiceEventMissingText { phase: &'static str },
    /// 语音失败阶段必须携带结构化错误码。
    #[error("voice failed phase requires a structured code")]
    VoiceEventMissingCode,
    /// Provider 返回失败。
    #[error("provider {provider} failed: {code}")]
    ProviderFailed {
        provider: &'static str,
        code: String,
    },
}

impl AiError {
    /// 稳定的机器可读错误码。
    #[must_use]
    pub fn code(&self) -> &str {
        match self {
            Self::VoiceEventMissingText { .. } => "voice_event_missing_text",
            Self::VoiceEventMissingCode => "voice_event_missing_code",
            Self::ProviderFailed { code, .. } => code.as_str(),
        }
    }
}
