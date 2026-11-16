#![forbid(unsafe_code)]

use crate::types::{OutputSnapshot, OutputSource, OutputSpan};
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_FIELD_SCOPE: AtomicU64 = AtomicU64::new(1);

pub(crate) struct OutputDocument {
    text: String,
    revision: u64,
    digest: [u8; 32],
    spans: Vec<OutputSpan>,
    undo: Option<(usize, u32, usize)>,
    utf16_len: u32,
    next_receipt: u64,
    field_scope: u64,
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
            field_scope: NEXT_FIELD_SCOPE
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
                .unwrap_or(0),
        }
    }
}

impl OutputDocument {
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
        }
        self.undo = Some((self.text.len(), self.utf16_len, self.spans.len()));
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
        Some(receipt)
    }

    pub(crate) fn readback(&self, receipt: &OutputReceipt, expected: &str) -> bool {
        if receipt.revision != self.revision || receipt.digest != self.digest {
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

    pub(crate) fn can_extend_l1(&self, engine_epoch: u64) -> bool {
        self.spans.last().is_some_and(|span| {
            span.trusted && span.engine_epoch == engine_epoch && span.end_utf16 == self.utf16_len
        })
    }

    pub(crate) fn invalidate(&mut self) {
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
        let Some((bytes, utf16, spans)) = self.undo else {
            return false;
        };
        let Some(revision) = self.revision.checked_add(1) else {
            return false;
        };
        if self.byte_offset(utf16) != Some(bytes) {
            return false;
        }
        self.text.truncate(bytes);
        self.utf16_len = utf16;
        self.spans.truncate(spans);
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
