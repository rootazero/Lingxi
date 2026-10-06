//! ai 的公共领域类型。

use crate::FailureCode;
use crate::candidate::{CandidateReorder, CandidateSnapshot};
use crate::constants::MAX_CONFIDENCE_BPS;
use crate::context::{ContextBuffer, ContextWindow};
use crate::continuation::Continuation;
use crate::correction::{CorrectionInput, CorrectionSuggestion};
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
