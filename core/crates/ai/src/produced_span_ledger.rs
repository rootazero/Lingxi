//! Rust 唯一自产句账本。宿主只提交快照/回执，不提交 sentence/proof 或绝对写入权限。
//! 本模块不调度、不调用平台；接线未具备全部能力时不得创建自动 L3 请求。
use crate::l3_contract::validate_sentence;
use crate::l3_host_records::*;
pub use crate::sentence_boundary::*;
use format::ai_contract::{CommitSource, Digest, digest, is_han};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};
use format::constants::LEDGER_MAX_SPANS;
use std::collections::{BTreeMap, VecDeque};
#[path = "produced_span_ledger/observations.rs"]
mod observations;
#[path = "produced_span_ledger/transactions.rs"]
mod transactions;
pub use observations::ObservedSuccessfulCommit;

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum LedgerError {
    #[error("invalid or missing successful commit receipt")]
    Receipt,
    #[error("stale or finalized sentence")]
    Stale,
    #[error("callback dropped without changing canonical state")]
    StaleDropped,
    #[error("host readback does not match canonical sentence")]
    Proof,
    #[error("automatic correction admission closed")]
    Disabled,
}
/// 成功写入后的独立宿主快照；不得用它覆盖旧 receipt 的 preflight anchors。
#[derive(Clone, Debug)]
pub struct CommitPostWriteSnapshot {
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
}
/// 仅供已成功的宿主 commit adapter；网络 Provider 不得接入该入口。
#[derive(Clone, Debug)]
pub struct SuccessfulCommitReceipt {
    pub session_id: u64,
    pub activation_id: u64,
    pub generation: u64,
    pub text: String,
    /// 保持 Engine/FFI ABI：这里的 anchors 绑定 preflight，cursor 位于提交起点。
    pub receipt: AtomicCommitReceipt,
    pub post_write: CommitPostWriteSnapshot,
}
/// 平台/配置事实，不是自产证明。任一变化先使已有目标失效，再允许接收新句界。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct L3Admission {
    pub ai_master_enabled: bool,
    pub l3_auto_enabled: bool,
    pub independent_consent: bool,
    pub provider_scope_matches: bool,
    pub safe_target: bool,
    pub privacy_allows_exact_text: bool,
    pub macos_atomic_ready: bool,
    pub ios_keyboard_v1: bool,
    pub config_revision: u64,
    pub privacy_revision: u64,
    pub capability_revision: u64,
}
impl L3Admission {
    pub fn allowed(&self) -> bool {
        self.ai_master_enabled
            && self.l3_auto_enabled
            && self.independent_consent
            && self.provider_scope_matches
            && self.safe_target
            && self.privacy_allows_exact_text
            && self.macos_atomic_ready
            && !self.ios_keyboard_v1
            && self.config_revision != 0
            && self.privacy_revision != 0
            && self.capability_revision != 0
    }
}
/// 两条成功事实入口共用的内部规范化值；不构造假的 preflight/receipt。
struct VerifiedCommitFacts {
    session_id: u64,
    activation_id: u64,
    generation: u64,
    commit_id: u64,
    commit_sequence: u64,
    committed_range: Utf16Range,
    document_anchor: DocumentAnchor,
}
#[derive(Debug)]
struct Entry {
    sentence: ProducedSentence,
    authorized: Option<AtomicReplaceRequest>,
    transaction: Option<L3TransactionReceipt>,
    undo_authorized: Option<AtomicReplaceRequest>,
}
#[derive(Debug, Default)]
pub struct ProducedSpanLedger {
    spans: VecDeque<ProducedSpan>,
    entries: BTreeMap<u64, Entry>,
    activation: Option<(u64, u64)>,
    last_sequence: u64,
    last_commit_id: u64,
    last_generation: u64,
    last_boundary_id: u64,
    armed_boundary: Option<u64>,
    next_id: u64,
    latest_transaction: Option<u64>,
    admission: L3Admission,
}
impl ProducedSpanLedger {
    pub fn update_admission(&mut self, admission: L3Admission) {
        if self.admission != admission {
            self.invalidate_all();
        }
        self.admission = admission;
    }
    pub fn admission(&self) -> L3Admission {
        self.admission.clone()
    }
    pub fn span_count(&self) -> usize {
        self.spans.len()
    }
    pub fn status(&self, sentence_id: u64) -> L3TransactionState {
        self.entries
            .get(&sentence_id)
            .map_or(L3TransactionState::Invalid, |e| e.sentence.state)
    }
    pub fn sentence(&self, sentence_id: u64) -> Option<&ProducedSentence> {
        self.entries.get(&sentence_id).map(|e| &e.sentence)
    }
    pub fn correction_generation_for(&self, sentence_id: u64) -> Option<u64> {
        self.sentence(sentence_id).map(|s| s.correction_generation)
    }
    /// 序号消费在校验之后；失败不产生 span。联想的一次原子提交拆为同序号的两个组件。
    pub fn record_success(&mut self, commit: SuccessfulCommitReceipt) -> Result<u64, LedgerError> {
        validate_commit(&commit)?;
        let pieces = commit_pieces(&commit)?;
        self.record_verified_parts(
            &VerifiedCommitFacts {
                session_id: commit.session_id,
                activation_id: commit.activation_id,
                generation: commit.generation,
                commit_id: commit.receipt.prepared_id,
                commit_sequence: commit.receipt.commit_sequence,
                committed_range: commit.receipt.committed_utf16_range,
                document_anchor: commit.post_write.document_anchor,
            },
            pieces,
        )
    }
    fn record_verified_parts(
        &mut self,
        commit: &VerifiedCommitFacts,
        pieces: Vec<(String, Utf16Range, ProducedSpanSource)>,
    ) -> Result<u64, LedgerError> {
        let key = (commit.session_id, commit.activation_id);
        if self.activation != Some(key) {
            self.invalidate_all();
            self.spans.clear();
            self.entries.clear();
            self.activation = Some(key);
            self.last_sequence = 0;
            self.last_boundary_id = 0;
        }
        if commit.commit_sequence <= self.last_sequence || commit.commit_id == self.last_commit_id {
            return Err(LedgerError::Receipt);
        }
        // 保留全部有界组件之前先检查 id 空间，不能写到一半溢出。
        if self.next_id.checked_add(pieces.len() as u64 + 1).is_none() {
            return Err(LedgerError::Receipt);
        }
        self.external_edit(commit.committed_range);
        let mut last = 0;
        for (text, range, source) in pieces {
            last = self.append_component(commit, text, range, source);
        }
        self.last_sequence = commit.commit_sequence;
        self.last_commit_id = commit.commit_id;
        self.last_generation = commit.generation;
        Ok(last)
    }
    fn append_component(
        &mut self,
        commit: &VerifiedCommitFacts,
        text: String,
        range: Utf16Range,
        source: ProducedSpanSource,
    ) -> u64 {
        self.next_id += 1;
        let previous_span = self
            .spans
            .back()
            .filter(|p| {
                p.valid
                    && !self
                        .entries
                        .values()
                        .any(|e| e.sentence.component_span_ids.contains(&p.span_id))
                    && p.document_anchor.document_id == commit.document_anchor.document_id
                    && p.utf16_range.end == range.start
                    && (p.commit_sequence.checked_add(1) == Some(commit.commit_sequence)
                        || p.commit_sequence == commit.commit_sequence)
            })
            .map(|p| p.span_id);
        self.spans.push_back(ProducedSpan {
            span_id: self.next_id,
            session_id: commit.session_id,
            activation_id: commit.activation_id,
            generation_start: commit.generation,
            generation_end: commit.generation,
            commit_sequence: commit.commit_sequence,
            document_anchor: commit.document_anchor.clone(),
            utf16_range: range,
            utf8_digest: digest(text.as_bytes()),
            exact_text: text,
            source,
            previous_span,
            valid: true,
        });
        self.evict();
        self.next_id
    }
    fn evict(&mut self) {
        while self.spans.len() > LEDGER_MAX_SPANS {
            if let Some(old) = self.spans.pop_front() {
                let ids: Vec<_> = self
                    .entries
                    .iter()
                    .filter(|(_, e)| e.sentence.component_span_ids.contains(&old.span_id))
                    .map(|(id, _)| *id)
                    .collect();
                for id in ids {
                    self.invalidate_sentence(id);
                    self.entries.remove(&id);
                }
            }
        }
    }
    /// boundary_id 在一个 activation 内严格单调；拒绝重复、乱序和没有新组件的边界。
    pub fn on_sentence_boundary(
        &mut self,
        event: &SentenceBoundary,
        window: &HostReadbackWindow,
    ) -> Option<ProducedSentence> {
        if event.boundary_id == 0
            || event.boundary_id <= self.last_boundary_id
            || self.activation != Some((event.session_id, event.activation_id))
            || event.commit_id != self.last_commit_id
            || event.generation != self.last_generation
            || event.cursor_anchor != window.cursor_anchor
            || !event.document_anchor.same_target(&window.document_anchor)
            || !event.matches_committed_boundary(self.spans.back().map(|s| s.exact_text.as_str()))
        {
            return None;
        }
        self.last_boundary_id = event.boundary_id;
        self.armed_boundary = Some(self.last_sequence);
        self.find_contiguous_sentence(
            event.session_id,
            event.activation_id,
            &event.cursor_anchor,
            window,
        )
    }
    pub fn find_contiguous_sentence(
        &mut self,
        session: u64,
        activation: u64,
        cursor: &CursorAnchor,
        window: &HostReadbackWindow,
    ) -> Option<ProducedSentence> {
        if self.armed_boundary.take() != Some(self.last_sequence)
            || window.validate().is_err()
            || self.activation != Some((session, activation))
            || (window.session_id, window.activation_id) != (session, activation)
            || cursor != &window.cursor_anchor
        {
            return None;
        }
        let selected = self.contiguous_spans();
        let sentence = self.sentence_from_spans(&selected, window)?;
        self.next_id = sentence.sentence_id;
        self.entries.insert(
            sentence.sentence_id,
            Entry {
                sentence: sentence.clone(),
                authorized: None,
                transaction: None,
                undo_authorized: None,
            },
        );
        Some(sentence)
    }
    fn contiguous_spans(&self) -> Vec<&ProducedSpan> {
        let mut selected: Vec<&ProducedSpan> = Vec::new();
        for span in self.spans.iter().rev() {
            if !span.valid
                || self
                    .entries
                    .values()
                    .any(|e| e.sentence.component_span_ids.contains(&span.span_id))
            {
                break;
            }
            if let Some(next) = selected.last()
                && (next.previous_span != Some(span.span_id)
                    || span.utf16_range.end != next.utf16_range.start
                    || span.document_anchor.document_id != next.document_anchor.document_id)
            {
                break;
            }
            selected.push(span);
        }
        selected.reverse();
        selected
    }
    fn sentence_from_spans(
        &self,
        selected: &[&ProducedSpan],
        window: &HostReadbackWindow,
    ) -> Option<ProducedSentence> {
        let cursor = &window.cursor_anchor;
        let first = selected.first()?;
        let last = selected.last()?;
        let range = Utf16Range {
            start: first.utf16_range.start,
            end: last.utf16_range.end,
        };
        let text: String = selected.iter().map(|p| p.exact_text.as_str()).collect();
        if !text.chars().any(is_han)
            || validate_sentence(&text).is_err()
            || window.document_anchor.document_id != last.document_anchor.document_id
            || cursor.utf16_offset < range.end
            || window.window_range.start > range.start
            || window.window_range.end < range.end
        {
            return None;
        }
        let relative = Utf16Range {
            start: range.start - window.window_range.start,
            end: range.end - window.window_range.start,
        };
        if utf16_slice(&window.window_text, relative)? != text {
            return None;
        }
        let sentence_id = self.next_id.checked_add(1)?;
        Some(ProducedSentence {
            sentence_id,
            component_span_ids: selected.iter().map(|p| p.span_id).collect(),
            session_id: window.session_id,
            activation_id: window.activation_id,
            commit_sequence_start: first.commit_sequence,
            commit_sequence_end: last.commit_sequence,
            document_anchor: window.document_anchor.clone(),
            cursor_anchor: cursor.clone(),
            utf16_range: range,
            expected_utf8_digest: digest(text.as_bytes()),
            expected_text: text,
            correction_generation: 1,
            state: L3TransactionState::Pending,
        })
    }
    pub fn prove_exact(
        &self,
        sentence_id: u64,
        expected_utf8_digest: Digest,
        range_proof: &HostRangeProof,
    ) -> Result<ProducedSpanProof, LedgerError> {
        let s = self.pending(sentence_id)?;
        range_proof.validate().map_err(|_| LedgerError::Proof)?;
        if range_proof.source_sentence_id != sentence_id
            || expected_utf8_digest != s.expected_utf8_digest
            || range_proof.expected_utf8_digest != s.expected_utf8_digest
            || range_proof.expected_text != s.expected_text
            || range_proof.utf16_range != s.utf16_range
            || !range_proof
                .pre_write_document_anchor
                .same_target(&s.document_anchor)
            || !crate::l3_host_records::compatible_cursor_move(
                &s.cursor_anchor,
                &range_proof.pre_write_cursor_anchor,
                s.utf16_range,
            )
        {
            return Err(LedgerError::Proof);
        }
        let proof = ProducedSpanProof {
            sentence_id,
            component_span_ids: s.component_span_ids.clone(),
            session_id: s.session_id,
            activation_id: s.activation_id,
            correction_generation: s.correction_generation,
            expected_text: s.expected_text.clone(),
            expected_utf8_digest: s.expected_utf8_digest,
            utf16_range: s.utf16_range,
            document_anchor: range_proof.pre_write_document_anchor.clone(),
            cursor_anchor: range_proof.pre_write_cursor_anchor.clone(),
            host_range_proof: range_proof.clone(),
        };
        proof.validate().map_err(|_| LedgerError::Proof)?;
        Ok(proof)
    }
    fn pending(&self, id: u64) -> Result<&ProducedSentence, LedgerError> {
        self.sentence(id)
            .filter(|s| s.state == L3TransactionState::Pending)
            .ok_or(LedgerError::Stale)
    }
    /// 合并当前 ledger view 与宿主只读证据；保存唯一 validated request 供 receipt 消费。
    /// 回调失败只返回 StaleDropped，不消费授权或推进 generation；失效只由独立事件触发。
    pub fn validate_result(
        &mut self,
        result: L3CorrectionResult,
        host: L3HostSnapshot,
    ) -> Result<ValidatedL3Correction, LedgerError> {
        self.validate_result_inner(result, host).map_err(|error| {
            if error == LedgerError::Disabled {
                error
            } else {
                LedgerError::StaleDropped
            }
        })
    }
    fn validate_result_inner(
        &mut self,
        result: L3CorrectionResult,
        host: L3HostSnapshot,
    ) -> Result<ValidatedL3Correction, LedgerError> {
        if !self.admission.allowed() {
            return Err(LedgerError::Disabled);
        }
        let id = result.source_sentence_id;
        if host.range_proof.capability_revision != self.admission.capability_revision
            || self
                .entries
                .get(&id)
                .is_some_and(|e| e.authorized.is_some())
        {
            return Err(LedgerError::Stale);
        }
        let proof = self.prove_exact(id, result.expected_utf8_digest, &host.range_proof)?;
        let current = L3ValidationContext {
            source_sentence_id: id,
            ledger_state: self.status(id),
            transaction_id: None,
            session_id: proof.session_id,
            activation_id: proof.activation_id,
            correction_generation: proof.correction_generation,
            config_revision: self.admission.config_revision,
            privacy_revision: self.admission.privacy_revision,
            host,
        };
        let validated =
            validate_l3_result(result, &proof, &current).map_err(|_| LedgerError::Proof)?;
        let entry = self.entries.get_mut(&id).ok_or(LedgerError::Stale)?;
        if entry.authorized.is_some() {
            return Err(LedgerError::Stale);
        }
        entry.authorized = Some(validated.atomic_request());
        Ok(validated)
    }
    pub fn invalidate_sentence(&mut self, id: u64) {
        if let Some(entry) = self.entries.get_mut(&id) {
            if entry.sentence.state == L3TransactionState::Invalid {
                return;
            }
            entry.sentence.state = L3TransactionState::Invalid;
            entry.sentence.correction_generation =
                entry.sentence.correction_generation.saturating_add(1);
            entry.authorized = None;
            entry.undo_authorized = None;
            for span in &mut self.spans {
                if entry.sentence.component_span_ids.contains(&span.span_id) {
                    span.valid = false;
                }
            }
        }
    }
    /// 外部编辑、源 commit undo、应用/文档/activation/安全输入变化、缺失 receipt 均走此入口。
    pub fn invalidate_all(&mut self) {
        let ids: Vec<_> = self.entries.keys().copied().collect();
        for id in ids {
            self.invalidate_sentence(id);
        }
        for span in &mut self.spans {
            span.valid = false;
        }
        self.armed_boundary = None;
    }
    pub fn external_edit(&mut self, range: Utf16Range) {
        let ids: Vec<_> = self
            .entries
            .iter()
            .filter(|(_, e)| {
                // 前方编辑也可能移动绝对范围，必须失效；目标之后编辑不影响旧句。
                range.start < e.sentence.utf16_range.end
            })
            .map(|(id, _)| *id)
            .collect();
        for id in ids {
            self.invalidate_sentence(id);
        }
        for span in &mut self.spans {
            if range.start < span.utf16_range.end {
                span.valid = false;
            }
        }
    }
    pub fn undo_source_commit(&mut self, commit_sequence: u64) {
        let ids: Vec<_> = self
            .entries
            .iter()
            .filter(|(_, e)| {
                (e.sentence.commit_sequence_start..=e.sentence.commit_sequence_end)
                    .contains(&commit_sequence)
            })
            .map(|(id, _)| *id)
            .collect();
        for id in ids {
            self.invalidate_sentence(id);
        }
        for span in &mut self.spans {
            if span.commit_sequence == commit_sequence {
                span.valid = false;
            }
        }
    }
    pub fn cursor_changed(&mut self, document: &DocumentAnchor, cursor: &CursorAnchor) {
        let ids: Vec<_> = self
            .entries
            .iter()
            .filter(|(_, e)| {
                document.document_id != e.sentence.document_anchor.document_id
                    || !crate::l3_host_records::compatible_cursor_move(
                        &e.sentence.cursor_anchor,
                        cursor,
                        e.sentence.utf16_range,
                    )
            })
            .map(|(id, _)| *id)
            .collect();
        for id in ids {
            self.invalidate_sentence(id);
        }
    }
}
fn validate_commit(c: &SuccessfulCommitReceipt) -> Result<(), LedgerError> {
    let r = &c.receipt;
    if [
        c.session_id,
        c.activation_id,
        c.generation,
        r.prepared_id,
        r.commit_sequence,
    ]
    .contains(&0)
        || !r.host_succeeded
        || r.preflight_digest == [0; 32]
        || r.committed_text_digest != digest(c.text.as_bytes())
        || r.committed_utf16_range.length() != Some(c.text.encode_utf16().count() as u64)
        || r.l1_segment_range.start != r.committed_utf16_range.start
        || !r.cursor_anchor.valid_for(&r.document_anchor)
        || r.cursor_anchor.utf16_offset != r.committed_utf16_range.start
        || !c
            .post_write
            .cursor_anchor
            .valid_for(&c.post_write.document_anchor)
        || c.post_write.document_anchor.document_id != r.document_anchor.document_id
        || c.post_write.cursor_anchor.utf16_offset != r.committed_utf16_range.end
        || validate_sentence(&c.text).is_err()
    {
        return Err(LedgerError::Receipt);
    }
    Ok(())
}
fn commit_pieces(
    c: &SuccessfulCommitReceipt,
) -> Result<Vec<(String, Utf16Range, ProducedSpanSource)>, LedgerError> {
    let r = &c.receipt;
    if r.source == CommitSource::Association {
        return association_pieces(c);
    }
    if r.association_segment_range.is_some() || r.l1_segment_range != r.committed_utf16_range {
        return Err(LedgerError::Receipt);
    }
    let source = if r.source == CommitSource::L2Candidate {
        ProducedSpanSource::L2Candidate
    } else if c.text.chars().all(|c| c.is_ascii() || "。！？".contains(c)) {
        ProducedSpanSource::RawLingxiCommit
    } else {
        ProducedSpanSource::L1
    };
    Ok(vec![(c.text.clone(), r.committed_utf16_range, source)])
}
fn association_pieces(
    c: &SuccessfulCommitReceipt,
) -> Result<Vec<(String, Utf16Range, ProducedSpanSource)>, LedgerError> {
    let r = &c.receipt;
    let association = r.association_segment_range.ok_or(LedgerError::Receipt)?;
    if r.l1_segment_range.end != association.start
        || association.end != r.committed_utf16_range.end
        || association.start <= r.committed_utf16_range.start
        || association.start >= association.end
    {
        return Err(LedgerError::Receipt);
    }
    let split = association.start - r.committed_utf16_range.start;
    let len = r
        .committed_utf16_range
        .length()
        .ok_or(LedgerError::Receipt)?;
    let l1 = utf16_slice(
        &c.text,
        Utf16Range {
            start: 0,
            end: split,
        },
    )
    .ok_or(LedgerError::Receipt)?;
    let tail = utf16_slice(
        &c.text,
        Utf16Range {
            start: split,
            end: len,
        },
    )
    .ok_or(LedgerError::Receipt)?;
    Ok(vec![
        (l1.into(), r.l1_segment_range, ProducedSpanSource::L1),
        (tail.into(), association, ProducedSpanSource::Association),
    ])
}
fn utf16_slice(text: &str, range: Utf16Range) -> Option<&str> {
    let mut units = 0;
    let mut start = None;
    for (byte, c) in text.char_indices() {
        if units == range.start {
            start = Some(byte);
        }
        if units == range.end {
            return text.get(start?..byte);
        }
        units += c.len_utf16() as u64;
    }
    if units == range.start {
        start = Some(text.len());
    }
    (units == range.end)
        .then(|| text.get(start?..text.len()))
        .flatten()
}
