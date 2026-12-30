//! ai 是无时钟、单线程的纯 Rust AI 编排与语音会话内核。
//!
//! 宿主通过 `AiRuntime::dispatch_at` 驱动键盘、剪贴板等 Track B/C 意图，
//! 通过唯一语音入口 `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame` 驱动
//! Start、识别中间态、Final、取消、失败与超时。`Source::Voice` 只携带宿主
//! 已识别的文本；本 crate 不采音、不解析音频、不联网、不调用模型或系统 API。
//!
//! 调度器是 crate 私有实现，宿主只消费根路径导出的配置、effect、frame、
//! provider trait 与事务类型。`WakeAt` 的 deadline 和所有 generation 由宿主
//! 注入或解释；过期 generation、session、sequence 与 provider identity 会被
//! 丢弃，云端请求先经过隐私路由和脱敏。Track A 键盘实时上屏仍由 L1 引擎负责。
//!
//! `LanguageModelProvider` 是宿主实现的模型边界；`MockProvider` 仅供测试。
//! `VoiceFrame` 保留生命周期状态、预览、最终文本、effect、结果与统计摘要，
//! `EditTransaction` 只允许对本输入法记录的文本范围做一次、经过校验的写回。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod candidate;
mod constants;
mod context;
mod continuation;
mod correction;
mod error;
mod keyboard_correction;
mod keyboard_records;
pub mod l2_contract;
mod l2_overlay;
pub mod l2_promotion;
pub mod l3_contract;
pub mod l3_host_records;
mod local_context_score;
pub mod produced_span_ledger;
mod sentence_boundary;
pub use l2_contract::L2Result;
mod privacy;
// 临时诊断：设置 LINGXI_AI_PROBE=<文件路径> 后才写入，未设置时零开销。
pub mod probe;
mod provider;
mod provider_result;
mod registry;
mod route;
mod runtime;
mod scheduler;
pub mod track_bc;
mod transaction;
mod types;
mod voice;

pub use candidate::{
    CandidateItem, CandidateKind, CandidateReorder, CandidateReorderError, CandidateSnapshot,
    CandidateSnapshotError,
};
pub use constants::{
    DECISION_ACTION_NONE, DECISION_ACTION_PROMOTE, DECISION_ACTION_SUPPLEMENT,
    DECISION_CLAIM_TEXT_BYTES, EXPRESSION_COMPLETION_MIN_TYPED_SYLLABLES, L2_FOLLOW_UP_WAKE_MS,
    L2_REQUEST_CONTEXT_BYTES, L2_REQUEST_CONTEXT_SEGMENTS, L2_SHORT_SYLLABLE_LIMIT,
    LOCAL_CONTEXT_MAX_CONTEXT_SCALARS, LOCAL_CONTEXT_MAX_TEXT_SCALARS, LOCAL_CONTEXT_MIN_MARGIN,
    LOCAL_CONTEXT_MIN_TEXT_SCALARS, LOCAL_CONTEXT_PREVIEW_ITEMS, MAX_ANCHOR_BYTES,
    MAX_CANDIDATE_ITEMS, MAX_CANDIDATE_TEXT_BYTES, MAX_CONFIDENCE_BPS, MAX_CONTEXT_BYTES,
    MAX_CONTEXT_SEGMENTS, MAX_CONTINUATION_BYTES, MAX_DELETE_COUNT, MAX_FAILURE_CODE_BYTES,
    MAX_PHONETIC_BYTES, MAX_REORDER_IDS, MAX_REWRITE_BYTES, MAX_UTF16_UNITS, MAX_VOICE_EFFECTS,
    MAX_VOICE_TEXT_BYTES, TRACK_BC_BATCH_BYTES, TRACK_BC_EFFECT_BYTES, TRACK_BC_EFFECT_COUNT,
    TRACK_BC_INPUT_BYTES, TRACK_BC_OWNED_BYTES, TRACK_BC_RESULT_BYTES, VOICE_FINAL_TIMEOUT_MS,
};
pub use context::{
    BoundaryKind, BoundarySignal, ContextBuffer, ContextClearReason, ContextError, ContextRevision,
    ContextSegment, ContextWindow, TextTarget,
};
pub use continuation::Continuation;
pub use correction::{
    CorrectionError, CorrectionInput, CorrectionOrigin, CorrectionSuggestion, SuggestionId,
};
pub use error::AiError;
pub use keyboard_correction::{
    DisplayCandidate, DisplayOrderV2, DisplaySource, DisplayTarget, KeyboardCorrectionProposal,
    KeyboardEditV2, KeyboardWitness, L2ConfigV2, L2ProviderMode, ModelIdentity,
    RankWithCorrections, SelectionRecordV2, V2_SCHEMA,
};
pub use keyboard_records::{
    CandidateChangedV2, ContinuationRequestV2, DisplayFinalizeV2, DisplayPreviewCandidateV2,
    DisplayPreviewReadyV2, DisplayPreviewV2, OrderInstallV2, RankInstalledV2, RankPreparedV2,
    RankRequestV2, RequestConfigV2, TrackBEffectV2, TrackBEventV2,
};
pub use l2_overlay::{
    L2Overlay, L2OverlayAnchor, L2OverlayAssociation, L2OverlayCandidate, L2OverlayConfig,
    L2OverlayError, L2OverlayHighlight, L2OverlayWindow,
};
pub use l2_promotion::{
    AiDecision, AiDecisionAction, DISAMBIGUATION_RULES, DecisionClaim, DisambiguationRule,
    L2Resolution, LocalClueContext, PromotionBudget, PromotionClue, PromotionGateInput,
    PromotionGrant, PromotionOutcome, PromotionRejection, PromotionRiskProfile, RiskDimension,
    RiskSignal, evaluate as evaluate_promotion, promoted_first_order,
};
pub use local_context_score::{LocalContextScore, local_context_model_input, local_context_winner};
pub use privacy::{PrivacyPolicy, RejectReason, RouteDecision, sanitize_for_cloud};
pub use provider::{LanguageModelProvider, MockProvider, OperationKind, ProviderCapabilities};

