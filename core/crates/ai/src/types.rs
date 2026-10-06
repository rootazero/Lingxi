//! ai 的公共领域类型。

use crate::FailureCode;
use crate::constants::MAX_CONFIDENCE_BPS;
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProviderStatus {
    Succeeded(String),
    Failed(FailureCode),
    TimedOut,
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
    intent: IntentKind,
    input: String,
    privacy: RequestPrivacy,
}

impl ProviderRequest {
    #[must_use]
    pub(crate) const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        source: Source,
        intent: IntentKind,
        input: String,
        privacy: RequestPrivacy,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            source,
            intent,
            input,
            privacy,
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
    pub const fn source(&self) -> Source {
        self.source
    }

    #[must_use]
    pub const fn intent(&self) -> IntentKind {
        self.intent
    }

    #[must_use]
    pub fn input(&self) -> &str {
        self.input.as_str()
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
    usage: ProviderUsage,
}

impl ProviderResult {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        status: ProviderStatus,
        usage: ProviderUsage,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            status,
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

    pub(crate) fn into_status(self) -> ProviderStatus {
        self.status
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
