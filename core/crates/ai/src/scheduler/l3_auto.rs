//! 既有唯一 Scheduler 内的自动 L3 槽位；无平台/网络/时钟，无第二个 owner。
use super::*;
use crate::l3_contract::L3ProviderRequest;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u32)]
pub enum L3AutoProviderMode {
    #[default]
    Local = 1,
    Cloud = 2,
}
use crate::l3_host_records::{AtomicReplaceRequest, HostRangeProof, L3RequestBinding};
use crate::produced_span_ledger::L3Admission;

/// Request carries the bounded host proof inline so scheduler effects stay allocation-free.
#[allow(clippy::large_enum_variant)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum L3AutoEffect {
    Wake {
        request_id: u64,
        due_ms: u64,
        deadline_ms: u64,
    },
    Request {
        request_id: u64,
        deadline_ms: u64,
        mode: L3AutoProviderMode,
        request: L3ProviderRequest,
        /// Rust-minted host-range proof (tag 123), separate from the Provider
        /// body. Swift only echoes it after a real host readback; it never
        /// regenerates digest/identity/revision.
        host_range_proof: HostRangeProof,
    },
    Cancel {
        request_id: u64,
    },
    AtomicReplace {
        request_id: u64,
        request: Box<AtomicReplaceRequest>,
    },
}
#[derive(Clone, Debug)]
pub(crate) struct L3AutoSlot {
    pub request_id: u64,
    pub binding: L3RequestBinding,
    pub admission: L3Admission,
    pub mode: L3AutoProviderMode,
    pub request: L3ProviderRequest,
    pub due_ms: u64,
    pub deadline_ms: u64,
    pub last_now_ms: u64,
    pub issued: bool,
}
impl Scheduler {
    pub(crate) fn schedule_l3_auto(
        &mut self,
        binding: L3RequestBinding,
        admission: L3Admission,
        mode: L3AutoProviderMode,
        request: L3ProviderRequest,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        let (debounce, total) = match mode {
            L3AutoProviderMode::Local => (100, 1600),
            L3AutoProviderMode::Cloud => (300, 8300),
        };
        let Some(deadline_ms) = now.checked_add(total) else {
            return vec![];
        };
        let mut effects = self.cancel_l3_auto();
        let request_id = self.take_request_id().get();
        let due_ms = now + debounce;
        self.l3_auto = Some(L3AutoSlot {
            request_id,
            binding,
            admission,
            mode,
            request,
            due_ms,
            deadline_ms,
            last_now_ms: now,
            issued: false,
        });
        effects.push(SchedulerEffect::L3Auto(L3AutoEffect::Wake {
            request_id,
            due_ms,
            deadline_ms,
        }));
        effects
    }
    pub(crate) fn l3_auto_slot(&self) -> Option<&L3AutoSlot> {
        self.l3_auto.as_ref()
    }
    pub(crate) fn fire_l3_auto(&mut self, id: u64, now: u64) -> Vec<SchedulerEffect> {
        let Some(p) = self.l3_auto.as_mut() else {
            return vec![];
        };
        if p.request_id != id || now < p.last_now_ms {
            return vec![];
        }
        if now >= p.deadline_ms {
            return self.cancel_l3_auto();
        }
        p.last_now_ms = now;
        if p.issued || now < p.due_ms {
            return vec![];
        }
        p.issued = true;
        let host_range_proof = HostRangeProof {
            source_sentence_id: p.binding.source_sentence_id,
            utf16_range: p.binding.utf16_range,
            expected_text: p.binding.expected_text.clone(),
            expected_utf8_digest: p.binding.expected_utf8_digest,
            pre_write_cursor_anchor: p.binding.cursor_anchor.clone(),
            pre_write_document_anchor: p.binding.document_anchor.clone(),
            capability_revision: p.admission.capability_revision,
        };
        vec![SchedulerEffect::L3Auto(L3AutoEffect::Request {
            request_id: id,
            deadline_ms: p.deadline_ms,
            mode: p.mode,
            request: p.request.clone(),
            host_range_proof,
        })]
    }
    pub(crate) fn consume_l3_auto(&mut self, id: u64) {
        if self.l3_auto.as_ref().is_some_and(|p| p.request_id == id) {
            self.l3_auto = None;
        }
    }
    pub(crate) fn cancel_l3_auto(&mut self) -> Vec<SchedulerEffect> {
        self.l3_auto
            .take()
            .map(|p| {
                SchedulerEffect::L3Auto(L3AutoEffect::Cancel {
                    request_id: p.request_id,
                })
            })
            .into_iter()
            .collect()
    }
}
