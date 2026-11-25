#![forbid(unsafe_code)]

use crate::types::{OutputSnapshot, OutputSource, OutputSpan};
use ai::l3_contract::L3ProviderResponse;
use format::ai_contract::digest as contract_digest;
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_FIELD_SCOPE: AtomicU64 = AtomicU64::new(1);

/// Opaque evidence of an eligible span in one native output document.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OutputProof {
    field_scope: u64,
    host_epoch: u64,
    output_epoch: u64,
    revision: u64,
    start_utf16: u32,
    end_utf16: u32,
    original_digest: [u8; 32],
    document_digest: [u8; 32],
    source: OutputProofSource,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutputProofSource {
    L1Candidate,
    L1WithPunctuation,
}

impl OutputProof {
    pub fn field_scope(&self) -> u64 {
        self.field_scope
    }
    pub fn host_epoch(&self) -> u64 {
        self.host_epoch
    }
    pub fn output_epoch(&self) -> u64 {
        self.output_epoch
    }
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn start_utf16(&self) -> u32 {
        self.start_utf16
    }
    pub fn end_utf16(&self) -> u32 {
        self.end_utf16
    }
    pub fn original_digest(&self) -> [u8; 32] {
        self.original_digest
    }
    pub fn source(&self) -> OutputProofSource {
        self.source
    }
}

/// Exact latest L1 tail for a user-confirmed rewrite, not a sentence proof.
#[cfg(windows)]
#[derive(Clone, PartialEq, Eq)]
pub(crate) struct RewriteOutputProof(OutputProof);

#[cfg(windows)]
impl RewriteOutputProof {
    pub(crate) fn field_scope(&self) -> u64 {
        self.0.field_scope
    }

    pub(crate) fn revision(&self) -> u64 {
        self.0.revision
    }

    pub(crate) fn start_utf16(&self) -> u32 {
        self.0.start_utf16
    }

