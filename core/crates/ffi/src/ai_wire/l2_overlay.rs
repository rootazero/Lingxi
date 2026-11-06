//! Owned FFI view of an installed overlay, distinct from provider result kind=5.
//! Schema 3/kind 28: nested result bytes, token ids, L1 prefix/displaced base indices,
//! append index. Associations in the result carry request-scoped IDs
//! (1-based order); frame_id=request_id, never an L1 candidate identity.
use super::l2_codec::{L2_OWNED_WIRE_BYTES, L2_SCHEMA, decode_l2_result, encode_l2_result};
use super::{WireError, reader::Reader, writer::Writer};
use ai::{L2Overlay, l2_contract::L2Result};

pub const L2_OVERLAY_KIND: u32 = 28;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2OverlayView {
    pub result: L2Result,
    pub token_ids: Vec<u64>,
    pub l1_prefix: Vec<u32>,
    pub displaced_l1: Vec<u32>,
    pub append_index: u32,
    pub frame_generation: u64,
    pub associations: Vec<ai::l2_contract::ValidatedAssociation>,
}
impl L2OverlayView {
    pub(crate) fn from_installed(
        overlay: &L2Overlay,
        result: L2Result,
        token_ids: Vec<u64>,
        frame_generation: u64,
        baseline_count: usize,
    ) -> Result<Self, WireError> {
        let view = Self {
            result,
            token_ids,
            l1_prefix: overlay
                .l1_prefix()
                .iter()
                .map(|c| c.base_rank() as u32)
                .collect(),
            displaced_l1: overlay
                .displaced_l1()
                .iter()
                .map(|c| c.base_rank() as u32)
                .collect(),
            // Prefix is a bounded observation; appending still follows the entire native L1.
            append_index: u32::try_from(baseline_count).map_err(|_| WireError::Capacity)?,
            frame_generation,
            associations: overlay
                .associations()
                .iter()
                .map(|a| a.association().clone())
                .collect(),
        };
        view.validate()?;
        Ok(view)
    }
    fn validate(&self) -> Result<(), WireError> {
        self.result.validate_against(&self.result.request)?;
        if self.token_ids.len() != self.result.replacement_candidates.len()
            || self.token_ids.len() > 2
            || self.token_ids.contains(&0)
            || self
                .token_ids
                .iter()
                .enumerate()
                .any(|(i, id)| self.token_ids[..i].contains(id))
            || self.l1_prefix.len() > ai::MAX_CANDIDATE_ITEMS
            || !self.displaced_l1.is_empty()
            || self.l1_prefix.len() != (self.append_index as usize).min(ai::MAX_CANDIDATE_ITEMS)
            || self
                .l1_prefix
                .iter()
                .chain(&self.displaced_l1)
                .enumerate()
                .any(|(i, base)| *base as usize != i)
        {
            return Err(WireError::Capacity);
        }
        Ok(())
    }
}

pub fn encode_l2_overlay(view: &L2OverlayView) -> Result<Vec<u8>, WireError> {
    view.validate()?;
    let result = encode_l2_result(&view.result)?;
    let write = |w: &mut Writer| {
        w.u32(L2_SCHEMA)?;
        w.u32(L2_OVERLAY_KIND)?;
        w.bytes_v2(&result)?;
        w.list_bounded(&view.token_ids, 2, |w, id| w.u64(*id))?;
        w.list_bounded(&view.l1_prefix, ai::MAX_CANDIDATE_ITEMS, |w, i| w.u32(*i))?;
        w.list_bounded(&view.displaced_l1, 2, |w, i| w.u32(*i))?;
        w.u32(view.append_index)?;
        w.u64(view.frame_generation)?;
        w.list_bounded(&view.associations, 3, |w, a| {
            w.u64(a.identity.frame_id)?;
            w.u64(a.identity.id)?;
            w.digest(&a.identity.anchor_digest)?;
            w.u64(a.accept_token.request_id)?;
            w.u64(a.accept_token.frame_id)?;
            w.u64(a.accept_token.association_id)
        })
    };
    let mut measure = Writer::new_measure(L2_OWNED_WIRE_BYTES);
    write(&mut measure)?;
    let mut writer = Writer::new_alloc(L2_OWNED_WIRE_BYTES, measure.length());
    write(&mut writer)?;
    writer.into_bytes()
}

