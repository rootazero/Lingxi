//! Translation data and complete, in-memory provider identity. No networking or model execution.
use crate::{Generation, RequestId};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TranslationLanguage {
    En,
    Ja,
    Ko,
    Fr,
    De,
    Es,
    Pt,
    Ru,
    It,
    Ar,
    Hi,
    Th,
    Vi,
    Zh,
}
impl TranslationLanguage {
    #[must_use]
    pub const fn code(self) -> &'static str {
        match self {
            Self::En => "en",
            Self::Ja => "ja",
            Self::Ko => "ko",
            Self::Fr => "fr",
            Self::De => "de",
            Self::Es => "es",
            Self::Pt => "pt",
            Self::Ru => "ru",
            Self::It => "it",
            Self::Ar => "ar",
            Self::Hi => "hi",
            Self::Th => "th",
            Self::Vi => "vi",
            Self::Zh => "zh",
        }
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TranslationProviderKind {
    Cloud,
    Local,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TranslationInput {
    pub source: String,
    pub source_revision: u64,
    pub target_token: u64,
    pub target_language: TranslationLanguage,
    pub provider_revision: u64,
    pub provider_kind: TranslationProviderKind,
}
impl TranslationInput {
    pub(crate) fn valid(&self) -> bool {
        !self.source.trim().is_empty()
            && self.source.chars().count() <= crate::constants::TRANSLATION_MAX_SOURCE_SCALARS
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TranslationRequest {
    pub request_id: RequestId,
    pub generation: Generation,
    pub input: TranslationInput,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TranslationOutput {
    pub text: String,
}
/// Providers echo the entire request proof; a text payload alone cannot authorize delivery.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TranslationResult {
    pub request: TranslationRequest,
    pub output: TranslationOutput,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TranslationPhase {
    Loading,
    Ready,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TranslationProviderPhase {
    pub request_id: RequestId,
    pub generation: Generation,
    pub phase: TranslationPhase,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TranslationDeliveryOutcome {
    Applied,
    Stale,
    ProviderFailed,
    ProviderTimedOut,
    InvalidOutput,
}