pub use runtime::AiRuntime;
pub use runtime::deliver::{
    CandidateDeliveryOutcome, CorrectionDeliveryOutcome, Delivery, DeliveryOutcome,
};
pub use scheduler::{L3AutoEffect, L3AutoProviderMode, SchedulerConfig, SchedulerEffect};
pub use track_bc::{
    ApplyDecision, ApplyPermit, BusyRecord, CPreviewTarget, CancelKind, CancelRecord, Candidate,
    CandidateChanged, CandidateChangedRecord, CandidateOrder, CloudPolicy, CommitKind,
    CommitOutcome, CommitProof, ContextRecord, ContinuationApply, ContinuationProviderRequest,
    ContinuationRecord, EmptyPayload, FullSnapshot, FullSpanAnchor, InstallReceipt,
    KeyMutationKind, NavKind, OrderIntent, ProofSource, PublicationMode, RankProviderRequest,
    Reason, RewriteApplyMode, RewritePreviewResult, RewriteSend, StaleRecord, TimerKind,
    TrackBCBudget, TrackBCEffect, TrackBCEffectPayload, TrackBCError, TrackBCErrorCode,
    TrackBCEvent, TrackBCEventPayload, TrackBCIdentity, TrackBCKind, TrackBCPhysicalStatus,
    TrackBCProviderOutput, TrackBCProviderResult, TrackCandidate, UnavailableRecord, Utf16Span,
};
pub use track_bc::{ContextSegment as TrackBCContextSegment, DropReason as TrackBCDropReason};
pub use transaction::{
    AppliedEdit, Cursor, EditTransaction, PendingTransaction, TargetSnapshot, TransactionId,
};
pub use types::{
    CandidateDigest, CandidateId, CandidateRankingInput, CompositionRevision, Confidence,
    ConfidenceError, Generation, Intent, IntentKind, L2Privacy, L2RankingInput, PrivacyContext,
    ProviderOperation, ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus,
    ProviderUsage, RequestId, RequestPrivacy, Sequence, SessionId, Source, TextDigest, Track,
};

// voice module — public types
pub use voice::normalize_final;
pub use voice::{
    DropReason, FailureCode, FinalOrigin, FinalText, SessionSummary, VoiceEffect, VoiceFailure,
    VoiceFrame, VoiceInput, VoiceOutcome, VoicePayload, VoiceRejection, VoiceResource, VoiceStage,
    VoiceState, VoiceStats,
};

mod translation;
pub use translation::*;
