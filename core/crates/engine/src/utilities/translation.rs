//! Translation source state, independent of AI, clocks and host commits.
use crate::Frame;

pub const MAX_SOURCE_SCALARS: usize = 4096;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TranslationSourceMode {
    #[default]
    ChinesePinyin,
    DirectForeign,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DraftEdit {
    pub expected_source_revision: u64,
    pub start_scalar: usize,
    pub end_scalar: usize,
    pub replacement: String,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DraftEditError {
    StaleRevision,
    InvalidRange,
    TooLong,
    PendingPinyin,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TranslationDraft {
    pub text: String,
    pub cursor_scalar: usize,
    pub pending_pinyin: String,
    pub source_revision: u64,
    pub source_mode: TranslationSourceMode,
    pub suspended: bool,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DraftFrame {
    pub frame: Frame,
    pub accepted: Option<String>,
}
impl TranslationDraft {
    pub fn apply_edit(&mut self, edit: DraftEdit) -> Result<(), DraftEditError> {
        if edit.expected_source_revision != self.source_revision {
            return Err(DraftEditError::StaleRevision);
        }
        let count = self.text.chars().count();
        if edit.start_scalar > edit.end_scalar || edit.end_scalar > count {
            return Err(DraftEditError::InvalidRange);
        }
        if count - (edit.end_scalar - edit.start_scalar) + edit.replacement.chars().count()
            > MAX_SOURCE_SCALARS
        {
            return Err(DraftEditError::TooLong);
        }
        let start = scalar_offset(&self.text, edit.start_scalar);
        let end = scalar_offset(&self.text, edit.end_scalar);
        self.text.replace_range(start..end, &edit.replacement);
        self.cursor_scalar = edit.start_scalar + edit.replacement.chars().count();
        self.source_revision = self.source_revision.wrapping_add(1);
        self.suspended = false;
        Ok(())
    }

    pub fn change_source_mode(
        &mut self,
        mode: TranslationSourceMode,
    ) -> Result<(), DraftEditError> {
        if mode == self.source_mode {
            return Ok(());
        }
        if !self.pending_pinyin.is_empty() {
            return Err(DraftEditError::PendingPinyin);
        }
        self.source_mode = mode;
        self.source_revision = self.source_revision.wrapping_add(1);
        Ok(())
    }

    /// Preview is temporary and must cover all remaining composition keys.
    pub fn request_text(&self, complete_preview: Option<&str>) -> Option<String> {
        if self.suspended {
            return None;
        }
        let preview = if self.pending_pinyin.is_empty() {
            ""
        } else {
            complete_preview?
        };
        let at = scalar_offset(&self.text, self.cursor_scalar);
        let mut result = self.text.get(..at)?.to_owned();
        result.push_str(preview);
        result.push_str(self.text.get(at..)?);
        (!result.is_empty() && result.chars().count() <= MAX_SOURCE_SCALARS).then_some(result)
    }
}
fn scalar_offset(text: &str, index: usize) -> usize {
    text.char_indices()
        .nth(index)
        .map_or(text.len(), |(at, _)| at)
}
