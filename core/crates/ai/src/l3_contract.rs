//! Bounded typo-only provider values. Ledger authorization is a separate later stage.
use crate::TrackBCError;
use format::ai_contract::{Digest, digest, is_han};
use format::constants::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CorrectionKind {
    TypoOnly,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LocalCorrectionEvidence {
    SamePinyin,
    NearPinyin,
    CommonWrongCharacter,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum L3ProviderScope {
    CloudAuto,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3ProviderRequest {
    pub schema_version: u32,
    pub correction_kind: CorrectionKind,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub sentence_length_scalars: u32,
    pub provider_scope: L3ProviderScope,
}
impl CorrectionKind {
    pub fn wire_value(self) -> &'static str {
        "typo_only"
    }
    pub fn from_wire(value: &str) -> Result<Self, TrackBCError> {
        match value {
            "typo_only" => Ok(Self::TypoOnly),
            _ => Err(TrackBCError::Field),
        }
    }
}
impl L3ProviderScope {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::CloudAuto => "cloud-l3-auto-v1:produced-sentence",
        }
    }
    pub fn from_wire(value: &str) -> Result<Self, TrackBCError> {
        match value {
            "cloud-l3-auto-v1:produced-sentence" => Ok(Self::CloudAuto),
            _ => Err(TrackBCError::Field),
        }
    }
}
impl L3ProviderRequest {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        validate_sentence(&self.expected_text)?;
        if self.schema_version != AI_CONTRACT_SCHEMA
            || self.expected_utf8_digest != digest(self.expected_text.as_bytes())
            || self.sentence_length_scalars as usize != self.expected_text.chars().count()
        {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LocalEdit {
    pub relative_utf16_start: u64,
    pub relative_utf16_end: u64,
    pub expected_text: String,
    pub replacement_text: String,
}
impl LocalEdit {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        let from = single_han(&self.expected_text)?;
        let to = single_han(&self.replacement_text)?;
        if from == to
            || from.len_utf16() != to.len_utf16()
            || self
                .relative_utf16_start
                .checked_add(from.len_utf16() as u64)
                != Some(self.relative_utf16_end)
        {
            return Err(TrackBCError::Span);
        }
        Ok(())
    }

    fn local_evidence(&self) -> Result<LocalCorrectionEvidence, TrackBCError> {
        let pair = (self.expected_text.as_str(), self.replacement_text.as_str());
        match pair {
            ("在", "再") | ("理", "里") => Ok(LocalCorrectionEvidence::SamePinyin),
            ("飞", "非") => Ok(LocalCorrectionEvidence::NearPinyin),
            ("帐", "账") | ("祥", "翔") | ("汽", "气") => {
                Ok(LocalCorrectionEvidence::CommonWrongCharacter)
            }
            _ => Err(TrackBCError::Proof),
        }
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3ProviderResponse {
    pub schema_version: u32,
    pub correction_kind: CorrectionKind,
    pub expected_utf8_digest: Digest,
    pub replacement_text: String,
    pub edits: Vec<LocalEdit>,
}
impl L3ProviderResponse {
    pub fn validate_shape(&self) -> Result<(), TrackBCError> {
        validate_sentence(&self.replacement_text)?;
        if self.schema_version != AI_CONTRACT_SCHEMA
            || self.expected_utf8_digest == [0; 32]
            || self.edits.is_empty()
            || self.edits.len() > L3_MAX_EDITS
        {
            return Err(TrackBCError::Field);
        }
        // 两个局部 edit 不能伪装成交换词序。
        if let [a, b] = self.edits.as_slice()
            && a.expected_text == b.replacement_text
            && b.expected_text == a.replacement_text
        {
            return Err(TrackBCError::Span);
        }
        for (index, edit) in self.edits.iter().enumerate() {
            edit.validate()?;
            if index > 0
                && self
                    .edits
                    .get(index - 1)
                    .is_some_and(|p| p.relative_utf16_end > edit.relative_utf16_start)
            {
                return Err(TrackBCError::Span);
            }
        }
        Ok(())
    }
    /// Reconstruct every scalar, including all non-edit regions. No full-text patch escape.
    pub fn validate_against(&self, expected_text: &str) -> Result<(), TrackBCError> {
        self.validate_shape()?;
        validate_sentence(expected_text)?;
        if self.expected_utf8_digest != digest(expected_text.as_bytes()) {
            return Err(TrackBCError::Proof);
        }
        let mut rebuilt = String::with_capacity(expected_text.len());
        let mut offset = 0u64;
        let mut applied = 0usize;
        for c in expected_text.chars() {
            let edit = self
                .edits
                .get(applied)
                .filter(|e| e.relative_utf16_start == offset);
            if let Some(edit) = edit {
                if edit.expected_text != c.to_string() {
                    return Err(TrackBCError::Proof);
                }
                rebuilt.push_str(&edit.replacement_text);
                applied += 1;
            } else {
                rebuilt.push(c);
            }
            offset += c.len_utf16() as u64;
        }
        if applied != self.edits.len() || rebuilt != self.replacement_text {
            return Err(TrackBCError::Proof);
        }
        for edit in &self.edits {
            edit.local_evidence()?;
        }
        Ok(())
    }
}
pub(crate) fn validate_sentence(text: &str) -> Result<(), TrackBCError> {
    if text.is_empty()
        || text.len() > L3_TEXT_BYTES
        || text.chars().count() > L3_TEXT_SCALARS
        || text.chars().any(|c| {
            c.is_control()
                || matches!(c as u32, 0x200b..=0x200f | 0x2028..=0x202e | 0x2060..=0x206f | 0xfeff)
        })
    {
        return Err(TrackBCError::Budget);
    }
    Ok(())
}
fn single_han(text: &str) -> Result<char, TrackBCError> {
    let mut chars = text.chars();
    let c = chars.next().ok_or(TrackBCError::Field)?;
    if !is_han(c) || chars.next().is_some() {
        return Err(TrackBCError::Field);
    }
    Ok(c)
}
