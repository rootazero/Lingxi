//! 语音输入层的核心类型（不含帧）。

use crate::constants::MAX_FAILURE_CODE_BYTES;
use crate::types::{Generation, Sequence, SessionId};

/// 宿主注入到语音引擎的原始输入。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceInput {
    pub session_id: SessionId,
    pub sequence: Sequence,
    pub now_ms: u64,
    pub payload: VoicePayload,
}

impl VoiceInput {
    #[must_use]
    pub const fn new(
        session_id: SessionId,
        sequence: Sequence,
        now_ms: u64,
        payload: VoicePayload,
    ) -> Self {
        Self {
            session_id,
            sequence,
            now_ms,
            payload,
        }
    }
}

/// 语音会话阶段中宿主的指令或事件。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoicePayload {
    Start,
    Ready,
    AudioProgress { frames: u32, dropped_frames: u32 },
    Hypothesis(String),
    Committed(String),
    Finish,
    FinishLocalModel,
    FinishCloud,
    Final(String),
    Refine { text: String, locale: String },
    Cancel,
    Fail(VoiceFailure),
    TimerFired { generation: Generation },
    Dispose,
}

/// 语音会话的调度层状态机状态。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoiceState {
    Idle,
    Preparing,
    Capturing,
    Finalizing,
    Completed,
    Cancelled,
    Failed(VoiceFailure),
}

impl VoiceState {
    /// 状态机是否处于可接受新事件的活跃阶段。
    #[inline]
    #[must_use]
    pub const fn is_active(&self) -> bool {
        matches!(self, Self::Preparing | Self::Capturing | Self::Finalizing)
    }

    /// 状态机是否已达到终态，不会再推进。
    #[inline]
    #[must_use]
    pub const fn is_terminal(&self) -> bool {
        matches!(self, Self::Completed | Self::Cancelled | Self::Failed(_))
    }
}

/// 语音引擎失败的元数据。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceFailure {
    pub stage: VoiceStage,
    pub code: FailureCode,
    pub recoverable: bool,
}

impl VoiceFailure {
    #[must_use]
    pub const fn new(stage: VoiceStage, code: FailureCode, recoverable: bool) -> Self {
        Self {
            stage,
            code,
            recoverable,
        }
    }
}

/// 失败发生所属的阶段。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceStage {
    Session,
    Capture,
    Vad,
    ModelPreparation,
    Recognition,
    Backpressure,
    Provider,
    Refinement,
    Privacy,
    Host,
}

/// 引擎主动丢弃事件的原因。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DropReason {
    DuplicateSequence,
    StaleSession,
    StaleGeneration,
    StaleResult,
    AfterTerminal,
    HypothesisDiverged,
    TimerEarlyOrStale,
}

/// 引擎拒绝处理请求的原因。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceRejection {
    InvalidState,
    SessionBusy,
    CommittedRegression,
    Backpressure {
        resource: VoiceResource,
        limit: usize,
    },
    InvalidFailure,
}

/// 被背压限制的资源。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceResource {
    VoiceText,
}

/// 帧处置结果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceOutcome {
    Applied,
    Dropped(DropReason),
    Rejected(VoiceRejection),
    /// Track B/C provider returned a Failed status.
    ProviderFailed,
    /// Track B/C provider returned a TimedOut status.
    ProviderTimedOut,
}

/// 宿主传入的短字符串代码（不校验合法性）。
///
/// 内部构造器 `empty_final()` 与 `final_timeout()`（Task 7/8）保留但暂未调用，
/// 由 `#[allow(dead_code)]` 抑制警告。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FailureCode(String);

impl FailureCode {
    /// 原样保存传入字符串，不做任何校验。非法值由 `is_valid` 判定。
    #[inline]
    #[must_use]
    pub fn new(code: impl Into<String>) -> Self {
        Self(code.into())
    }

    /// 检查字节数是否在 `[1, MAX_FAILURE_CODE_BYTES]` 且仅含 `[a-z0-9_]`。
    #[inline]
    #[must_use]
    pub fn is_valid(&self) -> bool {
        let bytes = self.0.as_bytes();
        let len = bytes.len();
        if len == 0 || len > MAX_FAILURE_CODE_BYTES {
            return false;
        }
        bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_')
    }

    /// 返回内部字符串引用。
    #[inline]
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub(crate) fn empty_final() -> Self {
        Self("empty_final".to_string())
    }

    pub(crate) fn final_timeout() -> Self {
        Self("final_timeout".to_string())
    }
}

#[cfg(test)]
impl FailureCode {
    /// 仅测试用：直接构造内部字符串。
    #[allow(dead_code)]
    pub(crate) fn from_str_unchecked(s: &str) -> Self {
        Self(s.to_string())
    }
}
