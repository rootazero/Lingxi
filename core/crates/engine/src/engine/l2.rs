//! Non-Track-A registration, proof revalidation and publication gate.
#[cfg(test)]
mod tests;
use super::Engine;
use super::learning::ExpressionReading;
use crate::l2_token::{L2TokenError, RegisteredL2, issue_id};
use crate::types::Frame;
use crate::{CommittedSegment, LastWord, SegmentSource};
use format::ai_contract::{ByteSpan, L2CandidateClaim, ProofKind, canonical_key_digest, digest};
use format::constants::L2_MAX_CANDIDATES;
use format::{L2RegistrationStamp, ValidatedL2Candidate};

impl Engine {
    /// L2 请求提示只从当前 L1 音节边界推导；不完整/原始键不猜读音。
    /// 这是请求提示，不授予任何候选身份；返回词仍须经过 prove_l2_candidate。
    pub fn l2_request_pinyin(&self) -> Option<String> {
        if self.is_wubi86() || self.auxiliary.is_active() {
            return None;
        }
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
        let scheme = if self.is_wubi86() {
            std::borrow::Cow::Borrowed("wubi86")
        } else {
            self.config.scheme.protocol_key()
        };
        L2RegistrationStamp {
            composition_revision: self.revision,
            generation: self.revision,
            engine_instance: self.ai_commits.instance,
            dictionary_epoch: u64::from(self.user_epoch),
            scheme: scheme.to_string(),
            raw_key_digest: digest(self.keys()),
            normalized_key_digest: canonical_key_digest(&scheme, self.keys()),
            remaining_key_span: ByteSpan {
                start: start as u64,
                end: self.composition.total_keys() as u64,
            },
            context_revision: self.ai_commits.context_revision,
        }
    }

    /// Exact span proof plus positive local word/character readings; no legacy OOV allowance.
    /// Read-only admission for policies that require strictly proven existing L1 readings.
    pub fn prove_l2_candidate_strict(
        &self,
        candidate: &L2CandidateClaim,
        stamp: &L2RegistrationStamp,
    ) -> Result<format::parse_proof::ParseProof, L2TokenError> {
        if candidate.proof_kind != ProofKind::Exact {
            return Err(L2TokenError::Reading);
        }
        let proof = self.prove_l2_candidate(candidate, stamp)?;
        let syllables = candidate
            .normalized_syllables
            .iter()
            .map(|syllable| pinyin::syllable_id(syllable).ok_or(L2TokenError::Reading))
            .collect::<Result<Vec<_>, _>>()?;
        self.has_local_reading(&candidate.text, &syllables)
            .then_some(proof)
            .ok_or(L2TokenError::Reading)
    }

    fn has_local_reading(&self, text: &str, syllables: &[u16]) -> bool {
        let lexicon = self.lexicon();
        lexicon.find(syllables, text).is_some()
            || text.chars().zip(syllables).all(|(character, syllable)| {
                let mut buffer = [0; 4];
                lexicon
                    .find(
                        std::slice::from_ref(syllable),
                        character.encode_utf8(&mut buffer),
                    )
                    .is_some()
            })
    }

