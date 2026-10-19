//! 写入/撤销均为两阶段：Rust 授权请求，宿主一次原子操作，Rust 消费成功回执。
use super::*;

fn applied_transaction(
    s: &ProducedSentence,
    receipt: &AtomicReplaceReceipt,
) -> L3TransactionReceipt {
    L3TransactionReceipt {
        transaction_id: receipt.transaction_id,
        session_id: s.session_id,
        activation_id: s.activation_id,
        component_span_ids: s.component_span_ids.clone(),
        source_sentence_id: s.sentence_id,
        expected_text: s.expected_text.clone(),
        replacement_text: receipt.new_text.clone(),
        expected_utf8_digest: s.expected_utf8_digest,
        replacement_utf8_digest: receipt.new_utf8_digest,
        expected_utf16_range: s.utf16_range,
        replacement_utf16_range: receipt.new_utf16_range,
        correction_generation: s.correction_generation,
        document_anchor: receipt.new_document_anchor.clone(),
        cursor_anchor: receipt.new_cursor_anchor.clone(),
        atomic_receipt: receipt.clone(),
        state: L3TransactionState::Applied,
    }
}
fn undo_context(
    s: &ProducedSentence,
    tx: &L3TransactionReceipt,
    h: &HostRangeProof,
    latest_transaction_id: Option<u64>,
) -> L3UndoContext {
    L3UndoContext {
        session_id: s.session_id,
        activation_id: s.activation_id,
        source_sentence_id: h.source_sentence_id,
        latest_transaction_id,
        current_correction_generation: s.correction_generation,
        original_text: tx.expected_text.clone(),
        original_utf8_digest: tx.expected_utf8_digest,
        original_utf16_range: tx.expected_utf16_range,
        new_input_overlaps: false,
        current_text: h.expected_text.clone(),
        current_utf8_digest: h.expected_utf8_digest,
        current_utf16_range: h.utf16_range,
        current_cursor: h.pre_write_cursor_anchor.clone(),
        current_document: h.pre_write_document_anchor.clone(),
    }
}

