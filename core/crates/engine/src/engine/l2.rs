//! Non-Track-A registration, proof revalidation and publication gate.
#[cfg(test)]
mod tests;
use super::Engine;
use crate::l2_token::{L2TokenError, RegisteredL2, issue_id};
use format::ai_contract::{ByteSpan, L2CandidateClaim, ProofKind, canonical_key_digest, digest};
use format::constants::L2_MAX_CANDIDATES;
use format::{L2RegistrationStamp, ValidatedL2Candidate};

impl Engine {
    /// L2 请求提示只从当前 L1 音节边界推导；不完整/原始键不猜读音。
    /// 这是请求提示，不授予任何候选身份；返回词仍须经过 prove_l2_candidate。
    pub fn l2_request_pinyin(&self) -> Option<String> {
        use crate::types::PreeditKind;
        let frame = self.frame();
        let mut syllables = Vec::new();
        for segment in frame.preedit {
            match segment.kind {
                PreeditKind::Committed => continue,
                PreeditKind::Raw => return None,
                PreeditKind::Pending => {}
            }
            let keys = segment.text.as_bytes();
            let edge = self
                .config
                .scheme
                .edges_at(keys, 0, &pinyin::EdgeOptions::PLAIN)
                .into_iter()
                .find(|edge| {
                    usize::from(edge.len) == keys.len()
                        && edge.kind == pinyin::SpellingKind::Exact
                        && edge.spec.is_exact()
                        && !edge.spec.is_separator()
                })?;
            syllables.push(pinyin::syllable(edge.spec.lo)?.to_owned());
        }
        if syllables.is_empty() {
            None
        } else {
            Some(syllables.join(" "))
        }
    }

    /// Engine's composition epoch is the primitive generation. Runtime mapping belongs to FFI.
    pub fn l2_registration_stamp(&self) -> L2RegistrationStamp {
        let start = self.composition.total_keys() - self.keys().len();
        L2RegistrationStamp {
            composition_revision: self.revision,
            generation: self.revision,
            engine_instance: self.ai_commits.instance,
            dictionary_epoch: u64::from(self.user_epoch),
            scheme: self.config.scheme.protocol_key().into_owned(),
            raw_key_digest: digest(self.keys()),
            normalized_key_digest: canonical_key_digest(
                &self.config.scheme.protocol_key(),
                self.keys(),
            ),
            remaining_key_span: ByteSpan {
                start: start as u64,
                end: self.composition.total_keys() as u64,
            },
            context_revision: self.ai_commits.context_revision,
        }
    }

    pub fn register_l2_candidates(
        &mut self,
        candidates: &[ValidatedL2Candidate],
        stamp: &L2RegistrationStamp,
    ) -> Result<Vec<u64>, L2TokenError> {
        self.validate_l2_stamp(stamp)?;
        if candidates.len() > L2_MAX_CANDIDATES {
            return Err(L2TokenError::Capacity);
        }
        // Validate everything before touching registry, including duplicate payloads.
        let mut staged = Vec::new();
        let mut ids = Vec::new();
        for (index, candidate) in candidates.iter().enumerate() {
            if candidates
                .get(..index)
                .is_some_and(|items| items.iter().any(|c| c.text == candidate.text))
            {
                return Err(L2TokenError::Binding);
            }
            let syllables = self.validate_l2_reading(candidate, stamp)?;
            let prior = self
                .ai_commits
                .entries
                .iter()
                .find(|e| &e.stamp == stamp && e.candidate == *candidate);
            let id = match prior {
                Some(entry) => entry.id,
                None => issue_id().ok_or(L2TokenError::Capacity)?,
            };
            ids.push(id);
            staged.push(RegisteredL2 {
                id,
                stamp: stamp.clone(),
                candidate: candidate.clone(),
                syllables,
                published: false,
            });
        }
        // A registration is a whole batch, not an additive update. Removed tokens and
        // every earlier stamp disappear together only after all new readings validate.
        self.ai_commits.entries = staged;
        Ok(ids)
    }

    /// FFI invokes only after overlay installation and successful publication preparation.
    /// Unknown, partial or stale batches do not make any token selectable.
    pub fn publish_l2_candidates(
        &mut self,
        stamp: &L2RegistrationStamp,
        ids: &[u64],
    ) -> Result<(), L2TokenError> {
        self.validate_l2_stamp(stamp)?;
        let entries = &mut self.ai_commits.entries;
        if ids.is_empty()
            || entries.len() != ids.len()
            || ids
                .iter()
                .enumerate()
                .any(|(i, id)| ids.get(..i).is_some_and(|s| s.contains(id)))
            || entries
                .iter()
                .any(|e| e.stamp != *stamp || !ids.contains(&e.id))
        {
            return Err(L2TokenError::Unknown);
        }
        for entry in entries {
            entry.published = true;
        }
        Ok(())
    }

    pub fn discard_l2_candidates(
        &mut self,
        stamp: &L2RegistrationStamp,
    ) -> Result<(), L2TokenError> {
        // Rollback is idempotent even after generation/target changes. It must neither
        // mask the original publication failure nor erase a newer registration.
        self.ai_commits.entries.retain(|e| e.stamp != *stamp);
        Ok(())
    }

    pub(super) fn validate_l2_stamp(
        &self,
        stamp: &L2RegistrationStamp,
    ) -> Result<(), L2TokenError> {
        stamp.validate().map_err(|_| L2TokenError::Binding)?;
        if stamp != &self.l2_registration_stamp() {
            return Err(L2TokenError::Stale);
        }
        Ok(())
    }

    pub(super) fn validate_l2_reading(
        &self,
        candidate: &L2CandidateClaim,
        stamp: &L2RegistrationStamp,
    ) -> Result<Vec<u16>, L2TokenError> {
        candidate.validate().map_err(|_| L2TokenError::Reading)?;
        if candidate.key_span != stamp.remaining_key_span
            || candidate.proof_digest != candidate.digest_for(stamp)
            || candidate.proof_kind != ProofKind::Exact
        {
            return Err(L2TokenError::Binding);
        }
        let syllables: Vec<u16> = candidate
            .normalized_syllables
            .iter()
            .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
            .collect::<Result<_, _>>()?;
        if !crate::correction::exact_path_exists(self, self.keys(), &syllables)
            .map_err(|_| L2TokenError::Reading)?
            || !self.has_local_reading(&candidate.text, &syllables)
        {
            return Err(L2TokenError::Reading);
        }
        Ok(syllables)
    }

    /// Prefer whole-word proof, then per-character proof. Never trust provider pinyin.
    fn has_local_reading(&self, text: &str, syllables: &[u16]) -> bool {
        let lexicon = self.lexicon();
        if lexicon.find(syllables, text).is_some() {
            return true;
        }
        if text.chars().count() != syllables.len() {
            return false;
        }
        text.chars()
            .zip(syllables)
            .all(|(c, s)| lexicon.find(&[*s], &c.to_string()).is_some())
    }
}
