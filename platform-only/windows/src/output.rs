#![forbid(unsafe_code)]

use crate::types::{OutputSnapshot, OutputSource, OutputSpan};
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

pub(crate) struct OutputDocument {
    text: String,
    revision: u64,
    digest: [u8; 32],
    spans: Vec<OutputSpan>,
    undo: Option<(usize, u32, usize)>,
    utf16_len: u32,
    next_receipt: u64,
    field_scope: u64,
    proof: Option<OutputProof>,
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
        }
        let proof_start = match (trusted, source) {
            (true, OutputSource::L1Candidate) => {
                Some((self.utf16_len, OutputProofSource::L1Candidate))
            }
            // Input advances the admission epoch before punctuation; only this new
            // append can renew the proof of the still-eligible, unchanged range.
            (true, OutputSource::Punctuation) => self
                .proof
                .as_ref()
                .filter(|proof| {
                    proof.field_scope == self.field_scope
                        && proof.host_epoch == engine_epoch
                        && proof.revision == self.revision
                        && proof.document_digest == self.digest
                        && proof.end_utf16 == self.utf16_len
                })
                .map(|proof| (proof.start_utf16, OutputProofSource::L1WithPunctuation)),
            _ => None,
        };
        self.proof = None;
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
        if self.field_scope != 0 && self.readback(&receipt, text) {
            if let Some((start_utf16, source)) = proof_start {
                let start_byte = self.byte_offset(start_utf16)?;
                let original = self.text.get(start_byte..)?;
                self.proof = Some(OutputProof {
                    field_scope: self.field_scope,
                    host_epoch: engine_epoch,
                    output_epoch,
                    revision,
                    start_utf16,
                    end_utf16: end,
                    original_digest: Sha256::digest(original.as_bytes()).into(),
                    document_digest: self.digest,
                    source,
                });
            }
        }
        Some(receipt)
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
        if self.proof.as_ref() != Some(proof)
            || proof.field_scope == 0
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
        let end = self.byte_offset(proof.end_utf16)?;
        let original = self.text.get(start..end)?;
        let digest: [u8; 32] = Sha256::digest(original.as_bytes()).into();
        (digest == proof.original_digest).then_some(original)
    }

    pub(crate) fn revoke_proof(&mut self) {
        self.proof = None;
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
        for text in ["😀", "n", "i", "h", "a", "o", "Space"] {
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
        assert_eq!(proof.start_utf16(), 2);
        assert_eq!(proof.end_utf16(), 4);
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
        changed.end_utf16 = 3;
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