/// FFI consumers decode a value, never borrowed Rust overlay references.
pub fn decode_l2_overlay(bytes: &[u8]) -> Result<L2OverlayView, WireError> {
    let mut r = Reader::l2(bytes, L2_OVERLAY_KIND, L2_OWNED_WIRE_BYTES)?;
    let result = decode_l2_result(&r.bytes_v2(L2_OWNED_WIRE_BYTES)?)?;
    let mut view = L2OverlayView {
        result,
        token_ids: r.list_bounded(2, |r| r.u64())?,
        l1_prefix: r.list_bounded(ai::MAX_CANDIDATE_ITEMS, |r| r.u32())?,
        displaced_l1: r.list_bounded(2, |r| r.u32())?,
        append_index: r.u32()?,
        frame_generation: r.u64()?,
        associations: Vec::new(),
    };
    let bindings = r.list_bounded(3, |r| {
        Ok((
            r.u64()?,
            r.u64()?,
            r.digest()?,
            r.u64()?,
            r.u64()?,
            r.u64()?,
        ))
    })?;
    if bindings.len() != view.result.associations.len() {
        return Err(WireError::Capacity);
    }
    for (a, (frame_id, id, anchor_digest, request_id, token_frame, association_id)) in
        view.result.associations.iter().zip(bindings)
    {
        if anchor_digest != a.anchor.binding_digest()
            || frame_id != view.result.request.request_id
            || token_frame != frame_id
            || request_id != frame_id
            || association_id != id
            || id == 0
        {
            return Err(WireError::Tag);
        }
        view.associations
            .push(ai::l2_contract::ValidatedAssociation {
                kind: ai::l2_contract::AssociationKind::Association,
                identity: format::ai_contract::AssociationIdentity {
                    frame_id,
                    id,
                    source: format::ai_contract::CommitSource::Association,
                    text: a.text.clone(),
                    anchor_digest,
                },
                anchor: a.anchor.clone(),
                accept_token: ai::l2_contract::AssociationAcceptToken {
                    request_id,
                    frame_id: token_frame,
                    association_id,
                },
            });
    }
    r.finish()?;
    view.validate()?;
    Ok(view)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]
    use super::*;
    use ai::l2_contract::{
        Association, AssociationAcceptToken, AssociationAnchor, AssociationKind, AssociationMode,
        L2RequestStamp, L2Result, ValidatedAssociation,
    };
    use format::ai_contract::{
        AssociationIdentity, ByteSpan, CandidateSource, CommitSource, L2CandidateClaim, ProofKind,
        ValidatedL2Candidate,
    };

    /// Cross-language golden fixture: the exact kind=28 bytes the Rust encoder
    /// produces for `view()` below, plus the association binding digest the host
    /// derived from the request stamp. The Swift decoder test reads the same
    /// file, so a wire drift on either side fails loudly on both.
    const GOLDEN: &str = include_str!("../../tests/fixtures/l2_overlay_kind28.golden.hex");

    fn golden_lines() -> (String, String) {
        let mut lines = GOLDEN.trim().lines();
        let overlay = lines.next().expect("overlay hex line").trim().to_owned();
        let anchor = lines
            .next()
            .expect("anchor digest hex line")
            .trim()
            .to_owned();
        (overlay, anchor)
    }

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn stamp() -> L2RequestStamp {
        L2RequestStamp {
            schema_version: format::constants::AI_CONTRACT_SCHEMA,
            request_id: 9,
            session_id: 1,
            activation_id: 4,
            generation: 3,
            config_revision: 2,
            privacy_revision: 1,
            composition_revision: 3,
            raw_key_digest: [1; 32],
            normalized_key_digest: [2; 32],
            remaining_key_span: ByteSpan { start: 0, end: 3 },
            selected_prefix_digest: [3; 32],
            l1_revision: 1,
            l1_candidate_digest: [4; 32],
            engine_instance: 1,
            dictionary_epoch: 1,
            scheme: "quanpin".to_owned(),
            association_mode: AssociationMode::Enabled,
            context_revision: 1,
            context_digest: [5; 32],
        }
    }

    /// One L2 candidate, one association, one token: the smallest overlay that
    /// exercises the candidate placeholder slots *and* the association anchor.
    fn view() -> L2OverlayView {
        let stamp = stamp();
        let mut claim = L2CandidateClaim {
            text: "浩".to_owned(),
            normalized_syllables: vec!["hao".to_owned()],
            typed_syllables: vec!["hao".to_owned()],
            continuation_syllables: Vec::new(),
            key_span: stamp.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
        let candidate = ValidatedL2Candidate::from_wire(claim).expect("claim is well formed");
        let anchor = AssociationAnchor {
            composition_revision: stamp.composition_revision,
            remaining_key_digest: stamp.normalized_key_digest,
            context_revision: stamp.context_revision,
            context_digest: stamp.context_digest,
        };
        let association = Association {
            text: "继续".to_owned(),
            anchor: anchor.clone(),
        };
        let validated = ValidatedAssociation {
            kind: AssociationKind::Association,
            identity: AssociationIdentity {
                frame_id: stamp.request_id,
                id: 1,
                source: CommitSource::Association,
                text: "继续".to_owned(),
                anchor_digest: anchor.binding_digest(),
            },
            anchor,
            accept_token: AssociationAcceptToken {
                request_id: stamp.request_id,
                frame_id: stamp.request_id,
                association_id: 1,
            },
        };
        L2OverlayView {
            result: L2Result {
                schema_version: format::constants::AI_CONTRACT_SCHEMA,
                request: stamp,
                replacement_candidates: vec![candidate],
                associations: vec![association],
                sentence_candidate: None,
                decision: None,
            },
            token_ids: vec![41],
            l1_prefix: vec![0, 1, 2],
            displaced_l1: Vec::new(),
            append_index: 3,
            frame_generation: 7,
            associations: vec![validated],
        }
    }

    #[test]
    fn golden_overlay_bytes_match_the_shared_cross_language_fixture() {
        let (overlay_hex, anchor_hex) = golden_lines();
        let encoded = encode_l2_overlay(&view()).expect("overlay encodes");
        assert_eq!(hex(&encoded), overlay_hex);
        let decoded = decode_l2_overlay(&encoded).expect("overlay decodes");
        assert_eq!(
            hex(&decoded.associations[0].identity.anchor_digest),
            anchor_hex,
            "the anchor binding digest is derived from the request stamp"
        );
    }

    /// Production-shaped overlays: no associations, validated proof kinds and
    /// an appended decision. Swift consumes these exact bytes, not a second encoder.
    #[test]
    fn golden_overlay_decisions_match_the_shared_cross_language_fixture() {
        let cases = [
            (ProofKind::Exact, "浩", vec!["hao"], vec!["hao"], vec![]),
            (
                ProofKind::Correction,
                "浩",
                vec!["gao"],
                vec!["hao"],
                vec![],
            ),
            (
                ProofKind::BoundedContinuation,
                "好的",
                vec!["hao"],
                vec!["hao", "de"],
                vec!["de"],
            ),
            (
                ProofKind::ExpressionCompletion,
                "床前明月光",
                vec!["chuang", "qian", "ming", "yue"],
                vec!["chuang", "qian", "ming", "yue", "guang"],
                vec!["guang"],
            ),
        ];
        let lines = cases.map(|(kind, text, typed, normalized, continuation)| {
            let mut source = view();
            source.result.associations.clear();
            source.associations.clear();
            let mut claim = L2CandidateClaim {
                text: text.to_owned(),
                typed_syllables: typed.into_iter().map(String::from).collect(),
                normalized_syllables: normalized.into_iter().map(String::from).collect(),
                continuation_syllables: continuation.into_iter().map(String::from).collect(),
                key_span: source.result.request.remaining_key_span,
                proof_digest: [0; 32],
                proof_kind: kind,
                source: CandidateSource::L2Candidate,
            };
            claim.proof_digest = claim.digest_for(&source.result.request.registration_stamp());
            source.result.replacement_candidates =
                vec![ValidatedL2Candidate::from_wire(claim).expect("valid candidate")];
            let decision_offset = encode_l2_result(&source.result).unwrap().len();
            source.result.decision = Some(ai::DecisionClaim {
                action: if kind == ProofKind::Correction {
                    ai::DECISION_ACTION_PROMOTE
                } else {
                    ai::DECISION_ACTION_SUPPLEMENT
                },
                target: text.to_owned(),
                pinyin: source.result.replacement_candidates[0]
                    .normalized_syllables
                    .join(" "),
                span: (kind != ProofKind::Exact)
                    .then_some(source.result.request.remaining_key_span),
                quote: "好".to_owned(),
                model_confidence_bits: 0.5f32.to_bits(),
            });
            let encoded = encode_l2_overlay(&source).expect("overlay encodes");
            assert_eq!(
                decode_l2_overlay(&encoded).expect("overlay decodes"),
                source
            );
            format!("{decision_offset} {}", hex(&encoded))
        });
        assert_eq!(
            lines.join("\n"),
            include_str!("../../tests/fixtures/l2_overlay_decisions.golden.hex").trim()
        );
    }

    #[test]
    fn overlay_round_trip_rebuilds_candidate_and_association_identity() {
        let source = view();
        let encoded = encode_l2_overlay(&source).expect("overlay encodes");
        let decoded = decode_l2_overlay(&encoded).expect("overlay decodes");
        assert_eq!(decoded.token_ids, source.token_ids);
        assert_eq!(decoded.l1_prefix, source.l1_prefix);
        assert_eq!(decoded.append_index, source.append_index);
        assert_eq!(decoded.frame_generation, source.frame_generation);
        let candidate = &decoded.result.replacement_candidates[0];
        assert_eq!(candidate.text, "浩");
        assert_eq!(
            candidate.key_span, source.result.request.remaining_key_span,
            "host rebuilds the key span from the request stamp"
        );
        assert_eq!(candidate.source, CandidateSource::L2Candidate);
        assert_eq!(candidate.proof_kind, ProofKind::Exact);
        assert_eq!(
            candidate.proof_digest, source.result.replacement_candidates[0].proof_digest,
            "host rebuilds the proof from the request stamp"
        );
        let association = &decoded.result.associations[0];
        assert_eq!(association.text, "继续");
        assert_eq!(
            association.anchor.composition_revision,
            source.result.request.composition_revision
        );
        assert_eq!(
            association.anchor.remaining_key_digest,
            source.result.request.normalized_key_digest
        );
        assert_eq!(
            association.anchor.context_revision,
            source.result.request.context_revision
        );
        assert_eq!(
            association.anchor.context_digest,
            source.result.request.context_digest
        );
        assert_eq!(decoded.associations.len(), 1);
        assert_eq!(
            decoded.associations[0].identity.anchor_digest,
            source.associations[0].identity.anchor_digest
        );
        assert_eq!(
            decoded.associations[0].accept_token,
            source.associations[0].accept_token
        );
    }
}