impl ProducedSpanLedger {
    #[allow(clippy::too_many_arguments)]
    pub fn mark_replaced(
        &mut self,
        sentence_id: u64,
        correction_generation: u64,
        expected_digest: Digest,
        replacement_text: String,
        expected_pre_write_cursor_anchor: CursorAnchor,
        expected_pre_write_document_anchor: DocumentAnchor,
        receipt: &AtomicReplaceReceipt,
    ) -> Result<L3TransactionReceipt, LedgerError> {
        let outcome = self.mark_replaced_inner(
            sentence_id,
            correction_generation,
            expected_digest,
            replacement_text,
            expected_pre_write_cursor_anchor,
            expected_pre_write_document_anchor,
            receipt,
        );
        if outcome.is_err() && self.status(sentence_id) == L3TransactionState::Pending {
            self.invalidate_sentence(sentence_id);
        }
        outcome
    }
    #[allow(clippy::too_many_arguments)]
    fn mark_replaced_inner(
        &mut self,
        sentence_id: u64,
        correction_generation: u64,
        expected_digest: Digest,
        replacement_text: String,
        expected_pre_write_cursor_anchor: CursorAnchor,
        expected_pre_write_document_anchor: DocumentAnchor,
        receipt: &AtomicReplaceReceipt,
    ) -> Result<L3TransactionReceipt, LedgerError> {
        let request = self
            .entries
            .get(&sentence_id)
            .and_then(|e| e.authorized.as_ref())
            .ok_or(LedgerError::Stale)?;
        let s = self.pending(sentence_id)?;
        if !self.admission.allowed()
            || correction_generation != s.correction_generation
            || expected_digest != s.expected_utf8_digest
            || replacement_text != request.replacement_text
            || expected_pre_write_cursor_anchor != request.pre_write_cursor_anchor
            || expected_pre_write_document_anchor != request.pre_write_document_anchor
            || receipt.validate_against(request).is_err()
            || self.entries.values().any(|e| {
                e.transaction
                    .as_ref()
                    .is_some_and(|t| t.transaction_id == receipt.transaction_id)
            })
        {
            return Err(LedgerError::Receipt);
        }
        let transaction = applied_transaction(s, receipt);
        transaction.validate().map_err(|_| LedgerError::Receipt)?;
        let e = self
            .entries
            .get_mut(&sentence_id)
            .ok_or(LedgerError::Stale)?;
        e.sentence.state = L3TransactionState::Applied;
        e.authorized = None;
        e.transaction = Some(transaction.clone());
        self.latest_transaction = Some(receipt.transaction_id);
        Ok(transaction)
    }
    /// 只从原生 undo group 的 callback 调用，不拦截快捷键。此阶段不改变 ledger 状态。
    /// 宿主完成同一个 exact atomic operation 后必须调用 confirm_undo；失败不伪造 Undone。
    pub fn undo(
        &mut self,
        transaction_id: u64,
        host: &L3HostSnapshot,
    ) -> Result<AtomicReplaceRequest, L3UndoError> {
        let (id, tx) = self
            .entries
            .iter()
            .find_map(|(id, e)| {
                e.transaction
                    .as_ref()
                    .filter(|t| t.transaction_id == transaction_id)
                    .map(|t| (*id, t.clone()))
            })
            .ok_or(L3UndoError::NotLatest)?;
        let e = self.entries.get(&id).ok_or(L3UndoError::NotLatest)?;
        if e.sentence.state == L3TransactionState::Undone {
            return Err(L3UndoError::AlreadyUndone);
        }
        if e.sentence.state != L3TransactionState::Applied
            || !self.admission.allowed()
            || !host.platform_atomic_replace_ready
            || host.range_proof.capability_revision != self.admission.capability_revision
        {
            return Err(L3UndoError::StaleAnchor);
        }
        let h = &host.range_proof;
        h.validate().map_err(|_| L3UndoError::StaleAnchor)?;
        let context = undo_context(&e.sentence, &tx, h, self.latest_transaction);
        context.validate_against(&tx)?;
        let request = AtomicReplaceRequest {
            source_sentence_id: id,
            session_id: tx.session_id,
            activation_id: tx.activation_id,
            correction_generation: tx.correction_generation,
            utf16_range: tx.replacement_utf16_range,
            expected_text: tx.replacement_text,
            expected_utf8_digest: tx.replacement_utf8_digest,
            replacement_text: tx.expected_text,
            pre_write_cursor_anchor: h.pre_write_cursor_anchor.clone(),
            pre_write_document_anchor: h.pre_write_document_anchor.clone(),
        };
        let e = self.entries.get_mut(&id).ok_or(L3UndoError::NotLatest)?;
        if e.undo_authorized.is_some() {
            return Err(L3UndoError::NotLatest);
        }
        e.undo_authorized = Some(request.clone());
        Ok(request)
    }
    pub fn confirm_undo(
        &mut self,
        transaction_id: u64,
        receipt: &AtomicReplaceReceipt,
    ) -> Result<UndoReceipt, L3UndoError> {
        let outcome = self.confirm_undo_inner(transaction_id, receipt);
        if outcome.is_err() {
            let id = self.entries.iter().find_map(|(id, entry)| {
                (entry.sentence.state == L3TransactionState::Applied
                    && entry
                        .transaction
                        .as_ref()
                        .is_some_and(|t| t.transaction_id == transaction_id))
                .then_some(*id)
            });
            if let Some(id) = id {
                self.invalidate_sentence(id);
            }
        }
        outcome
    }
    fn confirm_undo_inner(
        &mut self,
        transaction_id: u64,
        receipt: &AtomicReplaceReceipt,
    ) -> Result<UndoReceipt, L3UndoError> {
        if self.latest_transaction != Some(transaction_id) {
            return Err(L3UndoError::NotLatest);
        }
        let entry = self
            .entries
            .get_mut(&receipt.source_sentence_id)
            .ok_or(L3UndoError::StaleAnchor)?;
        if entry.sentence.state != L3TransactionState::Applied {
            return Err(L3UndoError::StaleAnchor);
        }
        let request = entry
            .undo_authorized
            .as_ref()
            .ok_or(L3UndoError::StaleAnchor)?;
        receipt
            .validate_against(request)
            .map_err(|_| L3UndoError::HostFailure)?;
        let tx = entry.transaction.as_ref().ok_or(L3UndoError::NotLatest)?;
        let undo = UndoReceipt {
            transaction_id,
            restored_text: receipt.new_text.clone(),
            restored_utf8_digest: receipt.new_utf8_digest,
            restored_utf16_range: receipt.new_utf16_range,
            atomic_receipt: tx.atomic_receipt.clone(),
            undo_atomic_receipt: receipt.clone(),
            ledger_state: L3TransactionState::Undone,
            restored_correction_generation: entry.sentence.correction_generation,
        };
        undo.validate()?;
        entry.sentence.state = L3TransactionState::Undone;
        entry.undo_authorized = None;
        if let Some(tx) = entry.transaction.as_mut() {
            tx.state = L3TransactionState::Undone;
        }
        Ok(undo)
    }
    /// 宿主写回失败/超时/无回执：不能重试未知状态的文档。
    pub fn missing_replace_receipt(&mut self, sentence_id: u64) {
        self.invalidate_sentence(sentence_id);
    }
}
