//! lingxi-ai 的公共领域类型。

use crate::AiError;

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

        impl Default for $name {
            fn default() -> Self {
                Self(0)
            }
        }
    };
}

id_type!(Generation);
id_type!(SessionId);
id_type!(Sequence);
id_type!(RequestId);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Source {
    Keyboard,
    Voice,
    Clipboard,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoicePhase {
    Started,
    Partial,
    Committed,
    Final,
    Cancelled,
    Failed { code: String },
}

impl VoicePhase {
    #[must_use]
    pub const fn name(&self) -> &'static str {
        match self {
            Self::Started => "started",
            Self::Partial => "partial",
            Self::Committed => "committed",
            Self::Final => "final",
            Self::Cancelled => "cancelled",
            Self::Failed { .. } => "failed",
        }
    }

    const fn requires_text(&self) -> bool {
        matches!(self, Self::Partial | Self::Committed | Self::Final)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Intent {
    TextEntry { source: Source, text: String },
    Rewrite { source: Source, text: String },
    Action { source: Source, command: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceEvent {
    session_id: SessionId,
    sequence: Sequence,
    phase: VoicePhase,
    text: Option<String>,
    now_ms: u64,
}

impl VoiceEvent {
    pub fn new(
        session_id: SessionId,
        sequence: Sequence,
        phase: VoicePhase,
        text: Option<String>,
        now_ms: u64,
    ) -> Result<Self, AiError> {
        if phase.requires_text() && text.is_none() {
            return Err(AiError::VoiceEventMissingText {
                phase: phase.name(),
            });
        }
        if let VoicePhase::Failed { code } = &phase
            && code.is_empty()
        {
            return Err(AiError::VoiceEventMissingCode);
        }
        Ok(Self {
            session_id,
            sequence,
            phase,
            text,
            now_ms,
        })
    }

    #[must_use]
    pub const fn session_id(&self) -> SessionId {
        self.session_id
    }

    #[must_use]
    pub const fn sequence(&self) -> Sequence {
        self.sequence
    }

    #[must_use]
    pub const fn phase(&self) -> &VoicePhase {
        &self.phase
    }

    #[must_use]
    pub fn text(&self) -> Option<&str> {
        self.text.as_deref()
    }

    #[must_use]
    pub const fn now_ms(&self) -> u64 {
        self.now_ms
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Track {
    B,
    C,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ProviderKind {
    LanguageModel,
    Speech,
}

impl ProviderKind {
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::LanguageModel => "language_model",
            Self::Speech => "speech",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
    provider_kind: ProviderKind,
    source: Source,
    input: String,
}

impl ProviderRequest {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        provider_kind: ProviderKind,
        source: Source,
        input: String,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
            provider_kind,
            source,
            input,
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
    pub const fn provider_kind(&self) -> ProviderKind {
        self.provider_kind
    }

    #[must_use]
    pub const fn source(&self) -> Source {
        self.source
    }

    #[must_use]
    pub fn input(&self) -> &str {
        self.input.as_str()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderResult {
    request_id: RequestId,
    generation: Generation,
    provider_kind: ProviderKind,
    output: Result<String, AiError>,
}

impl ProviderResult {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        provider_kind: ProviderKind,
        output: Result<String, AiError>,
    ) -> Self {
        Self {
            request_id,
            generation,
            provider_kind,
            output,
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
    pub const fn provider_kind(&self) -> ProviderKind {
        self.provider_kind
    }

    pub fn output(&self) -> Result<&str, &AiError> {
        self.output.as_deref()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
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
