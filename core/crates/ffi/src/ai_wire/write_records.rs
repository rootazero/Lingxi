//! Record 的字段顺序与 contract §5.4 一致；不使用 native layout 序列化。
use super::{WireError, writer::Writer};
use ai::track_bc::*;

impl Writer {
    pub(super) fn span(&mut self, value: &Utf16Span) -> Result<(), WireError> {
        self.u64(value.location)?;
        self.u64(value.length)
    }
    pub(super) fn candidate(&mut self, value: &Candidate) -> Result<(), WireError> {
        u16::try_from(value.key_span).map_err(|_| WireError::Overflow)?;
        self.u64(value.stable_id)?;
        self.u32(value.base_index)?;
        self.u32(value.key_span)?;
        self.u32(value.kind.wire_value())?;
        self.string(&value.text)
    }
    pub(super) fn anchor(&mut self, value: &FullSpanAnchor) -> Result<(), WireError> {
        self.candidate(&value.candidate)?;
        self.u32(value.phonetic_len)?;
        self.span(&value.marked_range)?;
        self.string(&value.expected_preedit)?;
        self.string(&value.expected_commit)
    }
    pub(super) fn snapshot(&mut self, value: &FullSnapshot) -> Result<(), WireError> {
        self.string(&value.phonetic)?;
        self.count(value.candidates.len())?;
        for candidate in &value.candidates {
            self.candidate(candidate)?;
        }
        self.optional(&value.anchor, Self::anchor)
    }
    pub(super) fn ids(&mut self, ids: &[u64]) -> Result<(), WireError> {
        self.count(ids.len())?;
        for id in ids {
            self.u64(*id)?;
        }
        Ok(())
    }
    pub(super) fn order(&mut self, value: &CandidateOrder) -> Result<(), WireError> {
        self.ids(&value.ids)?;
        self.optional(&value.anchor, Self::anchor)
    }
    pub(super) fn context(&mut self, value: &ContextRecord) -> Result<(), WireError> {
        self.count(value.segments.len())?;
        for segment in &value.segments {
            self.u64(segment.segment_id)?;
            self.string(&segment.text)?;
        }
        Ok(())
    }
    pub(super) fn proof(&mut self, value: &CommitProof) -> Result<(), WireError> {
        self.u64(value.segment_id)?;
        self.u32(value.source.wire_value())?;
        self.span(&value.range)?;
        self.string(&value.original)?;
        self.span(&value.expected_replacement_range)
    }
    pub(super) fn target(&mut self, value: &CPreviewTarget) -> Result<(), WireError> {
        self.string(&value.original)?;
        self.string(&value.redacted)?;
        self.span(&value.selected_range)?;
        self.optional(&value.proof, Self::proof)?;
        self.u64(value.config_revision)?;
        self.u64(value.confirm_nonce)
    }
    pub(super) fn change(&mut self, value: &CandidateChangedRecord) -> Result<(), WireError> {
        self.u64(value.candidate_revision)?;
        self.u32(value.total_count)?;
        self.optional(&value.snapshot, Self::snapshot)?;
        self.optional(&value.anchor, Self::anchor)
    }
    pub(super) fn receipt(&mut self, value: &InstallReceipt) -> Result<(), WireError> {
        self.u64(value.prepared_request_id)?;
        self.u64(value.publication_revision)?;
        self.u64(value.frame_generation)
    }
    pub(super) fn continuation(&mut self, value: &ContinuationRecord) -> Result<(), WireError> {
        self.anchor(&value.anchor)?;
        self.string(&value.suffix)?;
        self.u64(value.continuation_nonce)
    }
    pub(super) fn preview(&mut self, value: &RewritePreviewResult) -> Result<(), WireError> {
        self.string(&value.result)?;
        self.u64(value.result_revision)?;
        self.u64(value.apply_nonce)?;
        self.u32(value.apply_mode.wire_value())
    }
    pub(super) fn permit(&mut self, value: &ApplyPermit) -> Result<(), WireError> {
        self.string(&value.result)?;
        self.span(&value.selected_range)?;
        self.optional(&value.proof, Self::proof)?;
        self.u64(value.result_revision)?;
        self.u64(value.apply_nonce)?;
        self.u32(value.apply_mode.wire_value())
    }
    pub(super) fn decision(&mut self, value: &ApplyDecision) -> Result<(), WireError> {
        match value {
            ApplyDecision::Continuation(value) => {
                self.anchor(&value.anchor)?;
                self.string(&value.suffix)?;
                self.u64(value.continuation_nonce)
            }
            ApplyDecision::Rewrite(value) => self.permit(value),
        }
    }
    pub(super) fn send(&mut self, value: &RewriteSend) -> Result<(), WireError> {
        self.string(&value.system)?;
        self.string(&value.redacted)?;
        self.u64(value.config_revision)
    }
}
