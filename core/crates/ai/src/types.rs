//! ai 的公共领域类型。

use crate::FailureCode;
use crate::candidate::{CandidateReorder, CandidateSnapshot};
use crate::constants::MAX_CONFIDENCE_BPS;
use crate::constants::{MAX_CONTEXT_BYTES, MAX_CONTEXT_SEGMENTS};
use crate::context::{ContextBuffer, ContextWindow};
use crate::continuation::Continuation;
use crate::correction::{CorrectionInput, CorrectionSuggestion};
use crate::l2_contract::{L2ProviderRequest, L2RequestStamp};
use crate::voice::FinalText;
use thiserror::Error;

macro_rules! id_type {
    ($name:ident) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(u64);

        impl $name {
            #[must_use]
            pub const fn new(value: u64) -> Self {
                Self(value)
            }

            #[must_use]
            pub const fn get(self) -> u64 {
                self.0
            }
        }
    };
}

id_type!(Generation);
id_type!(SessionId);
id_type!(Sequence);
id_type!(RequestId);
id_type!(CandidateId);
id_type!(CandidateDigest);
id_type!(TextDigest);
id_type!(CompositionRevision);

impl From<u64> for SessionId {
    fn from(value: u64) -> Self {
        Self::new(value)
    }
}

impl From<u64> for Sequence {
    fn from(value: u64) -> Self {
        Self::new(value)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Source {
    Keyboard,
    Voice,
    Clipboard,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Intent {
    TextEntry { source: Source, text: String },
    Rewrite { source: Source, text: String },
    Action { source: Source, command: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Track {
    B,
    C,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IntentKind {
    TextEntry,
    Rewrite,
    Action,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RequestPrivacy {
    LocalOnly,
    CloudAllowed,
}

/// Provider 终态；成功内容统一放在 `ProviderOutput`，状态本身不携带用户文本。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderStatus {
    Succeeded,
    Failed(FailureCode),
    TimedOut,
}

/// Track B 候选重排的结构化输入：只携带快照，不携带伪造的 `Intent`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateRankingInput {
    snapshot: CandidateSnapshot,
    context: ContextWindow,
    privacy: RequestPrivacy,
}

impl CandidateRankingInput {
    #[must_use]
    pub const fn new(
        snapshot: CandidateSnapshot,
        context: ContextWindow,
        privacy: RequestPrivacy,
    ) -> Self {
        Self {
            snapshot,
            context,
            privacy,
        }
    }

    #[must_use]
    pub const fn snapshot(&self) -> &CandidateSnapshot {
        &self.snapshot
    }

    #[must_use]
    pub const fn context(&self) -> &ContextWindow {
        &self.context
    }

    #[must_use]
    pub const fn privacy(&self) -> RequestPrivacy {
        self.privacy
    }
}

/// Provider 需要执行的结构化操作。
///
/// `Text` 保留现有语音/键盘文本语义；`CandidateRanking` 只承载候选快照，
/// 不把候选重排伪装成文本 `Intent`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderOperation {
    Text { intent: IntentKind, input: String },
    CandidateRanking(CandidateRankingInput),
    Correction(CorrectionInput),
}

/// Provider 成功时返回的结构化内容。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderOutput {
    Text(String),
    CandidateReorder(CandidateReorder),
    Suggestion(CorrectionSuggestion),
    Continuation(Continuation),
    FinalText(FinalText),
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ProviderUsage {
    pub input_units: u32,
    pub output_units: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
    source: Source,
    privacy: RequestPrivacy,
    operation: ProviderOperation,
    context: ContextWindow,
    locale: Option<String>,
}

impl ProviderRequest {
    #[must_use]
    pub(crate) const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        source: Source,
        privacy: RequestPrivacy,
        operation: ProviderOperation,
        context: ContextWindow,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            source,
            privacy,
            operation,
            context,
            locale: None,
        }
    }

    /// Constructs a voice refinement text request carrying its canonical BCP-47 locale.
    #[must_use]
    pub fn text_with_locale(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        source: Source,
        intent: IntentKind,
        input: String,
        privacy: RequestPrivacy,
        locale: String,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            source,
            privacy,
            operation: ProviderOperation::Text { intent, input },
            context: ContextBuffer::new(SessionId::new(0)).snapshot(),
            locale: Some(locale),
        }
    }

    /// 旧文本/意图路径的便捷构造器：`operation` 为 `Text`，`context` 为空窗口。
    ///
    /// 空窗口由空 `ContextBuffer` 快照得到，不伪造任何上下文内容。
    #[must_use]
    pub fn text(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        source: Source,
        intent: IntentKind,
        input: String,
        privacy: RequestPrivacy,
    ) -> Self {
        Self::new(
            request_id,
            generation,
            track,
            source,
            privacy,
            ProviderOperation::Text { intent, input },
            ContextBuffer::new(SessionId::new(0)).snapshot(),
        )
    }

    #[must_use]
    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn track(&self) -> Track {
        self.track
    }

    #[must_use]
    pub const fn source(&self) -> Source {
        self.source
    }

    #[must_use]
    pub const fn operation(&self) -> &ProviderOperation {
        &self.operation
    }

    #[must_use]
    pub const fn context(&self) -> &ContextWindow {
        &self.context
    }

    /// 仅文本操作携带 `IntentKind`；候选重排等操作返回 `None`。
    #[must_use]
    pub const fn intent(&self) -> Option<IntentKind> {
        match &self.operation {
            ProviderOperation::Text { intent, .. } => Some(*intent),
            ProviderOperation::CandidateRanking(_) | ProviderOperation::Correction(_) => None,
        }
    }

    /// 仅文本操作携带输入文本；候选重排等操作返回 `None`。
    #[must_use]
    pub fn input(&self) -> Option<&str> {
        match &self.operation {
            ProviderOperation::Text { input, .. } => Some(input.as_str()),
            ProviderOperation::CandidateRanking(_) | ProviderOperation::Correction(_) => None,
        }
    }

    #[must_use]
    pub const fn privacy(&self) -> RequestPrivacy {
        self.privacy
    }

    #[must_use]
    pub fn locale(&self) -> Option<&str> {
        self.locale.as_deref()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderResult {
    request_id: RequestId,
    generation: Generation,
    track: Track,
    status: ProviderStatus,
    output: Option<ProviderOutput>,
    usage: ProviderUsage,
}

impl ProviderResult {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        status: ProviderStatus,
        output: Option<ProviderOutput>,
        usage: ProviderUsage,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            status,
            output,
            usage,
        }
    }

    #[must_use]
    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }

