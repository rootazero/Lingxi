//! 嵌套 wire record 的逐字段有界解码。
use super::{CANDIDATE_MIN_BYTES, CONTEXT_MIN_BYTES, U64_BYTES, WireError, reader::Reader};
use ai::{
    MAX_ANCHOR_BYTES, MAX_CANDIDATE_ITEMS, MAX_CANDIDATE_TEXT_BYTES, MAX_CONTEXT_BYTES,
    MAX_CONTEXT_SEGMENTS, MAX_PHONETIC_BYTES, MAX_REORDER_IDS, MAX_REWRITE_BYTES, track_bc::*,
};

impl Reader<'_> {
    pub(super) fn span(&mut self) -> Result<Utf16Span, WireError> {
        let span = Utf16Span {
            location: self.u64()?,
            length: self.u64()?,
        };
        span.validate()?;
        Ok(span)
    }

    pub(super) fn candidate(&mut self) -> Result<Candidate, WireError> {
        let candidate = Candidate {
            stable_id: self.u64()?,
            base_index: self.u32()?,
            key_span: self.u32()?,
            kind: self.enumeration(CandidateKind::from_wire)?,
            text: self.string(MAX_CANDIDATE_TEXT_BYTES)?,
        };
        u16::try_from(candidate.key_span).map_err(|_| WireError::Overflow)?;
        candidate.validate()?;
        Ok(candidate)
    }

    pub(super) fn anchor(&mut self) -> Result<FullSpanAnchor, WireError> {
        let anchor = FullSpanAnchor {
            candidate: self.candidate()?,
            phonetic_len: self.u32()?,
            marked_range: self.span()?,
            expected_preedit: self.string(MAX_ANCHOR_BYTES)?,
            expected_commit: self.string(MAX_ANCHOR_BYTES)?,
        };
        anchor.validate()?;
        Ok(anchor)
    }

    pub(super) fn snapshot(&mut self) -> Result<FullSnapshot, WireError> {
        let phonetic = self.string(MAX_PHONETIC_BYTES)?;
        let count = self.count(MAX_CANDIDATE_ITEMS, CANDIDATE_MIN_BYTES)?;
        let mut candidates = Vec::with_capacity(count);
        for _ in 0..count {
            candidates.push(self.candidate()?);
        }
        let snapshot = FullSnapshot {
            phonetic,
            candidates,
            anchor: self.optional(Self::anchor)?,
        };
        snapshot.validate()?;
        Ok(snapshot)
    }

    pub(super) fn ids(&mut self) -> Result<Vec<u64>, WireError> {
        let count = self.count(MAX_REORDER_IDS, U64_BYTES)?;
        let mut ids = Vec::with_capacity(count);
        for _ in 0..count {
            ids.push(self.u64()?);
        }
        Ok(ids)
    }

    pub(super) fn order(&mut self) -> Result<CandidateOrder, WireError> {
        let order = CandidateOrder {
            ids: self.ids()?,
            anchor: self.optional(Self::anchor)?,
        };
        order.validate()?;
        Ok(order)
    }

    pub(super) fn context(&mut self) -> Result<ContextRecord, WireError> {
        let count = self.count(MAX_CONTEXT_SEGMENTS, CONTEXT_MIN_BYTES)?;
        let mut segments = Vec::with_capacity(count);
        let mut remaining = MAX_CONTEXT_BYTES;
        for _ in 0..count {
            let segment_id = self.u64()?;
            let text = self.string(remaining)?;
            remaining = remaining
                .checked_sub(text.len())
                .ok_or(WireError::Capacity)?;
            segments.push(ContextSegment { segment_id, text });
        }
        let context = ContextRecord { segments };
        context.validate()?;
        Ok(context)
    }

    pub(super) fn proof(&mut self) -> Result<CommitProof, WireError> {
        let proof = CommitProof {
            segment_id: self.u64()?,
            source: self.enumeration(ProofSource::from_wire)?,
            range: self.span()?,
            original: self.string(MAX_REWRITE_BYTES)?,
            expected_replacement_range: self.span()?,
        };
        proof.validate()?;
        Ok(proof)
    }

    pub(super) fn target(&mut self) -> Result<CPreviewTarget, WireError> {
        let target = CPreviewTarget {
            original: self.string(MAX_REWRITE_BYTES)?,
            redacted: self.string(MAX_REWRITE_BYTES)?,
            selected_range: self.span()?,
            proof: self.optional(Self::proof)?,
            config_revision: self.u64()?,
            confirm_nonce: self.u64()?,
        };
        target.validate()?;
        Ok(target)
    }

    pub(super) fn change(&mut self) -> Result<CandidateChangedRecord, WireError> {
        let change = CandidateChangedRecord {
            candidate_revision: self.u64()?,
            total_count: self.u32()?,
            snapshot: self.optional(Self::snapshot)?,
            anchor: self.optional(Self::anchor)?,
        };
        change.validate()?;
        Ok(change)
    }
}
