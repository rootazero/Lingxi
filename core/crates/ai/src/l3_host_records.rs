//! L3 宿主只读证据和唯一 typo-only 校验；自产权限只由 Rust ledger 生成。
use crate::TrackBCError;
use crate::l3_contract::{CorrectionKind, L3ProviderResponse, LocalEdit, validate_sentence};
use format::ai_contract::{Digest, digest};
use format::commit_contract::{CursorAnchor, DocumentAnchor, Utf16Range};
use format::constants::LEDGER_MAX_SPANS;
#[path = "l3_state.rs"]
mod state;
pub use state::*;
#[cfg(test)]
mod tests;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3CorrectionResult {
    pub schema_version: u32,
    pub correction_kind: CorrectionKind,
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub config_revision: u64,
    pub privacy_revision: u64,
    pub cursor_anchor: CursorAnchor,
    pub document_anchor: DocumentAnchor,
    pub expected_utf8_digest: Digest,
    pub expected_text: String,
    pub replacement_text: String,
    pub edits: Vec<LocalEdit>,
}
/// Platform-only snapshot; it cannot grant ledger authority.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3HostSnapshot {
    pub range_proof: HostRangeProof,
    pub platform_atomic_replace_ready: bool,
}
/// 仅 Rust canonical ledger 构造合并后的校验上下文。
/// ```compile_fail
/// use ai::l3_host_records::L3ValidationContext;
/// fn forge(c: &mut L3ValidationContext) { c.ledger_state = ai::l3_host_records::L3TransactionState::Pending; }
/// ```
/// ```compile_fail
/// use ai::l3_host_records::L3ValidationContext;
/// fn forge(c: &mut L3ValidationContext) { c.source_sentence_id = 42; }
/// ```
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3ValidationContext {
    pub(crate) source_sentence_id: u64,
    pub(crate) ledger_state: L3TransactionState,
    pub(crate) transaction_id: Option<u64>,
    pub(crate) session_id: u64,
    pub(crate) activation_id: u64,
    pub(crate) correction_generation: u64,
    pub(crate) config_revision: u64,
    pub(crate) privacy_revision: u64,
    pub(crate) host: L3HostSnapshot,
}
/// 不透明只读证明：仅 Rust canonical ledger 构造。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProducedSpanProof {
    pub(crate) sentence_id: u64,
    pub(crate) component_span_ids: Vec<u64>,
    pub(crate) session_id: u64,
    pub(crate) activation_id: u64,
    pub(crate) correction_generation: u64,
    pub(crate) expected_text: String,
    pub(crate) expected_utf8_digest: Digest,
    pub(crate) utf16_range: Utf16Range,
    pub(crate) document_anchor: DocumentAnchor,
    pub(crate) cursor_anchor: CursorAnchor,
    // Frozen exact readback, validated against ledger text/range before use.
    pub(crate) host_range_proof: HostRangeProof,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidatedL3Correction {
    pub(crate) source_sentence_id: u64,
    pub(crate) session_id: u64,
    pub(crate) activation_id: u64,
    pub(crate) correction_generation: u64,
    pub(crate) expected_text: String,
    pub(crate) replacement_text: String,
    pub(crate) expected_utf8_digest: Digest,
    pub(crate) edits: Vec<LocalEdit>,
    pub(crate) proof: ProducedSpanProof,
    pub(crate) pre_write_cursor_anchor: CursorAnchor,
    pub(crate) pre_write_document_anchor: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostReadbackWindow {
    pub session_id: u64,
    pub activation_id: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub window_range: Utf16Range,
    pub window_text: String,
    pub window_utf8_digest: Digest,
    pub capability_revision: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostRangeProof {
    pub source_sentence_id: u64,
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
    pub capability_revision: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AtomicReplaceRequest {
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub replacement_text: String,
    pub correction_generation: u64,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AtomicReplaceReceipt {
    pub transaction_id: u64,
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub host_succeeded: bool,
    pub pre_write_cursor_anchor: CursorAnchor,
    pub pre_write_document_anchor: DocumentAnchor,
    pub old_utf16_range: Utf16Range,
    pub new_utf16_range: Utf16Range,
    pub new_cursor_anchor: CursorAnchor,
    pub new_document_anchor: DocumentAnchor,
    pub old_text: String,
    pub new_text: String,
    pub old_utf8_digest: Digest,
    pub new_utf8_digest: Digest,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3TransactionReceipt {
    pub transaction_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub component_span_ids: Vec<u64>,
    pub source_sentence_id: u64,
    pub expected_text: String,
    pub replacement_text: String,
    pub expected_utf8_digest: Digest,
    pub replacement_utf8_digest: Digest,
    pub expected_utf16_range: Utf16Range,
    pub replacement_utf16_range: Utf16Range,
    pub correction_generation: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub atomic_receipt: AtomicReplaceReceipt,
    pub state: L3TransactionState,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3UndoContext {
    pub session_id: u64,
    pub activation_id: u64,
    pub source_sentence_id: u64,
    pub(crate) latest_transaction_id: Option<u64>,
    pub(crate) current_correction_generation: u64,
    pub(crate) original_text: String,
    pub(crate) original_utf8_digest: Digest,
    pub(crate) original_utf16_range: Utf16Range,
    pub(crate) new_input_overlaps: bool,
    pub current_text: String,
    pub current_utf8_digest: Digest,
    pub current_utf16_range: Utf16Range,
    pub current_cursor: CursorAnchor,
    pub current_document: DocumentAnchor,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UndoReceipt {
    pub transaction_id: u64,
    pub restored_text: String,
    pub restored_utf8_digest: Digest,
    pub restored_utf16_range: Utf16Range,
    /// Original forward replacement, whose OLD side must be restored.
    pub atomic_receipt: AtomicReplaceReceipt,
    /// Successful inverse host write, not a second forward correction.
    pub undo_atomic_receipt: AtomicReplaceReceipt,
    pub ledger_state: L3TransactionState,
    pub restored_correction_generation: u64,
}

/// Local-only request binding, never serialized into the Provider request. This
/// is shape-checked input, not a ledger authority or a selectable/apply permit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L3RequestBinding {
    pub source_sentence_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub correction_generation: u64,
    pub config_revision: u64,
    pub privacy_revision: u64,
    /// Frozen sentence range, ledger-assigned at observe time; carried so the
    /// Swift host can prove the exact sentence without re-deriving absolute
    /// offsets. Never serialized into the Provider request.
    pub utf16_range: Utf16Range,
    pub expected_text: String,
    pub expected_utf8_digest: Digest,
    pub cursor_anchor: CursorAnchor,
    pub document_anchor: DocumentAnchor,
}
impl L3CorrectionResult {
    pub fn bind(
        response: L3ProviderResponse,
        local: &L3RequestBinding,
    ) -> Result<Self, TrackBCError> {
        response.validate_against(&local.expected_text)?;
        if local.expected_utf8_digest != response.expected_utf8_digest {
            return Err(TrackBCError::Proof);
        }
        let result = Self {
            schema_version: response.schema_version,
            correction_kind: response.correction_kind,
            source_sentence_id: local.source_sentence_id,
            session_id: local.session_id,
            activation_id: local.activation_id,
            correction_generation: local.correction_generation,
            config_revision: local.config_revision,
            privacy_revision: local.privacy_revision,
            cursor_anchor: local.cursor_anchor.clone(),
            document_anchor: local.document_anchor.clone(),
            expected_utf8_digest: local.expected_utf8_digest,
            expected_text: local.expected_text.clone(),
            replacement_text: response.replacement_text,
            edits: response.edits,
        };
        result.validate()?;
        Ok(result)
    }
    /// Structural validation only; callers still need the private ledger proof.
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.source_sentence_id,
            self.session_id,
            self.activation_id,
            self.correction_generation,
            self.config_revision,
            self.privacy_revision,
        ])?;
        anchors(&self.document_anchor, &self.cursor_anchor)?;
        L3ProviderResponse {
            schema_version: self.schema_version,
            correction_kind: self.correction_kind,
            expected_utf8_digest: self.expected_utf8_digest,
            replacement_text: self.replacement_text.clone(),
            edits: self.edits.clone(),
        }
        .validate_against(&self.expected_text)
    }
}
impl L3ValidationContext {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.source_sentence_id,
            self.session_id,
            self.activation_id,
            self.correction_generation,
            self.config_revision,
            self.privacy_revision,
        ])?;
        self.host.range_proof.validate()?;
        if self.ledger_state != L3TransactionState::Pending
            || self.transaction_id.is_some()
            || !self.host.platform_atomic_replace_ready
        {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
}
impl ProducedSpanProof {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.sentence_id,
            self.session_id,
            self.activation_id,
            self.correction_generation,
        ])?;
        component_ids(&self.component_span_ids)?;
        anchors(&self.document_anchor, &self.cursor_anchor)?;
        let host = &self.host_range_proof;
        host.validate()?;
        if host.source_sentence_id != self.sentence_id
            || host.utf16_range != self.utf16_range
            || host.expected_text != self.expected_text
            || host.expected_utf8_digest != self.expected_utf8_digest
            || !host
                .pre_write_document_anchor
                .same_target(&self.document_anchor)
            || !compatible_cursor_move(
                &self.cursor_anchor,
                &host.pre_write_cursor_anchor,
                self.utf16_range,
            )
        {
            return Err(TrackBCError::Proof);
        }
        exact_text(
            &self.expected_text,
            self.expected_utf8_digest,
            self.utf16_range,
        )
    }
}
/// 唯一纯结果校验器，不调用平台、不授予状态修改权限。
/// ledger.validate_result 合并当前状态并保存其输出，mark_replaced 才能消费回执。
pub fn validate_l3_result(
    result: L3CorrectionResult,
    proof: &ProducedSpanProof,
    current: &L3ValidationContext,
) -> Result<ValidatedL3Correction, TrackBCError> {
    result.validate()?;
    proof.validate()?;
    current.validate()?;
    if result.source_sentence_id != proof.sentence_id
        || current.source_sentence_id != proof.sentence_id
        || result.session_id != proof.session_id
        || current.session_id != proof.session_id
        || result.activation_id != proof.activation_id
        || current.activation_id != proof.activation_id
        || result.correction_generation != proof.correction_generation
        || current.correction_generation != proof.correction_generation
        || result.config_revision != current.config_revision
        || result.privacy_revision != current.privacy_revision
        || result.expected_text != proof.expected_text
        || result.expected_utf8_digest != proof.expected_utf8_digest
        || current.host.range_proof != proof.host_range_proof
        || !result.document_anchor.same_target(&proof.document_anchor)
        || !compatible_cursor_move(
            &result.cursor_anchor,
            &proof.host_range_proof.pre_write_cursor_anchor,
            proof.utf16_range,
        )
    {
        return Err(TrackBCError::Proof);
    }
    Ok(ValidatedL3Correction {
        source_sentence_id: result.source_sentence_id,
        session_id: result.session_id,
        activation_id: result.activation_id,
        correction_generation: result.correction_generation,
        expected_text: result.expected_text,
        replacement_text: result.replacement_text,
        expected_utf8_digest: result.expected_utf8_digest,
        edits: result.edits,
        proof: proof.clone(),
        pre_write_cursor_anchor: proof.host_range_proof.pre_write_cursor_anchor.clone(),
        pre_write_document_anchor: proof.host_range_proof.pre_write_document_anchor.clone(),
    })
}
impl ValidatedL3Correction {
    pub fn atomic_request(&self) -> AtomicReplaceRequest {
        AtomicReplaceRequest {
            source_sentence_id: self.source_sentence_id,
            session_id: self.session_id,
            activation_id: self.activation_id,
            utf16_range: self.proof.utf16_range,
            expected_text: self.expected_text.clone(),
            expected_utf8_digest: self.expected_utf8_digest,
            replacement_text: self.replacement_text.clone(),
            correction_generation: self.correction_generation,
            pre_write_cursor_anchor: self.pre_write_cursor_anchor.clone(),
            pre_write_document_anchor: self.pre_write_document_anchor.clone(),
        }
    }
    pub fn edits(&self) -> &[LocalEdit] {
        &self.edits
    }
}
impl HostReadbackWindow {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.session_id,
            self.activation_id,
            self.capability_revision,
        ])?;
        anchors(&self.document_anchor, &self.cursor_anchor)?;
        exact_text(
            &self.window_text,
            self.window_utf8_digest,
            self.window_range,
        )?;
        if self.cursor_anchor.utf16_offset < self.window_range.start
            || self.cursor_anchor.utf16_offset > self.window_range.end
        {
            return Err(TrackBCError::Anchor);
        }
        Ok(())
    }
}
impl HostRangeProof {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[self.source_sentence_id, self.capability_revision])?;
        anchors(
            &self.pre_write_document_anchor,
            &self.pre_write_cursor_anchor,
        )?;
        if !cursor_outside(&self.pre_write_cursor_anchor, self.utf16_range) {
            return Err(TrackBCError::Anchor);
        }
        exact_text(
            &self.expected_text,
            self.expected_utf8_digest,
            self.utf16_range,
        )
    }
}
impl AtomicReplaceRequest {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.source_sentence_id,
            self.session_id,
            self.activation_id,
            self.correction_generation,
        ])?;
        anchors(
            &self.pre_write_document_anchor,
            &self.pre_write_cursor_anchor,
        )?;
        exact_text(
            &self.expected_text,
            self.expected_utf8_digest,
            self.utf16_range,
        )?;
        validate_sentence(&self.replacement_text)?;
        if !cursor_outside(&self.pre_write_cursor_anchor, self.utf16_range)
            || self.expected_text == self.replacement_text
            || self.replacement_text.encode_utf16().count()
                != self.expected_text.encode_utf16().count()
            || self.replacement_text.chars().count() != self.expected_text.chars().count()
        {
            return Err(TrackBCError::Span);
        }
        Ok(())
    }
}
impl AtomicReplaceReceipt {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.transaction_id,
            self.source_sentence_id,
            self.session_id,
            self.activation_id,
            self.correction_generation,
        ])?;
        anchors(
            &self.pre_write_document_anchor,
            &self.pre_write_cursor_anchor,
        )?;
        anchors(&self.new_document_anchor, &self.new_cursor_anchor)?;
        exact_text(&self.new_text, self.new_utf8_digest, self.new_utf16_range)?;
        exact_text(&self.old_text, self.old_utf8_digest, self.old_utf16_range)?;
        if !self.host_succeeded
            || self.old_utf8_digest != digest(self.old_text.as_bytes())
            || self.old_text == self.new_text
            || self.old_text.encode_utf16().count() != self.new_text.encode_utf16().count()
            || self.old_text.chars().count() != self.new_text.chars().count()
            || self.pre_write_document_anchor.document_id != self.new_document_anchor.document_id
            || self.old_utf16_range != self.new_utf16_range
            || !cursor_outside(&self.pre_write_cursor_anchor, self.old_utf16_range)
            || !legal_text_boundary(
                &self.new_cursor_anchor,
                self.new_utf16_range,
                &self.new_text,
            )
        {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
    pub fn validate_against(&self, request: &AtomicReplaceRequest) -> Result<(), TrackBCError> {
        self.validate()?;
        request.validate()?;
        if self.source_sentence_id != request.source_sentence_id
            || self.session_id != request.session_id
            || self.activation_id != request.activation_id
            || self.correction_generation != request.correction_generation
            || self.old_text != request.expected_text
            || self.new_text != request.replacement_text
            || self.old_utf8_digest != request.expected_utf8_digest
            || self.old_utf16_range != request.utf16_range
            || self.new_utf16_range != request.utf16_range
            || self.pre_write_cursor_anchor != request.pre_write_cursor_anchor
            || self.pre_write_document_anchor != request.pre_write_document_anchor
        {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
}
impl L3TransactionReceipt {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        component_ids(&self.component_span_ids)?;
        let request = AtomicReplaceRequest {
            source_sentence_id: self.source_sentence_id,
            session_id: self.session_id,
            activation_id: self.activation_id,
            utf16_range: self.expected_utf16_range,
            expected_text: self.expected_text.clone(),
            expected_utf8_digest: self.expected_utf8_digest,
            replacement_text: self.replacement_text.clone(),
            correction_generation: self.correction_generation,
            pre_write_cursor_anchor: self.atomic_receipt.pre_write_cursor_anchor.clone(),
            pre_write_document_anchor: self.atomic_receipt.pre_write_document_anchor.clone(),
        };
        self.atomic_receipt.validate_against(&request)?;
        if self.transaction_id != self.atomic_receipt.transaction_id
            || self.replacement_utf8_digest != self.atomic_receipt.new_utf8_digest
            || self.replacement_utf16_range != self.atomic_receipt.new_utf16_range
            || self.cursor_anchor != self.atomic_receipt.new_cursor_anchor
            || self.document_anchor != self.atomic_receipt.new_document_anchor
        {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
}
impl L3UndoContext {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        nonzero(&[
            self.session_id,
            self.activation_id,
            self.source_sentence_id,
            self.current_correction_generation,
            self.latest_transaction_id.unwrap_or(0),
        ])?;
        anchors(&self.current_document, &self.current_cursor)?;
        exact_text(
            &self.current_text,
            self.current_utf8_digest,
            self.current_utf16_range,
        )
    }
    pub fn validate_against(&self, receipt: &L3TransactionReceipt) -> Result<(), L3UndoError> {
        if receipt.state == L3TransactionState::Undone {
            return Err(L3UndoError::AlreadyUndone);
        }
        if self.latest_transaction_id != Some(receipt.transaction_id) {
            return Err(L3UndoError::NotLatest);
        }
        if self.new_input_overlaps {
            return Err(L3UndoError::NewInputOverlaps);
        }
        if !receipt.atomic_receipt.host_succeeded {
            return Err(L3UndoError::HostFailure);
        }
        receipt
            .validate()
            .map_err(|_| L3UndoError::DigestMismatch)?;
        if receipt.state != L3TransactionState::Applied
            || self.source_sentence_id != receipt.source_sentence_id
            || self.session_id != receipt.session_id
            || self.activation_id != receipt.activation_id
            || self.current_correction_generation != receipt.correction_generation
            || self.current_utf16_range != receipt.replacement_utf16_range
            || self.original_utf16_range != receipt.atomic_receipt.old_utf16_range
            || self.current_cursor != receipt.cursor_anchor
            || !self.current_document.same_target(&receipt.document_anchor)
        {
            return Err(L3UndoError::StaleAnchor);
        }
        self.validate().map_err(|_| L3UndoError::DigestMismatch)?;
        if self.current_text != receipt.replacement_text
            || self.current_utf8_digest != receipt.replacement_utf8_digest
            || self.original_text != receipt.atomic_receipt.old_text
            || self.original_utf8_digest != receipt.atomic_receipt.old_utf8_digest
        {
            return Err(L3UndoError::DigestMismatch);
        }
        Ok(())
    }
}
impl UndoReceipt {
    pub fn validate(&self) -> Result<(), L3UndoError> {
        let original = &self.atomic_receipt;
        let undo = &self.undo_atomic_receipt;
        if !original.host_succeeded || !undo.host_succeeded {
            return Err(L3UndoError::HostFailure);
        }
        original
            .validate()
            .map_err(|_| L3UndoError::DigestMismatch)?;
        undo.validate().map_err(|_| L3UndoError::DigestMismatch)?;
        exact_text(
            &self.restored_text,
            self.restored_utf8_digest,
            self.restored_utf16_range,
        )
        .map_err(|_| L3UndoError::DigestMismatch)?;
        if self.transaction_id == 0
            || self.transaction_id != original.transaction_id
            || undo.transaction_id != original.transaction_id
            || self.ledger_state != L3TransactionState::Undone
            || self.restored_correction_generation != original.correction_generation
            || undo.correction_generation != original.correction_generation
            || undo.source_sentence_id != original.source_sentence_id
            || undo.session_id != original.session_id
            || undo.activation_id != original.activation_id
            || undo.pre_write_cursor_anchor != original.new_cursor_anchor
            || !undo
                .pre_write_document_anchor
                .same_target(&original.new_document_anchor)
        {
            return Err(L3UndoError::StaleAnchor);
        }
        if self.restored_text != original.old_text
            || self.restored_utf8_digest != original.old_utf8_digest
            || self.restored_utf16_range != original.old_utf16_range
            || undo.old_text != original.new_text
            || undo.old_utf8_digest != original.new_utf8_digest
            || undo.old_utf16_range != original.new_utf16_range
            || undo.new_text != self.restored_text
            || undo.new_utf8_digest != self.restored_utf8_digest
            || undo.new_utf16_range != self.restored_utf16_range
        {
            return Err(L3UndoError::DigestMismatch);
        }
        Ok(())
    }
}
/// Empty selection at either target edge is compatible. Interior cursors and
/// moves from one side across the whole sentence are not. Offsets outside the
/// proven text are platform boundary assertions, not document-length guesses.
fn legal_text_boundary(cursor: &CursorAnchor, range: Utf16Range, text: &str) -> bool {
    if cursor.utf16_offset < range.start || cursor.utf16_offset > range.end {
        // Only the host can attest boundaries outside the exact readback.
        return cursor.selection_empty;
    }
    let relative = cursor.utf16_offset - range.start;
    let mut offset = 0;
    for c in text.chars() {
        if offset == relative {
            return cursor.selection_empty;
        }
        offset += c.len_utf16() as u64;
    }
    cursor.selection_empty && offset == relative
}
fn cursor_outside(cursor: &CursorAnchor, range: Utf16Range) -> bool {
    range.start < range.end
        && cursor.selection_empty
        && (cursor.utf16_offset <= range.start || cursor.utf16_offset >= range.end)
}
pub(crate) fn compatible_cursor_move(
    from: &CursorAnchor,
    to: &CursorAnchor,
    range: Utf16Range,
) -> bool {
    cursor_outside(from, range)
        && cursor_outside(to, range)
        && from.document_id == to.document_id
        && ((from.utf16_offset <= range.start && to.utf16_offset <= range.start)
            || (from.utf16_offset >= range.end && to.utf16_offset >= range.end))
}
fn nonzero(ids: &[u64]) -> Result<(), TrackBCError> {
    if ids.contains(&0) {
        return Err(TrackBCError::Identity);
    }
    Ok(())
}
fn component_ids(ids: &[u64]) -> Result<(), TrackBCError> {
    if ids.is_empty() || ids.len() > LEDGER_MAX_SPANS {
        return Err(TrackBCError::Budget);
    }
    nonzero(ids)?;
    for (index, id) in ids.iter().enumerate() {
        if ids.get(..index).is_some_and(|prefix| prefix.contains(id)) {
            return Err(TrackBCError::Duplicate);
        }
    }
    Ok(())
}
fn anchors(document: &DocumentAnchor, cursor: &CursorAnchor) -> Result<(), TrackBCError> {
    if !cursor.valid_for(document) {
        return Err(TrackBCError::Anchor);
    }
    Ok(())
}
fn exact_text(text: &str, fingerprint: Digest, range: Utf16Range) -> Result<(), TrackBCError> {
    validate_sentence(text)?;
    if fingerprint != digest(text.as_bytes())
        || range.length() != Some(text.encode_utf16().count() as u64)
    {
        return Err(TrackBCError::Proof);
    }
    Ok(())
}
