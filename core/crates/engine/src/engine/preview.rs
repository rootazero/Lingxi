//! New preview -> host atomic receipt -> confirm path; legacy Track A remains unchanged.
use super::Engine;
use crate::commit::{candidate_segments, confirmed_expression, joined_word};
use crate::commit_preview::*;
use crate::l2_token::issue_id;
use crate::{Commit, CommittedSegment, LastWord, SegmentSource};
use format::ai_contract::{
    AssociationIdentity, CandidateIdentity, CandidateSource, CommitSource, digest,
};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};
use format::constants::{COMMIT_READING_MAX_SYLLABLES, COMMIT_TEXT_BYTES, COMMIT_TEXT_SCALARS};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

impl Engine {
    /// Host preflight adapter, not a platform call. Changing target invalidates prior previews.
    pub fn set_commit_target(&mut self, document: DocumentAnchor, cursor: CursorAnchor) {
        if self
            .ai_commits
            .target
            .as_ref()
            .is_some_and(|(old, _)| old.document_id != document.document_id)
        {
            self.composition.invalidate_segment_learning();
            self.clear_expression_memory();
        }
        let next = Some((document, cursor));
        if self.ai_commits.target != next {
            self.advance_revision();
            self.ai_commits.target = next;
        }
    }

    /// Explicit context invalidation primitive for the later FFI/Scheduler integration.
    pub fn set_l2_context_revision(&mut self, revision: u64) {
        if self.ai_commits.context_revision != revision {
            self.advance_revision();
            self.ai_commits.context_revision = revision;
        }
    }