    #[must_use]
    pub const fn track(&self) -> Track {
        self.track
    }

    #[must_use]
    pub const fn status(&self) -> &ProviderStatus {
        &self.status
    }

    #[must_use]
    pub const fn usage(&self) -> ProviderUsage {
        self.usage
    }

    #[must_use]
    pub const fn output(&self) -> Option<&ProviderOutput> {
        self.output.as_ref()
    }

    #[must_use]
    pub fn into_output(self) -> Option<ProviderOutput> {
        self.output
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PrivacyContext {
    pub allow_cloud: bool,
    pub secure_input: bool,
    pub full_access: bool,
}

impl PrivacyContext {
    #[must_use]
    pub const fn local_only() -> Self {
        Self {
            allow_cloud: false,
            secure_input: false,
            full_access: false,
        }
    }
}

/// 0–10000 basis points 的置信度；`10000` 表示 1.0。
///
/// Provider 只能给出可信度区间内的值；超出范围在构造时即被拒绝，
/// 不需要在渲染路径重复校验。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Confidence(u16);

impl Confidence {
    /// 最大合法 basis points（1.0）。
    pub const MAX_BPS: u16 = MAX_CONFIDENCE_BPS;

    /// 构造置信度；超过 `MAX_BPS` 返回 `ConfidenceError`。
    pub const fn new(bps: u16) -> Result<Self, ConfidenceError> {
        if bps > MAX_CONFIDENCE_BPS {
            return Err(ConfidenceError { value: bps });
        }
        Ok(Self(bps))
    }

    #[must_use]
    pub const fn get(self) -> u16 {
        self.0
    }
}

/// `Confidence` 越界错误。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
#[error("confidence {value} basis points exceeds the maximum of 10000")]
pub struct ConfidenceError {
    /// 被拒绝的原始 basis points。
    pub value: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct TrackBCIdentity {
    pub session_id: u64,
    pub generation: u64,
    pub request_id: u64,
    pub cohort_id: u64,
    pub client_token: u64,
    pub activation_token: u64,
    pub input_epoch: u64,
    pub composition_revision: u64,
    pub context_revision: u64,
    pub candidate_revision: u64,
    pub publication_revision: u64,
    pub anchor_revision: u64,
    pub frame_generation: u64,
    pub transaction_id: u64,
    pub apply_nonce: u64,
}
impl TrackBCIdentity {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.session_id == 0
            || self.client_token == 0
            || self.activation_token == 0
            || self.generation == 0
            || self.input_epoch == 0
        {
            Err(TrackBCError::Identity)
        } else {
            Ok(())
        }
    }

    pub fn validate_request(&self, kind: TrackBCKind) -> Result<(), TrackBCError> {
        self.validate()?;
        if self.request_id == 0 {
            return Err(TrackBCError::Identity);
        }
        match kind {
            TrackBCKind::Rank | TrackBCKind::Continuation => {
                if self.cohort_id == 0
                    || self.transaction_id != 0
                    || self.apply_nonce != 0
                    || self.composition_revision == 0
                    || self.candidate_revision == 0
                    || self.publication_revision == 0
                    || self.frame_generation == 0
                    || (kind == TrackBCKind::Continuation && self.anchor_revision == 0)
                {
                    return Err(TrackBCError::Identity);
                }
            }
            TrackBCKind::Rewrite => {
                if self.transaction_id == 0 || self.cohort_id != 0 || self.apply_nonce != 0 {
                    return Err(TrackBCError::Identity);
                }
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContextSegment {
    pub segment_id: u64,
    pub text: String,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContextRecord {
    pub segments: Vec<ContextSegment>,
}
impl ContextRecord {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        let bytes = self
            .segments
            .iter()
            .try_fold(0usize, |sum, segment| sum.checked_add(segment.text.len()));
        let owned = self.segments.iter().fold(
            self.segments
                .capacity()
                .checked_mul(std::mem::size_of::<ContextSegment>()),
            |sum, segment| sum.and_then(|bytes| bytes.checked_add(segment.text.capacity())),
        );
        if self.segments.len() > MAX_CONTEXT_SEGMENTS
            || bytes.is_none_or(|bytes| bytes > MAX_CONTEXT_BYTES)
            || owned.is_none_or(|bytes| bytes > crate::constants::TRACK_BC_OWNED_BYTES)
        {
            return Err(TrackBCError::Budget);
        }
        for (index, segment) in self.segments.iter().enumerate() {
            if segment.segment_id == 0
                || self.segments[..index]
                    .iter()
                    .any(|old| old.segment_id == segment.segment_id)
            {
                return Err(TrackBCError::Field);
            }
        }
        Ok(())
    }

    /// 请求窗口：从最新段向前整段选取，最多 `max_segments` 段 / `max_bytes` UTF-8 字节。
    ///
    /// 放不下的段整段丢弃（含放不下的最新段），绝不截断单段文本；返回段序仍为时间正序。
    /// 不做时间度量：TTL 由宿主在采集侧执行，这里只保证线格式预算。
    pub fn request_window(&self, max_segments: usize, max_bytes: usize) -> Self {
        let mut kept: Vec<ContextSegment> = Vec::new();
        let mut bytes = 0usize;
        for segment in self.segments.iter().rev() {
            let len = segment.text.len();
            if kept.len() >= max_segments || bytes.saturating_add(len) > max_bytes {
                break;
            }
            bytes += len;
            kept.push(segment.clone());
        }
        kept.reverse();
        Self { segments: kept }
    }
}

macro_rules! wire_enum { ($name:ident { $($variant:ident = $value:literal),+ $(,)? }) => { #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum $name { $($variant),+ } impl $name { pub const fn from_wire(value: u32) -> Option<Self> { match value { $($value => Some(Self::$variant),)+ _ => None } } pub const fn wire_value(self) -> u32 { match self { $(Self::$variant => $value,)+ } } } }; }
wire_enum!(ProofSource { OwnCommit = 1 });
wire_enum!(CancelKind { Generation = 1, User = 2, Deadline = 3, Deactivate = 4, Secure = 5, Config = 6 });
wire_enum!(Reason { Stale = 1, Dismiss = 2, Reset = 3, Deactivate = 4, Secure = 5, Config = 6, InvalidProof = 7, ProviderFailure = 8, Capacity = 9, Busy = 10, Unavailable = 11, PublicationFailed = 12 });
wire_enum!(DropReason { Stale = 1, Dismiss = 2, Reset = 3, Deactivate = 4, Secure = 5, Config = 6, InvalidProof = 7, ProviderFailure = 8, Capacity = 9, Busy = 10, Unavailable = 11, PublicationFailed = 12 });
wire_enum!(TimerKind { Debounce = 1, RankDeadline = 2, ContDeadline = 3, CDeadline = 4 });
wire_enum!(KeyMutationKind { PhoneticMutation = 1, SeparatorMutation = 2, OtherMutation = 3 });
wire_enum!(CommitKind { OwnCommit = 1, ContinuationPublication = 2, CPublication = 3 });
wire_enum!(CommitOutcome { Success = 0, Failure = 1, Unknown = 2 });
wire_enum!(NavKind { Keyboard = 1, Mouse = 2, Accessibility = 3 });
wire_enum!(OrderIntent { Apply = 1, Copy = 2 });
wire_enum!(RewriteApplyMode { OwnedApply = 1, CopyOnly = 2 });
wire_enum!(PublicationMode { Continuation = 1, Rewrite = 2 });
// 2026-10-13 修订：Cloud = 用户授权的正式云端（自带 API 密钥，默认 DeepSeek）；默认仍 Disabled。
wire_enum!(CloudPolicy { Disabled = 0, MockOnly = 1, Cloud = 2 });
wire_enum!(TrackBCKind { Rank = 1, Continuation = 2, Rewrite = 3 });
wire_enum!(TrackBCPhysicalStatus { Success = 0, Failure = 1, Cancelled = 2 });
wire_enum!(TrackBCErrorCode { None = 0, ProviderFailure = 1, LocalBusy = 2, LocalUnavailable = 3, Transport = 4, GateRejected = 5, Cancelled = 6, Timeout = 7 });

pub(crate) fn require(valid: bool, error: TrackBCError) -> Result<(), TrackBCError> {
    if valid { Ok(()) } else { Err(error) }
}
pub(crate) fn idle_identity(id: TrackBCIdentity) -> Result<(), TrackBCError> {
    require(
        id.transaction_id == 0 && id.apply_nonce == 0 && id.request_id == 0 && id.cohort_id == 0,
        TrackBCError::Identity,
    )
}
pub(crate) fn request_identity(id: TrackBCIdentity) -> Result<(), TrackBCError> {
    id.validate_request(if id.transaction_id == 0 {
        TrackBCKind::Rank
    } else {
        TrackBCKind::Rewrite
    })
}
pub(crate) fn timer_identity(id: TrackBCIdentity, kind: TimerKind) -> Result<(), TrackBCError> {
    match kind {
        TimerKind::Debounce => require(
            id.request_id == 0 && id.transaction_id == 0 && id.apply_nonce == 0,
            TrackBCError::Identity,
        ),
        TimerKind::RankDeadline => id.validate_request(TrackBCKind::Rank),
        TimerKind::ContDeadline => id.validate_request(TrackBCKind::Continuation),
        TimerKind::CDeadline => id.validate_request(TrackBCKind::Rewrite),
    }
}
pub(crate) fn rewrite_identity(
    id: TrackBCIdentity,
    transaction_id: u64,
    nonce: u64,
) -> Result<(), TrackBCError> {
    require(
        transaction_id != 0
            && id.transaction_id == transaction_id
            && id.apply_nonce == nonce
            && id.cohort_id == 0,
        TrackBCError::Identity,
    )
}
pub(crate) fn continuation_identity(id: TrackBCIdentity, nonce: u64) -> Result<(), TrackBCError> {
    require(
        nonce != 0 && id.apply_nonce == nonce && id.transaction_id == 0 && id.anchor_revision != 0,
        TrackBCError::Nonce,
    )
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstallReceipt {
    pub prepared_request_id: u64,
    pub publication_revision: u64,
    pub frame_generation: u64,
}
impl InstallReceipt {
    pub fn validate(&self) -> Result<(), crate::TrackBCError> {
        if self.prepared_request_id == 0
            || self.publication_revision == 0
            || self.frame_generation == 0
        {
            Err(crate::TrackBCError::Identity)
        } else {
            Ok(())
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RankProviderRequest {
    pub snapshot: crate::FullSnapshot,
    pub context: crate::ContextRecord,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuationProviderRequest {
    pub anchor: crate::FullSpanAnchor,
    pub context: crate::ContextRecord,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApplyDecision {
    Continuation(crate::ContinuationApply),
    Rewrite(crate::ApplyPermit),
}
pub use crate::provider_result::{TrackBCProviderOutput, TrackBCProviderResult};

/// L2 (Task 2) 排程输入：host 提交的最新按键/选择/L1 视图。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct L2RankingInput {
    request: L2RequestStamp,
    payload: L2ProviderRequest,
}

impl L2RankingInput {
    #[must_use]
    pub const fn new(request: L2RequestStamp, payload: L2ProviderRequest) -> Self {
        Self { request, payload }
    }

    #[must_use]
    pub const fn request(&self) -> &L2RequestStamp {
        &self.request
    }

    #[must_use]
    pub const fn payload(&self) -> &L2ProviderRequest {
        &self.payload
    }

    /// 双重 fail-closed 校验：stamp + provider request 任一不通过都拒绝入队。
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.request.validate()?;
        self.payload.validate()?;
        if self.request.association_mode != self.payload.association_mode
            || self.payload.scheme != self.request.scheme
            || self.payload.remaining_key_digest != self.request.normalized_key_digest
            || crate::l2_contract::context_digest(self.payload.context.as_ref())?
                != self.request.context_digest
        {
            return Err(TrackBCError::Identity);
        }
        Ok(())
    }
}

/// L2 请求使用的隐私模式：Local 永远 LocalOnly；Cloud 需 host 授权才能在 timer 阶段 fire。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum L2Privacy {
    Local,
    Cloud,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum TrackBCError {
    #[error("invalid identity")]
    Identity,
    #[error("invalid field")]
    Field,
    #[error("invalid span")]
    Span,
    #[error("invalid anchor")]
    Anchor,
    #[error("invalid proof")]
    Proof,
    #[error("duplicate id")]
    Duplicate,
    #[error("invalid permutation")]
    Permutation,
    #[error("budget exceeded")]
    Budget,
    #[error("invalid flags")]
    Flags,
    #[error("invalid nonce")]
    Nonce,
    #[error("invalid result")]
    Result,
    #[error("legacy width overflow")]
    LegacyWidth,
}

#[cfg(test)]
mod tests {
    use super::{ContextRecord, ContextSegment};
    use crate::constants::{L2_REQUEST_CONTEXT_BYTES, L2_REQUEST_CONTEXT_SEGMENTS};

    fn segment(segment_id: u64, bytes: usize) -> ContextSegment {
        ContextSegment {
            segment_id,
            // 3 字节的汉字：直接验证 UTF-8 字节预算而不是字符数。
            text: "历".repeat(bytes / 3),
        }
    }

    fn ids(context: &ContextRecord) -> Vec<u64> {
        context.segments.iter().map(|s| s.segment_id).collect()
    }

    #[test]
    fn request_window_keeps_everything_within_budget_untruncated() {
        let context = ContextRecord {
            segments: vec![segment(1, 30), segment(2, 60), segment(3, 90)],
        };
        let window = context.request_window(L2_REQUEST_CONTEXT_SEGMENTS, L2_REQUEST_CONTEXT_BYTES);
        assert_eq!(window, context, "预算内必须整段原样返回，绝不截断");
    }

    #[test]
    fn request_window_selects_newest_first_and_returns_chronological_order() {
        let context = ContextRecord {
            segments: vec![
                segment(1, 30),
                segment(2, 30),
                segment(3, 30),
                segment(4, 30),
            ],
        };
        let window = context.request_window(2, L2_REQUEST_CONTEXT_BYTES);
        assert_eq!(
            ids(&window),
            vec![3, 4],
            "只保留最新两段，且段序仍为时间正序"
        );
    }

    #[test]
    fn request_window_enforces_segment_and_byte_caps() {
        let many = ContextRecord {
            segments: (1..=20).map(|id| segment(id, 3)).collect(),
        };
        let by_segments =
            many.request_window(L2_REQUEST_CONTEXT_SEGMENTS, L2_REQUEST_CONTEXT_BYTES);
        assert_eq!(by_segments.segments.len(), L2_REQUEST_CONTEXT_SEGMENTS);
        assert_eq!(ids(&by_segments), (13..=20).collect::<Vec<_>>());

        let long = ContextRecord {
            segments: (1..=10).map(|id| segment(id, 300)).collect(),
        };
        let by_bytes = long.request_window(L2_REQUEST_CONTEXT_SEGMENTS, L2_REQUEST_CONTEXT_BYTES);
        assert_eq!(
            by_bytes.segments.len(),
            1,
            "512 字节只放得下单个 300 字节段"
        );
        assert_eq!(ids(&by_bytes), vec![10]);
        assert!(
            by_bytes
                .segments
                .iter()
                .map(|s| s.text.len())
                .sum::<usize>()
                <= L2_REQUEST_CONTEXT_BYTES
        );
    }

    #[test]
    fn request_window_returns_empty_when_newest_segment_exceeds_budget() {
        let context = ContextRecord {
            segments: vec![segment(1, 30), segment(2, 600)],
        };
        let window = context.request_window(L2_REQUEST_CONTEXT_SEGMENTS, L2_REQUEST_CONTEXT_BYTES);
        assert!(window.segments.is_empty(), "单段超上限必须整段丢弃而非截断");
    }
}
