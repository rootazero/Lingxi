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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
    source: Source,
    input: String,
}

impl ProviderRequest {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        track: Track,
        source: Source,
        input: String,
    ) -> Self {
        Self {
            request_id,
            generation,
            track,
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
    output: Result<String, AiError>,
}

impl ProviderResult {
    #[must_use]
    pub const fn new(
        request_id: RequestId,
        generation: Generation,
        output: Result<String, AiError>,
    ) -> Self {
        Self {
            request_id,
            generation,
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

    pub fn output(&self) -> Result<&str, &AiError> {
        self.output.as_deref()
    }

    pub(crate) fn into_output(self) -> Result<String, AiError> {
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
