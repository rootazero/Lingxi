//! 自动 L3 只从真实上屏后的 canonical 句界建立本地绑定；不复用 explicit Rewrite。
use super::*;
use crate::l3_contract::{CorrectionKind, L3ProviderRequest, L3ProviderResponse, L3ProviderScope};
use crate::l3_host_records::{L3CorrectionResult, L3HostSnapshot, L3RequestBinding};
use crate::l3_host_records::{L3TransactionState, ProducedSentence};
use crate::produced_span_ledger::ObservedSuccessfulCommit;
use crate::produced_span_ledger::{L3Admission, LedgerError};
use crate::scheduler::{L3AutoEffect, L3AutoProviderMode};

impl AiRuntime {
    pub fn configure_l3_auto(
        &mut self,
        admission: L3Admission,
        mode: L3AutoProviderMode,
    ) -> Vec<SchedulerEffect> {
        let effects = if self.produced_spans.admission() != admission || self.l3_auto_mode != mode {
            self.invalidate_l3_auto()
        } else {
            vec![]
        };
        self.produced_spans.update_admission(admission);
        self.l3_auto_mode = mode;
        effects
    }
    pub fn invalidate_l3_auto(&mut self) -> Vec<SchedulerEffect> {
        self.produced_spans.invalidate_all();
        self.scheduler.cancel_l3_auto()
    }
    pub fn observe_l3_commit(
        &mut self,
        commit: ObservedSuccessfulCommit,
        now: u64,
    ) -> Result<Vec<SchedulerEffect>, LedgerError> {
        let sentence = self.produced_spans.record_observed_success(commit)?;
        Ok(sentence.map_or_else(Vec::new, |s| self.enqueue_l3_sentence(s, now)))
    }
    fn enqueue_l3_sentence(&mut self, s: ProducedSentence, now: u64) -> Vec<SchedulerEffect> {
        let admission = self.produced_spans.admission();
        if !admission.allowed() || self.privacy_context.secure_input {
            return vec![];
        }
        // 本地模式没有对应的 `LocalAuto` provider 契约：既不得借用
        // `cloud-l3-auto-v1:produced-sentence` 的 wire 许可，也不得静默升级为云端请求。
        // fail-closed：不排程、不形成任何 Request；L3 自动替换只在 Cloud 契约下成立。
        let L3AutoProviderMode::Cloud = self.l3_auto_mode else {
            return vec![];
        };
        let request = L3ProviderRequest {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_text: s.expected_text.clone(),
            expected_utf8_digest: s.expected_utf8_digest,
            sentence_length_scalars: s.expected_text.chars().count() as u32,
            // scope 只描述冻结的网络 wire；只有 Cloud 分支能到达此处。
            provider_scope: L3ProviderScope::CloudAuto,
        };
        if request.validate().is_err() {
            return vec![];
        }
        let binding = L3RequestBinding {
            source_sentence_id: s.sentence_id,
            session_id: s.session_id,
            activation_id: s.activation_id,
            correction_generation: s.correction_generation,
            config_revision: admission.config_revision,
            privacy_revision: admission.privacy_revision,
            utf16_range: s.utf16_range,
            expected_text: s.expected_text,
            expected_utf8_digest: s.expected_utf8_digest,
            cursor_anchor: s.cursor_anchor,
            document_anchor: s.document_anchor,
        };
        self.scheduler
            .schedule_l3_auto(binding, admission, self.l3_auto_mode, request, now)
    }
    fn l3_slot_current(&self) -> bool {
        self.scheduler.l3_auto_slot().is_some_and(|p| {
            self.produced_spans.admission().allowed()
                && p.admission == self.produced_spans.admission()
                && p.mode == self.l3_auto_mode
                && !self.privacy_context.secure_input
                && self.produced_spans.status(p.binding.source_sentence_id)
                    == L3TransactionState::Pending
                && self
                    .produced_spans
                    .correction_generation_for(p.binding.source_sentence_id)
                    == Some(p.binding.correction_generation)
        })
    }
    pub fn fire_l3_auto(&mut self, request_id: u64, now: u64) -> Vec<SchedulerEffect> {
        let Some(p) = self.scheduler.l3_auto_slot() else {
            return vec![];
        };
        if p.request_id != request_id || now < p.last_now_ms {
            return vec![];
        }
        if now >= p.deadline_ms || !self.l3_slot_current() {
            return self.invalidate_l3_auto();
        }
        self.scheduler.fire_l3_auto(request_id, now)
    }
    /// response 中没有绝对 range/proof；绑定只能取自 enqueue 时的 retained ledger。
    /// late/stale/duplicate callback 不更改 ledger，超时失效由独立 timer 负责。
    pub fn deliver_l3_auto(
        &mut self,
        request_id: u64,
        response: L3ProviderResponse,
        host: L3HostSnapshot,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        let Some(p) = self.scheduler.l3_auto_slot().cloned() else {
            return vec![];
        };
        if p.request_id != request_id
            || !p.issued
            || now < p.last_now_ms
            || now >= p.deadline_ms
            || !self.l3_slot_current()
        {
            return vec![];
        }
        let Ok(result) = L3CorrectionResult::bind(response, &p.binding) else {
            return vec![];
        };
        let Ok(validated) = self.produced_spans.validate_result(result, host) else {
            return vec![];
        };
        self.scheduler.consume_l3_auto(request_id);
        vec![SchedulerEffect::L3Auto(L3AutoEffect::AtomicReplace {
            request_id,
            request: Box::new(validated.atomic_request()),
        })]
    }
}
