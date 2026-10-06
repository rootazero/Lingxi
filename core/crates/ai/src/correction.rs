//! 输入边界驱动的纠错建议领域类型。
//!
//! 建议只描述可供宿主展示和用户确认的替换，不直接修改宿主文本。

use crate::constants::{MAX_CORRECTION_TEXT_BYTES, MIN_CORRECTION_CONFIDENCE_BPS};
use crate::types::TextDigest;
use crate::{
    BoundarySignal, Confidence, ContextRevision, Cursor, Generation, SessionId, TextTarget,
};
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SuggestionId(u64);

impl SuggestionId {
    #[must_use]
    pub const fn new(value: u64) -> Self {
        Self(value)
    }
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CorrectionOrigin {
    Boundary(BoundaryKind),
    Explicit,
}

use crate::BoundaryKind;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorrectionInput {
    signal: BoundarySignal,
    target: TextTarget,
    text: String,
    original_digest: TextDigest,
    context: crate::ContextWindow,
    privacy: crate::RequestPrivacy,
}

impl CorrectionInput {
    pub fn new(
        signal: BoundarySignal,
        target: TextTarget,
        text: String,
        context: crate::ContextWindow,
        privacy: crate::RequestPrivacy,
    ) -> Result<Self, CorrectionError> {
        if text.is_empty() {
            return Err(CorrectionError::EmptyText);
        }
        if text.len() > MAX_CORRECTION_TEXT_BYTES {
            return Err(CorrectionError::TextTooLong {
                limit: MAX_CORRECTION_TEXT_BYTES,
            });
        }
        Ok(Self {
            signal,
            target,
            original_digest: TextDigest::compute(&text),
            text,
            context,
            privacy,
        })
    }

    #[must_use]
    pub const fn signal(&self) -> BoundarySignal {
        self.signal
    }
    #[must_use]
    pub const fn target(&self) -> TextTarget {
        self.target
    }
    #[must_use]
    pub fn text(&self) -> &str {
        &self.text
    }
    #[must_use]
    pub const fn original_digest(&self) -> TextDigest {
        self.original_digest
    }
    #[must_use]
    pub const fn context(&self) -> &crate::ContextWindow {
        &self.context
    }
    #[must_use]
    pub const fn privacy(&self) -> crate::RequestPrivacy {
        self.privacy
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorrectionSuggestion {
    suggestion_id: SuggestionId,
    generation: Generation,
    context_revision: ContextRevision,
    target: TextTarget,
    original_digest: TextDigest,
    replacement: String,
    confidence: Confidence,
    origin: CorrectionOrigin,
}

impl CorrectionSuggestion {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        suggestion_id: SuggestionId,
        generation: Generation,
        context_revision: ContextRevision,
        target: TextTarget,
        original_digest: TextDigest,
        replacement: String,
        confidence: Confidence,
        origin: CorrectionOrigin,
    ) -> Result<Self, CorrectionError> {
        if confidence.get() < MIN_CORRECTION_CONFIDENCE_BPS {
            return Err(CorrectionError::LowConfidence);
        }
        if replacement.is_empty() {
            return Err(CorrectionError::EmptyReplacement);
        }
        if replacement.len() > MAX_CORRECTION_TEXT_BYTES {
            return Err(CorrectionError::ReplacementTooLong {
                limit: MAX_CORRECTION_TEXT_BYTES,
            });
        }
        Ok(Self {
            suggestion_id,
            generation,
            context_revision,
            target,
            original_digest,
            replacement,
            confidence,
            origin,
        })
    }

    #[must_use]
    pub const fn suggestion_id(&self) -> SuggestionId {
        self.suggestion_id
    }
    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
    }
    #[must_use]
    pub const fn context_revision(&self) -> ContextRevision {
        self.context_revision
    }
    #[must_use]
    pub const fn target(&self) -> TextTarget {
        self.target
    }
    #[must_use]
    pub const fn original_digest(&self) -> TextDigest {
        self.original_digest
    }
    #[must_use]
    pub fn replacement(&self) -> &str {
        &self.replacement
    }
    #[must_use]
    pub const fn confidence(&self) -> Confidence {
        self.confidence
    }
    #[must_use]
    pub const fn origin(&self) -> CorrectionOrigin {
        self.origin
    }

    #[must_use]
    pub fn is_current(
        &self,
        generation: Generation,
        context_revision: ContextRevision,
        target: &TextTarget,
        digest: TextDigest,
    ) -> bool {
        self.generation == generation
            && self.context_revision == context_revision
            && self.target == *target
            && self.original_digest == digest
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum CorrectionError {
    #[error("correction input text is empty")]
    EmptyText,
    #[error("correction replacement is empty")]
    EmptyReplacement,
    #[error("correction text exceeds the {limit} byte limit")]
    TextTooLong { limit: usize },
    #[error("correction replacement exceeds the {limit} byte limit")]
    ReplacementTooLong { limit: usize },
    #[error("correction confidence is below the display threshold")]
    LowConfidence,
}

// Keep these imports in the public module's type surface without coupling to a host document model.
#[allow(dead_code)]
const fn _target_shape(target: TextTarget) -> (SessionId, Cursor, Cursor) {
    (target.session, target.anchor, target.head)
}