    pub(super) fn l2_expression_reading(&self, entry: &RegisteredL2) -> ExpressionReading {
        match entry.candidate.proof_kind {
            ProofKind::BoundedContinuation | ProofKind::ContextSentence => {
                ExpressionReading::Ineligible
            }
            ProofKind::Exact | ProofKind::DeterministicNormalized => {
                if self.has_local_reading(&entry.candidate.text, &entry.syllables) {
                    ExpressionReading::Exact
                } else {
                    ExpressionReading::Ineligible
                }
            }
            // Coverage validation already proves the complete normalized reading locally.
            ProofKind::Correction | ProofKind::ExpressionCompletion => {
                ExpressionReading::Normalized
            }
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
            let syllables = self.validate_l2_exact_coverage(candidate, stamp)?;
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
        if self.is_wubi86() {
            return Err(L2TokenError::Reading);
        }
        stamp.validate().map_err(|_| L2TokenError::Binding)?;
        if stamp != &self.l2_registration_stamp() {
            return Err(L2TokenError::Stale);
        }
        Ok(())
    }

    /// Proof of `exact input-to-pinyin coverage`, **not** a claim that the local
    /// lexicon knows this word.
    ///
    /// L2 exists to cover exactly what the local dictionary lacks, so a candidate
    /// must NOT be required to exist in the Lexicon (whole word or per-character).
    /// What Rust proves is narrower and still meaningful: the declared canonical
    /// syllable sequence spells out the *entire* current raw key span through
    /// exact scheme edges, bound to the live registration stamp by digest and
    /// span. Rejecting candidates whose text is unknown locally would make every
    /// OOV AI suggestion unprovable, which is the bug this gate fixes.
    ///
    /// Text/syllable *correspondence* (which hanzi really reads like this) is
    /// established upstream: Swift normalizes provider pinyin strictly and only
    /// forwards claims whose pinyin equals the requested whole-syllable sequence.
    /// Count configured fuzzy substitutions between the user's typed syllables and the
    /// provider's canonical reading. Insertions, deletions, and unconfigured substitutions
    /// are not pronunciation corrections and fail closed.
    fn fuzzy_correction_distance(&self, typed: &[String], normalized: &[String]) -> Option<usize> {
        if typed.len() != normalized.len() {
            return None;
        }
        typed
            .iter()
            .zip(normalized)
            .try_fold(0, |distance, (typed, normalized)| {
                if typed == normalized {
                    return Some(distance);
                }
                let typed_id = pinyin::syllable_id(typed)?;
                let normalized_id = pinyin::syllable_id(normalized)?;
                if pinyin::fuzzy_of(typed_id, self.config.fuzzy)
                    .any(|candidate| candidate == normalized_id)
                {
                    Some(distance + 1)
                } else {
                    None
                }
            })
    }

    pub(super) fn validate_l2_exact_coverage(
        &self,
        candidate: &L2CandidateClaim,
        stamp: &L2RegistrationStamp,
    ) -> Result<Vec<u16>, L2TokenError> {
        // Structural constraints stay: Han-only text, length/control characters,
        // canonical syllables, L2 source.
        candidate.validate().map_err(|_| L2TokenError::Reading)?;
        if candidate.key_span != stamp.remaining_key_span
            || candidate.proof_digest != candidate.digest_for(stamp)
        {
            return Err(L2TokenError::Binding);
        }

        // ProofKind determines validation strategy:
        // - Exact: normalized_syllables must exactly match user input (existing behavior)
        // - Correction: normalized_syllables are the correct reading; typed_syllables
        //   are user's potentially-wrong input. Allow up to 3 syllable differences.
        match candidate.proof_kind {
            ProofKind::Exact | ProofKind::DeterministicNormalized => {
                // Exact mode: normalized_syllables must match user input
                let syllables: Vec<u16> = candidate
                    .normalized_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;
                if !crate::correction::exact_path_exists(self, self.keys(), &syllables)
                    .map_err(|_| L2TokenError::Reading)?
                {
                    return Err(L2TokenError::Reading);
                }
                let lexicon = self.lexicon();
                if lexicon.find(&syllables, &candidate.text).is_some() {
                    return Ok(syllables);
                }
                let mismatched: Vec<char> = candidate
                    .text
                    .chars()
                    .zip(&syllables)
                    .filter(|(character, syllable)| {
                        let mut buffer = [0; 4];
                        lexicon
                            .find(
                                std::slice::from_ref(*syllable),
                                character.encode_utf8(&mut buffer),
                            )
                            .is_none()
                    })
                    .map(|(character, _)| character)
                    .collect();
                // Reject only when every character is locally known and some declared reading
                // differs; any unknown (OOV) character keeps the original admission.
                if !mismatched.is_empty() && self.all_characters_have_local_reading(mismatched) {
                    return Err(L2TokenError::Reading);
                }
                Ok(syllables)
            }
            ProofKind::Correction => {
                // Correction mode: normalized_syllables are correct reading,
                // typed_syllables are user's input (may differ)
                let typed = &candidate.typed_syllables;
                let normalized = &candidate.normalized_syllables;

                // Verify normalized syllables are valid
                let syllables: Vec<u16> = normalized
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;

                // Verify typed syllables exist on user's key path
                let typed_ids: Vec<u16> = typed
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;
                if !crate::correction::exact_path_exists(self, self.keys(), &typed_ids)
                    .map_err(|_| L2TokenError::Reading)?
                {
                    return Err(L2TokenError::Reading);
                }

                let Some(distance) = self.fuzzy_correction_distance(typed, normalized) else {
                    return Err(L2TokenError::Reading);
                };
                if distance == 0 || distance > 3 {
                    return Err(L2TokenError::Reading);
                }
                // Legal syllable IDs alone do not prove the candidate's Han reading.
                // Known words take the fast path; OOV phrases need local single-character readings.
                if !self.has_local_reading(&candidate.text, &syllables) {
                    return Err(L2TokenError::Reading);
                }

                Ok(syllables)
            }
            ProofKind::ContextSentence => {
                let typed_ids = candidate
                    .typed_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<Vec<_>, _>>()?;
                if !crate::correction::exact_path_exists(self, self.keys(), &typed_ids)
                    .map_err(|_| L2TokenError::Reading)?
                {
                    return Err(L2TokenError::Reading);
                }
                let syllables = candidate
                    .normalized_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<Vec<_>, _>>()?;
                // Sentences may be OOV as a whole. Every Han character must
                // still have a dictionary reading; no provider reading is trusted.
                if self.lexicon().find(&syllables, &candidate.text).is_none()
                    && !candidate
                        .text
                        .chars()
                        .zip(&syllables)
                        .all(|(character, syllable)| {
                            self.lexicon()
                                .find(std::slice::from_ref(syllable), &character.to_string())
                                .is_some()
                        })
                {
                    return Err(L2TokenError::Reading);
                }
                Ok(syllables)
            }
            ProofKind::ExpressionCompletion => {
                let typed_ids = candidate
                    .typed_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<Vec<_>, _>>()?;
                if !crate::correction::exact_path_exists(self, self.keys(), &typed_ids)
                    .map_err(|_| L2TokenError::Reading)?
                {
                    return Err(L2TokenError::Reading);
                }
                let syllables = candidate
                    .normalized_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<Vec<_>, _>>()?;
                // Every character must match its declared reading exactly. Unlike
                // ContextSentence there is no whole-text or OOV escape: a completion
                // is only admitted when the local lexicon proves each character.
                let lexicon = self.lexicon();
                if !candidate
                    .text
                    .chars()
                    .zip(&syllables)
                    .all(|(character, syllable)| {
                        let mut buffer = [0; 4];
                        lexicon
                            .find(
                                std::slice::from_ref(syllable),
                                character.encode_utf8(&mut buffer),
                            )
                            .is_some()
                    })
                {
                    return Err(L2TokenError::Reading);
                }
                Ok(syllables)
            }
            ProofKind::BoundedContinuation => {
                // BoundedContinuation mode:
                // - typed_syllables → prefix word (must be on user's key path)
                // - continuation_syllables → suffix word (must be in lexicon)
                // - full text = prefix + suffix (must be valid compound)
                let typed = &candidate.typed_syllables;
                let continuation = &candidate.continuation_syllables;
                let normalized = &candidate.normalized_syllables;

                if typed.is_empty() || continuation.is_empty() {
                    return Err(L2TokenError::Reading);
                }

                // Verify typed syllables (prefix) exist on user's key path
                let typed_ids: Vec<u16> = typed
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;
                if !crate::correction::exact_path_exists(self, self.keys(), &typed_ids)
                    .map_err(|_| L2TokenError::Reading)?
                {
                    return Err(L2TokenError::Reading);
                }

                if continuation.len() > 2
                    || normalized.len() != typed.len() + continuation.len()
                    || normalized[..typed.len()] != typed[..]
                {
                    return Err(L2TokenError::Reading);
                }

                // Verify continuation syllables are valid
                let continuation_ids: Vec<u16> = continuation
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;

                // Extract prefix and suffix text
                let text_chars: Vec<char> = candidate.text.chars().collect();
                if text_chars.len() != typed.len() + continuation.len() {
                    return Err(L2TokenError::Reading);
                }
                let prefix_text: String = text_chars.iter().take(typed.len()).collect();
                let suffix_text: String = text_chars.iter().skip(typed.len()).collect();

                // Verify prefix is in lexicon with typed_syllables
                if self.lexicon().find(&typed_ids, &prefix_text).is_none() {
                    return Err(L2TokenError::Reading);
                }

                // Verify suffix is in lexicon with continuation_syllables
                if self
                    .lexicon()
                    .find(&continuation_ids, &suffix_text)
                    .is_none()
                {
                    return Err(L2TokenError::Reading);
                }

                // Verify the full normalized reading, but allow the composition itself
                // to be outside the local lexicon: L2 exists to supplement L1. Prefix
                // and suffix each have local reading proof, and this sequence binds
                // their concatenation.
                let syllables: Vec<u16> = normalized
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<_, _>>()?;
                Ok(syllables)
            }
        }
    }

    /// One bounded pass over single-syllable keys answers "has any local reading" for
    /// every pending character at once, instead of one full syllable scan per character.
    fn all_characters_have_local_reading(&self, mut pending: Vec<char>) -> bool {
        pending.sort_unstable();
        pending.dedup();
        let lexicon = self.lexicon();
        let single = |text: Option<&str>| {
            let mut chars = text?.chars();
            chars.next().filter(|_| chars.next().is_none())
        };
        (0..pinyin::SYLLABLE_COUNT as u16).any(|syllable| {
            let specs = [pinyin::SyllableSpec::exact(syllable)];
            let base = lexicon
                .base
                .lookup(&specs)
                .into_iter()
                .map(|id| lexicon.base.text(id));
            let domain = lexicon.domain.into_iter().flat_map(|domain| {
                domain
                    .lookup(&specs)
                    .into_iter()
                    .filter(|&index| index & crate::lexicon::DOMAIN_WORD_TAG == 0)
                    .map(move |index| domain.text(index))
            });
            let user = lexicon.user.into_iter().flat_map(|user| {
                user.lookup(&specs)
                    .into_iter()
                    .filter(|&index| index < crate::lexicon::USER_WORD_TAG)
                    .map(move |index| user.text(index))
            });
            base.chain(domain)
                .chain(user)
                .filter_map(single)
                .for_each(|character| {
                    if let Ok(index) = pending.binary_search(&character) {
                        pending.remove(index);
                    }
                });
            pending.is_empty()
        })
    }

    pub fn validate_l2_continuation_suffix(
        &self,
        text: &str,
        syllables: &[String],
    ) -> Result<Vec<u16>, L2TokenError> {
        if self.is_wubi86()
            || text.is_empty()
            || !text.chars().all(format::ai_contract::is_han)
            || text.chars().count() != syllables.len()
            || syllables.is_empty()
        {
            return Err(L2TokenError::Reading);
        }
        let ids = syllables
            .iter()
            .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
            .collect::<Result<Vec<_>, _>>()?;
        if self.lexicon().find(&ids, text).is_none() {
            return Err(L2TokenError::Reading);
        }
        Ok(ids)
    }

    ///
    /// 默认**不学习**：AI 词不写入 L1 学习层，除非宿主显式上报用户学习开关并通过
    /// [`Self::select_l2_candidate_with_learning`] 传入 `true`，且引擎学习本身开启。
    /// 失败（未知 / 过期 / 已消费 / 完整 key path 覆盖不符）不提交、不学习、不清注册表。
    pub fn select_l2_candidate(&mut self, token_id: u64) -> Result<Frame, L2TokenError> {
        self.select_l2_candidate_with_learning(token_id, false)
    }

    /// 显式用户学习开关的唯一入口。`learn` 只是许可，不与引擎 `learning` 取反。
    pub fn select_l2_candidate_with_learning(
        &mut self,
        token_id: u64,
        learn: bool,
    ) -> Result<Frame, L2TokenError> {
        self.select_l2_candidate_with_intent(token_id, learn, crate::SelectionIntent::Passive)
    }

    pub fn select_l2_candidate_with_intent(
        &mut self,
        token_id: u64,
        learn: bool,
        intent: crate::SelectionIntent,
    ) -> Result<Frame, L2TokenError> {
        // 1. published token + 完整 stamp。注册表按 batch 整体替换，因此旧 token 只会
        //    在这里返回 Unknown，绝不会命中新 stamp 的条目。
        let entry = self
            .ai_commits
            .entries
            .iter()
            .find(|entry| entry.id == token_id && entry.published)
            .ok_or(L2TokenError::Unknown)?;
        let stamp = entry.stamp.clone();
        let candidate = entry.candidate.clone();
        let syllables = entry.syllables.clone();
        // 2. 过期（合成/上下文/词表 epoch 变化）与重证明：exact 全 span 的输入→拼音覆盖。
        //    词条本身允许在本地词库之外——L2 的意义正是补词库短板。
        self.validate_l2_stamp(&stamp)?;
        self.validate_l2_exact_coverage(&candidate, &stamp)?;
        if syllables.is_empty() {
            return Err(L2TokenError::Reading);
        }
        let last = {
            let lexicon = self.lexicon();
            lexicon
                .find(&syllables, &candidate.text)
                .and_then(|id| LastWord::of(id, &lexicon))
        };
        let reading = self.l2_expression_reading(entry);
        // 3. 与 L1 选择同一条 finish_commit 路径（Frame.commit、末词、settle 一致）。
        self.advance_revision();
        let commit = self.composition.committed_text() + &candidate.text;
        let mut segments = self.composition.committed_segments();
        let selected = CommittedSegment {
            text: candidate.text.clone(),
            syllables,
            source: SegmentSource::L2Candidate,
            selected: true,
        };
        segments.push(selected);
        self.pending_usage = Some(crate::engine::learning::usage_delta(
            &segments,
            statistics::EnglishCommitKind::Candidate,
        ));
        let confirmed_expression =
            self.finish_commit_gated(segments, last, learn && self.learning, intent, reading);
        // token 消费一次性：提交成功后整批注册表失效（重复选择即 Unknown）。
        self.ai_commits.entries.clear();
        let mut frame = self.frame();
        frame.commit = Some(commit);
        frame.confirmed_expression = confirmed_expression;
        frame.usage = self.pending_usage.take();
        Ok(frame)
    }
}
