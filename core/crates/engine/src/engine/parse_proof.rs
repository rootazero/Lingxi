//! Read-only exact parse evidence for an L2 candidate whose declared pinyin
//! covers the current raw key span. It is an equality record over scheme edges,
//! not an assertion that the local lexicon contains the candidate text.
use super::Engine;
use crate::l2_token::L2TokenError;
use format::L2RegistrationStamp;
use format::ai_contract::{ByteSpan, L2CandidateClaim};
use format::parse_proof::{ParseProof, ReadingSpan, SyllableSpan};
use pinyin::{EdgeOptions, SpellingKind};

impl Engine {
    pub fn prove_l2_candidate(
        &self,
        candidate: &L2CandidateClaim,
        stamp: &L2RegistrationStamp,
    ) -> Result<ParseProof, L2TokenError> {
        self.validate_l2_stamp(stamp)?;
        let syllables = self.validate_l2_exact_coverage(candidate, stamp)?;
        let proof_syllables =
            if candidate.proof_kind == format::ai_contract::ProofKind::BoundedContinuation {
                candidate
                    .typed_syllables
                    .iter()
                    .map(|s| pinyin::syllable_id(s).ok_or(L2TokenError::Reading))
                    .collect::<Result<Vec<_>, _>>()?
            } else {
                syllables.clone()
            };
        let spans = self
            .exact_syllable_spans(&proof_syllables)
            .ok_or(L2TokenError::Reading)?;
        let syllable_path = candidate
            .typed_syllables
            .iter()
            .take(proof_syllables.len())
            .zip(spans)
            .map(|(s, (start, end))| SyllableSpan {
                syllable: s.clone(),
                key_span: ByteSpan {
                    start: stamp.remaining_key_span.start + start as u64,
                    end: stamp.remaining_key_span.start + end as u64,
                },
            })
            .collect();
        let proof = ParseProof {
            scheme: stamp.scheme.clone(),
            raw_digest: stamp.raw_key_digest,
            normalized_digest: stamp.normalized_key_digest,
            syllable_path,
            candidate_readings: vec![ReadingSpan {
                text: candidate.text.clone(),
                normalized_syllables: candidate.normalized_syllables.clone(),
                continuation_syllables: candidate.continuation_syllables.clone(),
                key_span: candidate.key_span,
            }],
            remaining_key_span: stamp.remaining_key_span,
            engine_instance: stamp.engine_instance,
            dictionary_epoch: stamp.dictionary_epoch,
        };
        proof.validate().map_err(|_| L2TokenError::Reading)?;
        Ok(proof)
    }

    fn exact_syllable_spans(&self, syllables: &[u16]) -> Option<Vec<(usize, usize)>> {
        let keys = self.keys();
        let mut layer = vec![(0usize, Vec::new())];
        for syllable in syllables {
            let mut next = Vec::new();
            for (offset, path) in layer {
                for edge in self
                    .config
                    .scheme
                    .edges_at(keys, offset, &EdgeOptions::PLAIN)
                {
                    if edge.kind != SpellingKind::Exact
                        || !edge.spec.is_exact()
                        || edge.spec.lo != *syllable
                    {
                        continue;
                    }
                    let end = offset.checked_add(usize::from(edge.len))?;
                    if end > keys.len() || next.iter().any(|(at, _)| *at == end) {
                        continue;
                    }
                    let mut updated = path.clone();
                    updated.push((offset, end));
                    next.push((end, updated));
                }
            }
            layer = next;
        }
        layer
            .into_iter()
            .find(|(end, _)| *end == keys.len())
            .map(|(_, path)| path)
    }
}
