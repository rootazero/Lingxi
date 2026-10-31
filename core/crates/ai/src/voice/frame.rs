//! 语音引擎输出的帧结构。

use crate::types::{Generation, ProviderRequest, RequestId, SessionId};
use crate::voice::types::{VoiceOutcome, VoiceState};

/// 语音引擎每轮向宿主推送的完整状态帧。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceFrame {
    /// 所属会话 ID；首次推送时为 `None`。
    pub session_id: Option<SessionId>,
    /// 推送时的逻辑 generation。
    pub generation: Generation,
    /// 当前调度层状态。
    pub state: VoiceState,
    /// 非 final 预览文本；仅在 preview 内容改变时为 `Some`。
    pub preview: Option<String>,
    /// 最终确认文本（存在时）。
    pub final_text: Option<FinalText>,
    /// 精炼前经归一化的原始 final 文本（存在时）。
    pub raw_text: Option<String>,
    /// 本帧携带的副作用指令；长度 ≤ `MAX_VOICE_EFFECTS`。
    pub effects: Vec<VoiceEffect>,
    /// 引擎对当前输入事件的处置结果。
    pub outcome: VoiceOutcome,
    /// 会话统计摘要；仅在终态帧有内容。
    pub summary: Option<SessionSummary>,
}

impl VoiceFrame {
    /// A completed raw session remains open while a refinement provider request is pending.
    #[must_use]
    pub fn is_terminal(&self) -> bool {
        self.state.is_terminal()
            && !self
                .effects
                .iter()
                .any(|effect| matches!(effect, VoiceEffect::ProviderRequest(_)))
    }
}

/// 帧携带的副作用指令。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoiceEffect {
    /// 宿主导入的计时器到期回调。
    WakeAt {
        generation: Generation,
        deadline_ms: u64,
    },
    /// 引擎请求宿主向 Provider 发起请求。
    ProviderRequest(Box<ProviderRequest>),
    /// 引擎请求宿主取消进行中的请求。
    CancelRequest {
        request_id: RequestId,
        generation: Generation,
    },
}

/// 最终确认文本及其来源标记。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FinalText {
    pub text: String,
    pub origin: FinalOrigin,
}

/// final 文本的来源。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FinalOrigin {
    /// 直接来自语音识别的 final 结果。
    Recognized,
    /// 引擎无 preview 时回退取用的 final。
    PreviewFallback,
    /// 经过 L3 精炼后的文本。
    Refined,
    /// 精炼失败后的 final 回退。
    RefineFallback,
}

/// 会话级统计摘要。`Copy`、`PartialEq`、`Eq`（不含堆内存字段）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SessionSummary {
    /// 首个 preview 出现的注入时间。
    pub first_preview_ms: Option<u64>,
    /// Finish 指令到 final 文本可用的时间差（毫秒）。
    pub finish_to_final_ms: Option<u64>,
    /// 会话总时长（毫秒）。
    pub duration_ms: u64,
    /// 最终文本的来源。
    pub final_origin: Option<FinalOrigin>,
}

/// 引擎运行统计计数器，全部 `u64`。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct VoiceStats {
    pub sessions_started: u64,
    pub sessions_completed: u64,
    pub sessions_cancelled: u64,
    pub sessions_failed: u64,
    pub hypotheses_applied: u64,
    pub hypotheses_diverged: u64,
    pub duplicates_dropped: u64,
    pub stale_dropped: u64,
    pub backpressure_rejections: u64,
    pub provider_requests: u64,
    pub provider_cancels: u64,
    pub provider_failures: u64,
    pub provider_timeouts: u64,
    pub privacy_blocked: u64,
    pub finals_recognized: u64,
    pub finals_preview_fallback: u64,
    pub finals_refined: u64,
    pub refine_fallbacks: u64,
    pub audio_frames: u64,
    pub audio_frames_dropped: u64,
    pub peak_active_requests: u64,
}