    pub fn composition_snapshot(&self) -> Result<CompositionSnapshot, CommitPreviewError> {
        if self.active_scheme() == &crate::EngineScheme::Wubi86 {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        if self.ai_commits.instance == 0 {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        if self.composition.is_empty() {
            return Err(CommitPreviewError::NoComposition);
        }
        let (document, cursor) = self.target()?;
        Ok(CompositionSnapshot {
            instance: self.ai_commits.instance,
            revision: self.revision,
            document,
            cursor,
        })
    }

    /// Engine, not UI, assigns frame/id and binds proof to the issuing instance.
    pub fn l1_candidate_identity(&self, index: u32) -> Option<CandidateIdentity> {
        if self.active_scheme() == &crate::EngineScheme::Wubi86 {
            return None;
        }
        let candidate = self
            .candidate_list(usize::try_from(index).ok()?, 1)
            .1
            .into_iter()
            .next()?;
        let stamp = self.l2_registration_stamp();
        let text = self.resolve(&candidate.text).to_owned();
        let mut binding = stamp.engine_instance.to_le_bytes().to_vec();
        binding.extend_from_slice(&self.revision.to_le_bytes());
        binding.extend_from_slice(&index.to_le_bytes());
        binding.extend_from_slice(text.as_bytes());
        if let crate::CandidateKind::PersonalExpression { token_id } = candidate.kind {
            binding.extend_from_slice(&token_id.to_le_bytes());
        }
        let identity = CandidateIdentity {
            frame_id: self.revision.checked_add(1)?,
            id: u64::from(index) + 1,
            source: CandidateSource::L1,
            text,
            key_span: format::ai_contract::ByteSpan {
                start: stamp.remaining_key_span.start,
                end: stamp
                    .remaining_key_span
                    .start
                    .checked_add(u64::from(candidate.key_span))?,
            },
            l1_base_id: match candidate.text {
                crate::TextRef::Static { word_id } => Some(word_id),
                _ => None,
            },
            l2_token_id: None,
            proof_digest: digest(&binding),
        };
        identity.validate().ok()?;
        Some(identity)
    }

    pub fn preview_default_commit(
        &self,
        composition: CompositionSnapshot,
    ) -> Result<PreparedCommit, CommitPreviewError> {
        if composition != self.composition_snapshot()? {
            return Err(CommitPreviewError::StaleComposition);
        }
        let identity = self
            .l1_candidate_identity(0)
            .ok_or(CommitPreviewError::NoDefaultCandidate)?;
        self.preview_l1_candidate(identity)
    }

    pub fn preview_l1_candidate(
        &self,
        identity: CandidateIdentity,
    ) -> Result<PreparedCommit, CommitPreviewError> {
        identity
            .validate()
            .map_err(|_| CommitPreviewError::InvalidParseProof)?;
        let index = identity
            .id
            .checked_sub(1)
            .and_then(|i| u32::try_from(i).ok())
            .ok_or(CommitPreviewError::InvalidParseProof)?;
        if self.l1_candidate_identity(index).as_ref() != Some(&identity) {
            return Err(CommitPreviewError::StaleComposition);
        }
        let (sentences, candidates) = self.candidate_list(index as usize, 1);
        let candidate = candidates
            .into_iter()
            .next()
            .ok_or(CommitPreviewError::NoDefaultCandidate)?;
        if usize::from(candidate.key_span) < self.keys().len() {
            return Err(CommitPreviewError::NoDefaultCandidate);
        }
        let (parts, last) = match candidate.kind {
            crate::CandidateKind::PersonalExpression { token_id } => self
                .personal_expression_parts(token_id)
                .ok_or(CommitPreviewError::StaleComposition)?,
            _ => candidate_segments(&candidate, &sentences, &self.lexicon()),
        };
        let mut segments = self.composition.committed_segments();
        segments.extend(parts);
        self.prepare_commit(
            self.composition.committed_text() + &identity.text,
            segments,
            last,
            CommitSource::L1,
            None,
        )
    }

    pub fn preview_l2_candidate(
        &self,
        token_id: u64,
    ) -> Result<PreparedCommit, CommitPreviewError> {
        let entry = self
            .ai_commits
            .entries
            .iter()
            .find(|e| e.id == token_id && e.published)
            .ok_or(CommitPreviewError::InvalidParseProof)?;
        self.validate_l2_stamp(&entry.stamp)
            .map_err(|_| CommitPreviewError::StaleComposition)?;
        self.validate_l2_exact_coverage(&entry.candidate, &entry.stamp)
            .map_err(|_| CommitPreviewError::InvalidParseProof)?;
        let mut segments = self.composition.committed_segments();
        segments.push(CommittedSegment {
            text: entry.candidate.text.clone(),
            syllables: entry.syllables.clone(),
            source: SegmentSource::L2Candidate,
            selected: true,
        });
        let last = self
            .lexicon()
            .find(&entry.syllables, &entry.candidate.text)
            .and_then(|id| LastWord::of(id, &self.lexicon()));
        self.prepare_commit(
            self.composition.committed_text() + &entry.candidate.text,
            segments,
            last,
            CommitSource::L2Candidate,
            Some(token_id),
        )
    }

    /// Only the first, already-validated association can be accepted. No candidate-page selection.
    pub fn install_associations(
        &mut self,
        items: &[AssociationIdentity],
    ) -> Result<(), CommitPreviewError> {
        if items.len() > format::constants::ASSOCIATION_MAX_ITEMS {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        // An association is meaningful only after a provable, full-span L1 commit.
        self.preview_default_commit(self.composition_snapshot()?)?;
        let frame = self
            .revision
            .checked_add(1)
            .ok_or(CommitPreviewError::StaleComposition)?;
        for (i, item) in items.iter().enumerate() {
            item.validate()
                .map_err(|_| CommitPreviewError::InvalidParseProof)?;
            if item.frame_id != frame
                || item.anchor_digest != self.association_anchor_digest()
                || items.get(..i).is_some_and(|s| {
                    s.iter()
                        .any(|old| old.id == item.id || old.text == item.text)
                })
            {
                return Err(CommitPreviewError::StaleComposition);
            }
        }
        self.ai_commits.associations = items.to_vec();
        Ok(())
    }

    pub fn association_anchor_digest(&self) -> [u8; 32] {
        let stamp = self.l2_registration_stamp();
        // Association remaining-key evidence is raw-key anchored; normalized evidence
        // additionally binds the scheme without changing raw key span coordinates.
        let mut bytes = stamp.raw_key_digest.to_vec();
        bytes.extend_from_slice(&stamp.normalized_key_digest);
        for n in [
            stamp.engine_instance,
            stamp.composition_revision,
            stamp.context_revision,
            stamp.dictionary_epoch,
            stamp.remaining_key_span.start,
            stamp.remaining_key_span.end,
        ] {
            bytes.extend_from_slice(&n.to_le_bytes());
        }
        digest(&bytes)
    }

    pub fn preview_association_commit(
        &self,
        l1: PreparedCommit,
        association: AssociationIdentity,
    ) -> Result<(PreparedCommit, AssociationAcceptProof), CommitPreviewError> {
        self.check_prepared(&l1)?;
        if l1.source != CommitSource::L1
            || self.ai_commits.associations.first() != Some(&association)
            || association.anchor_digest != self.association_anchor_digest()
        {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        let default = self.preview_default_commit(self.composition_snapshot()?)?;
        if default.text != l1.text || default.segments != l1.segments {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        let proof = AssociationAcceptProof {
            composition_revision: self.revision,
            generation: self.revision,
            l1_prepared_digest: l1.digest,
            association_identity: association.clone(),
        };
        let mut prepared = self.prepare_commit(
            l1.text.clone() + &association.text,
            l1.segments,
            l1.last,
            CommitSource::Association,
            None,
        )?;
        prepared.l1_utf16 = l1.text.encode_utf16().count() as u64;
        prepared.association = Some(association);
        prepared.digest = self.prepared_digest(&prepared);
        Ok((prepared, proof))
    }

    pub fn confirm_commit(
        &mut self,
        prepared: PreparedCommit,
        receipt: AtomicCommitReceipt,
    ) -> Result<CommitOutcome, CommitError> {
        self.confirm_commit_with_intent(prepared, receipt, crate::SelectionIntent::Passive)
    }

    pub fn confirm_commit_with_intent(
        &mut self,
        prepared: PreparedCommit,
        receipt: AtomicCommitReceipt,
        intent: crate::SelectionIntent,
    ) -> Result<CommitOutcome, CommitError> {
        self.check_prepared(&prepared)
            .map_err(|_| CommitError::Stale)?;
        if !receipt.host_succeeded {
            return Err(CommitError::HostFailure);
        }
        self.check_commit_receipt(&prepared, &receipt)?;
        if let Some(token) = prepared.token {
            self.preview_l2_candidate(token)
                .map_err(|_| CommitError::Stale)?;
        }
        let source = prepared.source;
        let learner_event = if source == CommitSource::Association
            || !self.learning
            || !self.composition.can_learn_segments()
            || self.learner.is_none()
        {
            None
        } else {
            Some(Commit {
                segments: prepared.segments.clone(),
                context: self.last_commit.as_ref().map(|w| w.text.clone()),
                joined: joined_word(&prepared.segments, &self.lexicon()),
                confirmed: confirmed_expression(&prepared.segments),
            })
        };
        let normalized_only = prepared.token.is_some_and(|id| {
            self.ai_commits
                .entries
                .iter()
                .find(|entry| entry.id == id)
                .is_some_and(|entry| {
                    !matches!(
                        entry.candidate.proof_kind,
                        format::ai_contract::ProofKind::Exact
                            | format::ai_contract::ProofKind::DeterministicNormalized
                    )
                })
        });
        // The only irreversible Engine-side boundary: all fallible validation is above.
        // Cloned previews share this right; failed host writes/receipts do not consume it.
        prepared
            .consumed
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .map_err(|_| CommitError::Stale)?;
        self.ai_commits.last_sequence = receipt.commit_sequence;
        self.advance_revision();
        let usage = crate::engine::learning::usage_delta(
            &prepared.segments,
            statistics::EnglishCommitKind::Candidate,
        );
        if source == CommitSource::Association {
            self.composition.clear();
            self.last_commit = prepared.last;
            self.settle();
        } else {
            self.finish_commit_gated(
                prepared.segments,
                prepared.last,
                true,
                intent,
                normalized_only,
            );
        }
        self.ai_commits.entries.clear();
        self.ai_commits.associations.clear();
        Ok(CommitOutcome {
            receipt,
            new_generation: self.revision,
            learner_event,
            usage,
            source,
        })
    }

    fn target(&self) -> Result<(DocumentAnchor, CursorAnchor), CommitPreviewError> {
        let (document, cursor) = self
            .ai_commits
            .target
            .as_ref()
            .ok_or(CommitPreviewError::InvalidParseProof)?;
        if !cursor.valid_for(document) {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        Ok((document.clone(), cursor.clone()))
    }

    fn prepare_commit(
        &self,
        text: String,
        segments: Vec<CommittedSegment>,
        last: Option<LastWord>,
        source: CommitSource,
        token: Option<u64>,
    ) -> Result<PreparedCommit, CommitPreviewError> {
        let snapshot = self.composition_snapshot()?;
        format::ai_contract::clean_text(&text, COMMIT_TEXT_SCALARS, COMMIT_TEXT_BYTES)
            .map_err(|_| CommitPreviewError::InvalidParseProof)?;
        let reading: Vec<u16> = segments
            .iter()
            .flat_map(|s| s.syllables.iter().copied())
            .collect();
        if reading.len() > COMMIT_READING_MAX_SYLLABLES
            || reading.iter().any(|s| pinyin::syllable(*s).is_none())
            || segments.iter().any(|s| {
                if s.source == SegmentSource::Raw {
                    source != CommitSource::L1 || !s.syllables.is_empty()
                } else {
                    s.syllables.is_empty()
                }
            })
        {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        let id = issue_id().ok_or(CommitPreviewError::StaleComposition)?;
        let mut prepared = PreparedCommit {
            id,
            consumed: Arc::new(AtomicBool::new(false)),
            revision: self.revision,
            dictionary_epoch: self.user_epoch,
            origin: self.correction_identity.clone(),
            l1_utf16: text.encode_utf16().count() as u64,
            text,
            reading,
            digest: [0; 32],
            source,
            token,
            segments,
            last,
            document: snapshot.document,
            cursor: snapshot.cursor,
            association: None,
        };
        prepared.digest = self.prepared_digest(&prepared);
        Ok(prepared)
    }

    fn check_prepared(&self, p: &PreparedCommit) -> Result<(), CommitPreviewError> {
        if p.consumed.load(Ordering::Acquire)
            || !Arc::ptr_eq(&p.origin, &self.correction_identity)
            || p.revision != self.revision
            || p.dictionary_epoch != self.user_epoch
            || self.ai_commits.instance == 0
            || self.target()? != (p.document.clone(), p.cursor.clone())
        {
            return Err(CommitPreviewError::StaleComposition);
        }
        if self.composition.is_empty() {
            return Err(CommitPreviewError::NoComposition);
        }
        let source_bound = match (p.source, p.token, &p.association) {
            (CommitSource::L1, None, None) => true,
            (CommitSource::L2Candidate, Some(id), None) => id != 0,
            (CommitSource::Association, None, Some(a)) => a.source == CommitSource::Association,
            _ => false,
        };
        if !source_bound || p.digest != self.prepared_digest(p) {
            return Err(CommitPreviewError::InvalidParseProof);
        }
        if let Some(association) = &p.association
            && (self.ai_commits.associations.first() != Some(association)
                || association.anchor_digest != self.association_anchor_digest())
        {
            return Err(CommitPreviewError::StaleComposition);
        }
        Ok(())
    }

    /// Internal preflight binding, not a host-authentication MAC. Source/token are
    /// bound here as well as compared against the trusted host receipt at confirm.
    fn prepared_digest(&self, p: &PreparedCommit) -> [u8; 32] {
        let mut bytes = b"lingxi:prepared-commit:v1\0".to_vec();
        for n in [
            p.id,
            self.ai_commits.instance,
            p.revision,
            u64::from(p.dictionary_epoch),
            p.token.unwrap_or(0),
            p.l1_utf16,
            p.cursor.utf16_offset,
            p.document.document_revision,
        ] {
            bytes.extend_from_slice(&n.to_le_bytes());
        }
        bytes.push(match p.source {
            CommitSource::L1 => 0,
            CommitSource::L2Candidate => 1,
            CommitSource::Association => 2,
        });
        bytes.extend_from_slice(&digest(p.text.as_bytes()));
        for s in &p.reading {
            bytes.extend_from_slice(&s.to_le_bytes());
        }
        for d in [
            &p.document.document_id,
            &p.document.target_prefix_utf8_digest,
            &p.document.target_suffix_utf8_digest,
            &p.cursor.surrounding_utf8_digest,
        ] {
            bytes.extend_from_slice(d);
        }
        if let Some(a) = &p.association {
            bytes.extend_from_slice(&a.id.to_le_bytes());
            bytes.extend_from_slice(&a.anchor_digest);
        }
        digest(&bytes)
    }

    fn check_commit_receipt(
        &self,
        p: &PreparedCommit,
        r: &AtomicCommitReceipt,
    ) -> Result<(), CommitError> {
        let start = p.cursor.utf16_offset;
        let end = start
            .checked_add(p.text.encode_utf16().count() as u64)
            .ok_or(CommitError::Receipt)?;
        let split = start.checked_add(p.l1_utf16).ok_or(CommitError::Receipt)?;
        let association =
            (p.source == CommitSource::Association).then_some(Utf16Range { start: split, end });
        if r.prepared_id != p.id
            || r.source != p.source
            || r.preflight_digest != p.digest
            || r.committed_text_digest != digest(p.text.as_bytes())
            || r.commit_sequence <= self.ai_commits.last_sequence
            || r.committed_utf16_range != (Utf16Range { start, end })
            || r.l1_segment_range != (Utf16Range { start, end: split })
            || r.association_segment_range != association
            || r.document_anchor != p.document
            || r.cursor_anchor != p.cursor
        {
            return Err(CommitError::Receipt);
        }
        Ok(())
    }
}