    pub(crate) fn end_utf16(&self) -> u32 {
        self.0.end_utf16
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OutputCorrectionPreview {
    proof: OutputProof,
    response: L3ProviderResponse,
    expected_text: String,
    replacement_text: String,
}

impl OutputCorrectionPreview {
    pub fn expected_text(&self) -> &str {
        &self.expected_text
    }

    pub fn replacement_text(&self) -> &str {
        &self.replacement_text
    }

    pub fn revision(&self) -> u64 {
        self.proof.revision
    }

    pub fn range_utf16(&self) -> (u32, u32) {
        (self.proof.start_utf16, self.proof.end_utf16)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutputCorrectionError {
    NoEligibleProof,
    InvalidResponse,
    Suppressed,
    StalePreview,
    CapacityExhausted,
}

#[derive(Clone)]
enum UndoRecord {
    Append {
        byte_len: usize,
        utf16_len: u32,
        spans_len: usize,
    },
    #[cfg(windows)]
    Rewrite {
        text: String,
        spans: Vec<OutputSpan>,
        utf16_len: u32,
    },
    Correction {
        text: String,
        spans: Vec<OutputSpan>,
        utf16_len: u32,
        proof: OutputProof,
        original_text: String,
        replacement_text: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct SuppressedCorrection {
    field_scope: u64,
    document_digest: [u8; 32],
    original_text: String,
    replacement_text: String,
}

pub(crate) struct OutputDocument {
    text: String,
    revision: u64,
    digest: [u8; 32],
    spans: Vec<OutputSpan>,
    undo: Option<UndoRecord>,
    utf16_len: u32,
    next_receipt: u64,
    field_scope: u64,
    proof: Option<OutputProof>,
    #[cfg(windows)]
    rewrite_proof: Option<RewriteOutputProof>,
    suppressed_correction: Option<SuppressedCorrection>,
}

pub(crate) struct OutputReceipt {
    pub(crate) id: u64,
    pub(crate) field_scope: u64,
    start: u32,
    end: u32,
    revision: u64,
    digest: [u8; 32],
}

impl Default for OutputDocument {
    fn default() -> Self {
        Self {
            text: String::new(),
            revision: 0,
            digest: Sha256::digest([]).into(),
            spans: Vec::new(),
            undo: None,
            utf16_len: 0,
            next_receipt: 1,
            proof: None,
            #[cfg(windows)]
            rewrite_proof: None,
            field_scope: NEXT_FIELD_SCOPE
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
                .unwrap_or(0),
            suppressed_correction: None,
        }
    }
}

const MAX_SENTENCE_BYTES: usize = 4096;

impl OutputDocument {
    pub(crate) fn trailing_character(&self) -> Option<char> {
        self.text.chars().next_back()
    }

    pub(crate) fn snapshot(&self) -> OutputSnapshot {
        OutputSnapshot {
            text: self.text.clone(),
            revision: self.revision,
            digest: self.digest,
            utf16_len: self.utf16_len,
            can_undo: self.undo.is_some(),
            spans: self.spans.clone(),
        }
    }

    pub(crate) fn append(
        &mut self,
        text: &str,
        source: OutputSource,
        trusted: bool,
        engine_epoch: u64,
        generation: Option<u64>,
        output_epoch: u64,
    ) -> Option<OutputReceipt> {
        if text.is_empty() {
            return None;
        }
        let added = u32::try_from(text.encode_utf16().count()).ok()?;
        let end = self.utf16_len.checked_add(added)?;
        let revision = self.revision.checked_add(1)?;
        let next_receipt = self.next_receipt.checked_add(1)?;
        if !trusted {
            self.invalidate();
        } else if source == OutputSource::L1Candidate {
            self.suppressed_correction = None;
        }
        let proof_start = match (trusted, source) {
            (true, OutputSource::L1Candidate) => self
                .complete_sentence_start(text.len(), engine_epoch)
                .map(|(byte, utf16)| (byte, utf16, OutputProofSource::L1Candidate)),
            (true, OutputSource::Punctuation) => self
                .proof
                .as_ref()
                .and_then(|proof| self.punctuation_proof_start(proof, engine_epoch)),
            _ => None,
        };
        #[cfg(windows)]
        let rewrite_start = match (trusted, source) {
            (true, OutputSource::L1Candidate) => Some((
                self.text.len(),
                self.utf16_len,
                OutputProofSource::L1Candidate,
            )),
            (true, OutputSource::Punctuation) => self
                .rewrite_proof
                .as_ref()
                .and_then(|proof| self.punctuation_proof_start(&proof.0, engine_epoch)),
            _ => None,
        };
        self.revoke_proof();
        self.undo = Some(UndoRecord::Append {
            byte_len: self.text.len(),
            utf16_len: self.utf16_len,
            spans_len: self.spans.len(),
        });
        let start = self.utf16_len;
        self.text.push_str(text);
        self.utf16_len = end;
        self.revision = revision;
        self.digest = Sha256::digest(self.text.as_bytes()).into();
        self.spans.push(OutputSpan {
            start_utf16: start,
            end_utf16: end,
            source,
            trusted,
            engine_epoch,
            generation,
        });
        let receipt = OutputReceipt {
            id: self.next_receipt,
            field_scope: self.field_scope,
            start,
            end,
            revision,
            digest: self.digest,
        };
        self.next_receipt = next_receipt;
        if self.field_scope != 0 && self.readback(&receipt, text) {
            self.proof = proof_start
                .filter(|&(byte, _, _)| {
                    let original = &self.text[byte..];
                    original.len() <= MAX_SENTENCE_BYTES
                        && !original.chars().rev().skip(1).any(is_sentence_end)
                })
                .map(|start| self.prove_tail(start, engine_epoch, output_epoch));
            #[cfg(windows)]
            {
                self.rewrite_proof = rewrite_start
                    .filter(|&(byte, _, _)| self.text.len() - byte <= crate::rewrite::TEXT_LIMIT)
                    .map(|start| {
                        RewriteOutputProof(self.prove_tail(start, engine_epoch, output_epoch))
                    });
            }
        }
        Some(receipt)
    }

    // Input advances the admission epoch before punctuation; only the new append
    // can renew evidence for the still-eligible, unchanged range.
    fn punctuation_proof_start(
        &self,
        proof: &OutputProof,
        engine_epoch: u64,
    ) -> Option<(usize, u32, OutputProofSource)> {
        if proof.field_scope != self.field_scope
            || proof.host_epoch != engine_epoch
            || proof.revision != self.revision
            || proof.document_digest != self.digest
            || proof.end_utf16 != self.utf16_len
        {
            return None;
        }
        Some((
            self.byte_offset(proof.start_utf16)?,
            proof.start_utf16,
            OutputProofSource::L1WithPunctuation,
        ))
    }

    fn prove_tail(
        &self,
        (byte, start_utf16, source): (usize, u32, OutputProofSource),
        host_epoch: u64,
        output_epoch: u64,
    ) -> OutputProof {
        OutputProof {
            field_scope: self.field_scope,
            host_epoch,
            output_epoch,
            revision: self.revision,
            start_utf16,
            end_utf16: self.utf16_len,
            original_digest: Sha256::digest(self.text[byte..].as_bytes()).into(),
            document_digest: self.digest,
            source,
        }
    }

    pub(crate) fn readback(&self, receipt: &OutputReceipt, expected: &str) -> bool {
        if receipt.field_scope == 0
            || receipt.field_scope != self.field_scope
            || receipt.revision != self.revision
            || receipt.digest != self.digest
        {
            return false;
        }
        let Some(start) = self.byte_offset(receipt.start) else {
            return false;
        };
        let Some(end) = self.byte_offset(receipt.end) else {
            return false;
        };
        self.text.get(start..end) == Some(expected)
    }

    pub(crate) fn prepare_correction(
        &self,
        response: &L3ProviderResponse,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Result<OutputCorrectionPreview, OutputCorrectionError> {
        if self.correction_is_suppressed(response) {
            return Err(OutputCorrectionError::Suppressed);
        }
        let proof = self
            .proof(host_epoch, output_epoch)
            .filter(|proof| proof.end_utf16 == self.utf16_len)
            .ok_or(OutputCorrectionError::NoEligibleProof)?;
        let expected_text = self
            .read_proof(&proof, host_epoch, output_epoch)
            .ok_or(OutputCorrectionError::NoEligibleProof)?
            .to_owned();
        response
            .validate_against(&expected_text)
            .map_err(|_| OutputCorrectionError::InvalidResponse)?;
        Ok(OutputCorrectionPreview {
            proof,
            response: response.clone(),
            expected_text,
            replacement_text: response.replacement_text.clone(),
        })
    }

    pub(crate) fn apply_correction(
        &mut self,
        preview: &OutputCorrectionPreview,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Result<(), OutputCorrectionError> {
        let current = self
            .proof(host_epoch, output_epoch)
            .ok_or(OutputCorrectionError::StalePreview)?;
        if current != preview.proof || current.end_utf16 != self.utf16_len {
            return Err(OutputCorrectionError::StalePreview);
        }
        let original_text = self
            .read_proof(&current, host_epoch, output_epoch)
            .ok_or(OutputCorrectionError::StalePreview)?
            .to_owned();
        if original_text != preview.expected_text
            || preview.response.replacement_text != preview.replacement_text
            || preview.response.validate_against(&original_text).is_err()
            || self.correction_is_suppressed(&preview.response)
        {
            return Err(OutputCorrectionError::StalePreview);
        }
        let start_byte = self
            .byte_offset(current.start_utf16)
            .ok_or(OutputCorrectionError::StalePreview)?;
        let end_byte = self
            .byte_offset(current.end_utf16)
            .ok_or(OutputCorrectionError::StalePreview)?;
        if self.spans.iter().any(|span| {
            span.start_utf16 < current.start_utf16 && span.end_utf16 > current.start_utf16
        }) {
            return Err(OutputCorrectionError::StalePreview);
        }
        let mut text = String::with_capacity(
            self.text
                .len()
                .saturating_sub(end_byte - start_byte)
                .saturating_add(preview.replacement_text.len()),
        );
        text.push_str(&self.text[..start_byte]);
        text.push_str(&preview.replacement_text);
        text.push_str(&self.text[end_byte..]);
        let utf16_len = u32::try_from(text.encode_utf16().count())
            .map_err(|_| OutputCorrectionError::CapacityExhausted)?;
        let revision = self
            .revision
            .checked_add(1)
            .ok_or(OutputCorrectionError::CapacityExhausted)?;
        let spans: Vec<OutputSpan> = self
            .spans
            .iter()
            .filter(|span| span.end_utf16 <= current.start_utf16)
            .cloned()
            .collect();
        let mut spans = spans;
        spans.push(OutputSpan {
            start_utf16: current.start_utf16,
            end_utf16: utf16_len,
            source: OutputSource::Correction,
            trusted: false,
            engine_epoch: current.host_epoch,
            generation: None,
        });
        let current_start = current.start_utf16;
        let previous_undo = self.undo.clone();
        let previous_proof = self.proof.clone();
        self.undo = Some(UndoRecord::Correction {
            text: std::mem::replace(&mut self.text, text),
            spans: std::mem::replace(&mut self.spans, spans),
            utf16_len: self.utf16_len,
            proof: current,
            original_text,
            replacement_text: preview.replacement_text.clone(),
        });
        self.utf16_len = utf16_len;
        self.revision = revision;
        self.digest = Sha256::digest(self.text.as_bytes()).into();
        self.proof = None;
        let replacement_end = self
            .byte_offset(
                current_start
                    .saturating_add(preview.replacement_text.encode_utf16().count() as u32),
            )
            .ok_or(OutputCorrectionError::StalePreview)?;
        if self.text.get(start_byte..replacement_end) != Some(preview.replacement_text.as_str()) {
            if let Some(UndoRecord::Correction {
                text,
                spans,
                utf16_len,
                ..
            }) = self.undo.take()
            {
                self.text = text;
                self.spans = spans;
                self.utf16_len = utf16_len;
                self.revision = self.revision.saturating_sub(1);
                self.digest = Sha256::digest(self.text.as_bytes()).into();
                self.undo = previous_undo;
                self.proof = previous_proof;
            }
            return Err(OutputCorrectionError::StalePreview);
        }
        self.revoke_proof();
        Ok(())
    }

    /// Full explicit replacement of the latest proven L1 tail. Unlike a
    /// typo correction this never creates suppression or reusable L3 evidence.
    #[cfg(windows)]
    pub(crate) fn apply_rewrite(
        &mut self,
        proof: &RewriteOutputProof,
        expected: &str,
        replacement: &str,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Result<(), OutputCorrectionError> {
        if self.read_rewrite_proof(proof, host_epoch, output_epoch) != Some(expected)
            || replacement.is_empty()
            || replacement == expected
        {
            return Err(OutputCorrectionError::StalePreview);
        }
        let start_utf16 = proof.start_utf16();
        let start = self
            .byte_offset(start_utf16)
            .ok_or(OutputCorrectionError::StalePreview)?;
        if self
            .spans
            .iter()
            .any(|span| span.start_utf16 < start_utf16 && span.end_utf16 > start_utf16)
        {
            return Err(OutputCorrectionError::StalePreview);
        }
        let mut text = self.text[..start].to_owned();
        text.push_str(replacement);
        let utf16_len = u32::try_from(text.encode_utf16().count())
            .map_err(|_| OutputCorrectionError::CapacityExhausted)?;
        let revision = self
            .revision
            .checked_add(1)
            .ok_or(OutputCorrectionError::CapacityExhausted)?;
        let mut spans: Vec<_> = self
            .spans
            .iter()
            .filter(|span| span.end_utf16 <= start_utf16)
            .cloned()
            .collect();
        // Keep the established UI source projection; request/transaction kinds are separate.
        spans.push(OutputSpan {
            start_utf16,
            end_utf16: utf16_len,
            source: OutputSource::Correction,
            trusted: false,
            engine_epoch: host_epoch,
            generation: None,
        });
        if text.get(start..) != Some(replacement) {
            return Err(OutputCorrectionError::StalePreview);
        }
        let previous_undo = self.undo.clone();
        let previous_proof = self.proof.clone();
        self.undo = Some(UndoRecord::Rewrite {
            text: std::mem::replace(&mut self.text, text),
            spans: std::mem::replace(&mut self.spans, spans),
            utf16_len: self.utf16_len,
        });
        self.utf16_len = utf16_len;
        self.revision = revision;
        self.digest = Sha256::digest(self.text.as_bytes()).into();
        self.proof = None;
        // Read back from the exact same model before returning success.
        if self.text.get(start..) != Some(replacement) {
            if let Some(UndoRecord::Rewrite {
                text,
                spans,
                utf16_len,
            }) = self.undo.take()
            {
                self.text = text;
                self.spans = spans;
                self.utf16_len = utf16_len;
                self.revision -= 1;
                self.digest = Sha256::digest(self.text.as_bytes()).into();
                self.undo = previous_undo;
                self.proof = previous_proof;
            }
            return Err(OutputCorrectionError::StalePreview);
        }
        self.revoke_proof();
        Ok(())
    }

    pub(crate) fn correction_is_suppressed(&self, response: &L3ProviderResponse) -> bool {
        let Some(suppressed) = self.suppressed_correction.as_ref() else {
            return false;
        };
        suppressed.field_scope == self.field_scope
            && suppressed.document_digest == self.digest
            && suppressed.original_text.as_bytes().len() <= 4096
            && response.expected_utf8_digest == contract_digest(suppressed.original_text.as_bytes())
            && response.replacement_text == suppressed.replacement_text
            && response.validate_against(&suppressed.original_text).is_ok()
    }

    pub(crate) fn proof(&self, host_epoch: u64, output_epoch: u64) -> Option<OutputProof> {
        let proof = self.proof.as_ref()?;
        self.read_proof(proof, host_epoch, output_epoch)?;
        Some(proof.clone())
    }

    pub(crate) fn read_proof(
        &self,
        proof: &OutputProof,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Option<&str> {
        if self.proof.as_ref() != Some(proof) {
            return None;
        }
        self.read_proven_tail(proof, host_epoch, output_epoch)
    }

    #[cfg(windows)]
    pub(crate) fn rewrite_proof(
        &self,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Option<RewriteOutputProof> {
        let proof = self.rewrite_proof.as_ref()?;
        self.read_rewrite_proof(proof, host_epoch, output_epoch)?;
        Some(proof.clone())
    }

    #[cfg(windows)]
    pub(crate) fn read_rewrite_proof(
        &self,
        proof: &RewriteOutputProof,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Option<&str> {
        if self.rewrite_proof.as_ref() != Some(proof) {
            return None;
        }
        self.read_proven_tail(&proof.0, host_epoch, output_epoch)
    }

    fn read_proven_tail(
        &self,
        proof: &OutputProof,
        host_epoch: u64,
        output_epoch: u64,
    ) -> Option<&str> {
        if proof.field_scope == 0
            || proof.field_scope != self.field_scope
            || proof.host_epoch != host_epoch
            || proof.output_epoch != output_epoch
            || proof.revision != self.revision
            || proof.document_digest != self.digest
            || proof.start_utf16 >= proof.end_utf16
        {
            return None;
        }
        let start = self.byte_offset(proof.start_utf16)?;
        if proof.end_utf16 != self.utf16_len {
            return None;
        }
        let original = self.text.get(start..)?;
        self.prefix_before_trusted_tail(proof.start_utf16, host_epoch)?;
        let digest: [u8; 32] = Sha256::digest(original.as_bytes()).into();
        (digest == proof.original_digest).then_some(original)
    }

    fn complete_sentence_start(
        &self,
        added_bytes: usize,
        engine_epoch: u64,
    ) -> Option<(usize, u32)> {
        let budget = MAX_SENTENCE_BYTES.checked_sub(added_bytes)?;
        let floor = self.text.len().saturating_sub(budget);
        let mut after_byte = self.text.len();
        let mut after_utf16 = self.utf16_len;
        for (byte, character) in self.text.char_indices().rev() {
            if after_byte < floor {
                return None;
            }
            if is_sentence_end(character) {
                // The separator must finish its own trusted span, not split one.
                let boundary_index = self
                    .spans
                    .partition_point(|span| span.end_utf16 < after_utf16);
                let boundary = self.spans.get(boundary_index)?;
                return (boundary.start_utf16 < after_utf16
                    && boundary.end_utf16 == after_utf16
                    && eligible_sentence_span(boundary, engine_epoch))
                .then_some((after_byte, after_utf16));
            }
            after_byte = byte;
            after_utf16 -= character.len_utf16() as u32;
        }
        if floor != 0 {
            return None;
        }
        self.prefix_before_trusted_tail(0, engine_epoch)?;
        Some((0, 0))
    }

    fn prefix_before_trusted_tail(&self, start: u32, engine_epoch: u64) -> Option<&[OutputSpan]> {
        let mut covered = self.utf16_len;
        let mut prefix = self.spans.as_slice();
        while covered > start {
            let (span, earlier) = prefix.split_last()?;
            if span.end_utf16 != covered
                || span.start_utf16 < start
                || !eligible_sentence_span(span, engine_epoch)
            {
                return None;
            }
            covered = span.start_utf16;
            prefix = earlier;
        }
        (covered == start).then_some(prefix)
    }

    pub(crate) fn revoke_proof(&mut self) {
        self.proof = None;
        #[cfg(windows)]
        {
            self.rewrite_proof = None;
        }
    }

    pub(crate) fn can_extend_l1(&self, engine_epoch: u64) -> bool {
        self.spans.last().is_some_and(|span| {
            span.trusted && span.engine_epoch == engine_epoch && span.end_utf16 == self.utf16_len
        })
    }

    pub(crate) fn invalidate(&mut self) {
        self.revoke_proof();
        for span in &mut self.spans {
            span.trusted = false;
        }
    }

    pub(crate) fn clear(&mut self) {
        self.invalidate();
        self.undo = None;
        if self.text.is_empty() {
            return;
        }
        let Some(revision) = self.revision.checked_add(1) else {
            return;
        };
        self.text.clear();
        self.spans.clear();
        self.utf16_len = 0;
        self.revision = revision;
        self.digest = Sha256::digest([]).into();
    }

    pub(crate) fn undo(&mut self, expected_revision: u64) -> bool {
        if expected_revision != self.revision {
            return false;
        }
        let Some(undo) = self.undo.clone() else {
            return false;
        };
        let Some(revision) = self.revision.checked_add(1) else {
            return false;
        };
        match undo {
            UndoRecord::Append {
                byte_len,
                utf16_len,
                spans_len,
            } => {
                if self.byte_offset(utf16_len) != Some(byte_len) {
                    return false;
                }
                self.text.truncate(byte_len);
                self.utf16_len = utf16_len;
                self.spans.truncate(spans_len);
            }
            #[cfg(windows)]
            UndoRecord::Rewrite {
                text,
                spans,
                utf16_len,
            } => {
                self.text = text;
                self.spans = spans;
                self.utf16_len = utf16_len;
            }
            UndoRecord::Correction {
                text,
                mut spans,
                utf16_len,
                proof,
                original_text,
                replacement_text,
            } => {
                self.text = text;
                self.spans = std::mem::take(&mut spans);
                self.utf16_len = utf16_len;
                self.suppressed_correction = Some(SuppressedCorrection {
                    field_scope: proof.field_scope,
                    document_digest: Sha256::digest(self.text.as_bytes()).into(),
                    original_text,
                    replacement_text,
                });
            }
        }
        self.undo = None;
        self.invalidate();
        self.revision = revision;
        self.digest = Sha256::digest(self.text.as_bytes()).into();
        true
    }

    fn byte_offset(&self, utf16: u32) -> Option<usize> {
        let mut offset = 0;
        for (byte, character) in self.text.char_indices() {
            if offset == utf16 {
                return Some(byte);
            }
            offset += character.len_utf16() as u32;
            if offset > utf16 {
                return None;
            }
        }
        (offset == utf16).then_some(self.text.len())
    }
}

fn is_sentence_end(character: char) -> bool {
    matches!(character, '。' | '！' | '？')
}

fn eligible_sentence_span(span: &OutputSpan, engine_epoch: u64) -> bool {
    span.trusted
        && span.engine_epoch == engine_epoch
        && matches!(
            span.source,
            OutputSource::L1Candidate | OutputSource::Punctuation
        )
}

#[cfg(test)]
mod tests {
    use crate::{ConfigStore, DesktopConfig, DesktopKey, HostPaths, ResourcePaths, WindowsHost};
    use std::path::Path;

    fn host(root: &Path) -> WindowsHost {
        WindowsHost::create(
            DesktopConfig::default(),
            HostPaths {
                resources: ResourcePaths::resolve_development(
                    &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
                )
                .unwrap(),
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        )
    }

    fn commit(host: &mut WindowsHost) {
        for text in ["n", "i", "h", "a", "o", "Space"] {
            host.process_key(DesktopKey {
                key: text.to_owned(),
                text: text.to_owned(),
                shift: false,
                ctrl: false,
                alt: false,
            });
        }
    }

    #[test]
    fn bounded_sentence_refuses_an_unbounded_left_prefix() {
        let mut output = super::OutputDocument::default();
        for _ in 0..=4096 {
            output
                .append(
                    "a",
                    crate::types::OutputSource::L1Candidate,
                    true,
                    7,
                    None,
                    11,
                )
                .unwrap();
        }
        assert!(output.proof(7, 11).is_none());
    }

    #[test]
    fn bounded_sentence_accepts_exact_byte_cap_after_multibyte_separator() {
        use super::{OutputDocument, MAX_SENTENCE_BYTES};
        use crate::types::OutputSource;

        let mut output = OutputDocument::default();
        output
            .append("前文", OutputSource::L1Candidate, true, 7, None, 11)
            .unwrap();
        output
            .append("。", OutputSource::Punctuation, true, 7, None, 11)
            .unwrap();
        let prefix = format!("😀{}", "a".repeat(MAX_SENTENCE_BYTES - "😀理".len()));
        output
            .append(&prefix, OutputSource::L1Candidate, true, 7, None, 11)
            .unwrap();
        output
            .append("理", OutputSource::L1Candidate, true, 7, None, 11)
            .unwrap();
        let proof = output.proof(7, 11).unwrap();
        assert_eq!(proof.start_utf16(), 3);
        assert_eq!(
            proof.end_utf16(),
            3 + prefix.encode_utf16().count() as u32 + 1
        );
        assert_eq!(
            output.read_proof(&proof, 7, 11),
            Some(format!("{prefix}理").as_str())
        );

        // The next lookup begins inside the four-byte character, not at a boundary.
        output
            .append("a", OutputSource::L1Candidate, true, 7, None, 11)
            .unwrap();
        assert!(output.proof(7, 11).is_none());
    }

    #[test]
    fn sentence_boundary_must_end_a_trusted_same_epoch_span() {
        use super::OutputDocument;
        use crate::types::OutputSource;

        for (prefix, trusted, epoch) in [
            ("前文。理", true, 7),
            ("前文。", false, 7),
            ("前文。", true, 6),
        ] {
            let mut output = OutputDocument::default();
            output
                .append(prefix, OutputSource::L1Candidate, trusted, epoch, None, 11)
                .unwrap();
            if prefix == "前文。理" {
                assert!(output.proof(7, 11).is_none());
            }
            output
                .append("里", OutputSource::L1Candidate, true, 7, None, 11)
                .unwrap();
            assert!(
                output.proof(7, 11).is_none(),
                "prefix {prefix}, trusted {trusted}, epoch {epoch}"
            );
        }
    }

    #[cfg(windows)]
    #[test]
    fn rewrite_tail_proof_is_not_automatic_sentence_authority_and_revokes_with_output() {
        use super::OutputDocument;
        use crate::types::OutputSource;

        let mut output = OutputDocument::default();
        output
            .append("😀", OutputSource::Direct, false, 7, None, 11)
            .unwrap();
        output
            .append("理", OutputSource::L1Candidate, true, 7, None, 11)
            .unwrap();
        assert!(output.proof(7, 11).is_none());
        let rewrite = output.rewrite_proof(7, 11).unwrap();
        assert_eq!(rewrite.start_utf16(), 2);
        assert_eq!(rewrite.end_utf16(), 3);
        assert_eq!(output.read_rewrite_proof(&rewrite, 7, 11), Some("理"));

        output.invalidate();
        assert!(output.read_rewrite_proof(&rewrite, 7, 11).is_none());
        assert!(output.rewrite_proof(7, 11).is_none());
    }

    #[test]
    fn real_owner_proof_refuses_other_buffers_and_changed_private_metadata() {
        let root =
            std::env::temp_dir().join(format!("lingxi-proof-metadata-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let mut first = host(&root.join("first"));
        let mut second = host(&root.join("second"));
        commit(&mut first);
        commit(&mut second);
        let proof = first.output_proof().expect("real static selection");
        let other = second.output_proof().unwrap();
        assert_eq!(first.output_snapshot().text, second.output_snapshot().text);
        assert_eq!(proof.start_utf16(), 0);
        assert_eq!(proof.end_utf16(), 2);
        assert_ne!(proof.field_scope(), other.field_scope());
        assert!(first.read_output_proof(&proof).is_some());
        assert!(second.read_output_proof(&proof).is_none());
        let mut invalid = Vec::new();
        let mut changed = proof.clone();
        changed.field_scope = other.field_scope;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.host_epoch += 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.output_epoch += 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.revision += 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.original_digest[0] ^= 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.document_digest[0] ^= 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.start_utf16 = 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.end_utf16 = 1;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.end_utf16 = u32::MAX;
        invalid.push(changed);
        let mut changed = proof.clone();
        changed.source = super::OutputProofSource::L1WithPunctuation;
        invalid.push(changed);
        for changed in invalid {
            assert!(first.read_output_proof(&changed).is_none());
            assert_eq!(first.output_proof(), Some(proof.clone()));
        }
        drop(first);
        drop(second);
        std::fs::remove_dir_all(root).unwrap();
    }
}
