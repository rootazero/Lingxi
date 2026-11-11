//! Local-only numeric context scores. This wire is independent from the legacy L2 result.

use crate::ai_abi::LxAiResult;
use ai::TrackBCError;
use ai::l2_contract::L2RequestStamp;

use super::l2_codec::{encode_v2_l2, read_stamp, write_stamp};
use super::reader::Reader;
use super::{WireError, check_bytes, check_layout};

/// Dedicated local score result kind. Legacy L2 results remain kind 5.
pub const LOCAL_CONTEXT_SCORE_RESULT_KIND: u32 = 6;
/// Maximum bytes for any local score envelope.
pub const LOCAL_CONTEXT_SCORE_WIRE_BYTES: usize = 16 * 1024;
/// Maximum number of source-bound scores in one local preview.
pub const LOCAL_CONTEXT_SCORE_MAX_ITEMS: usize = 12;
/// Each score is a fixed digest plus two IEEE754 little-endian f32 values.
pub const LOCAL_CONTEXT_SCORE_ITEM_BYTES: usize = 40;

#[derive(Clone, Debug, PartialEq)]
pub struct LocalContextScoreResult {
    pub request: L2RequestStamp,
    pub model_digest: [u8; 32],
    pub policy_version: u32,
    pub context_digest: [u8; 32],
    pub scores: Vec<LocalCandidateScore>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LocalCandidateScore {
    pub source_digest: [u8; 32],
    pub with_context: f32,
    pub without_context: f32,
}

pub fn encode_local_context_score(result: &LocalContextScoreResult) -> Result<Vec<u8>, WireError> {
    validate(result)?;
    encode_v2_l2(
        LOCAL_CONTEXT_SCORE_RESULT_KIND,
        LOCAL_CONTEXT_SCORE_WIRE_BYTES,
        |writer| {
            write_stamp(writer, &result.request)?;
            writer.digest(&result.model_digest)?;
            writer.u32(result.policy_version)?;
            writer.digest(&result.context_digest)?;
            writer.count(result.scores.len())?;
            for score in &result.scores {
                writer.digest(&score.source_digest)?;
                writer.u32(score.with_context.to_bits())?;
                writer.u32(score.without_context.to_bits())?;
            }
            Ok(())
        },
    )
}

pub fn decode_local_context_score(bytes: &[u8]) -> Result<LocalContextScoreResult, WireError> {
    let mut reader = Reader::l2(
        bytes,
        LOCAL_CONTEXT_SCORE_RESULT_KIND,
        LOCAL_CONTEXT_SCORE_WIRE_BYTES,
    )?;
    let request = read_stamp(&mut reader)?;
    let model_digest = reader.digest()?;
    let policy_version = reader.u32()?;
    let context_digest = reader.digest()?;
    let count = reader.count(
        LOCAL_CONTEXT_SCORE_MAX_ITEMS,
        LOCAL_CONTEXT_SCORE_ITEM_BYTES,
    )?;
    let mut scores = Vec::with_capacity(count);
    for _ in 0..count {
        scores.push(LocalCandidateScore {
            source_digest: reader.digest()?,
            with_context: f32::from_bits(reader.u32()?),
            without_context: f32::from_bits(reader.u32()?),
        });
    }
    reader.finish()?;
    let result = LocalContextScoreResult {
        request,
        model_digest,
        policy_version,
        context_digest,
        scores,
    };
    validate(&result)?;
    Ok(result)
}

/// Decode a native result after the caller has established the pending-local authorization.
/// The native kind and the nested schema/tag are both checked here before any score is used.
pub fn decode_local_context_score_result(
    result: &LxAiResult,
    payload: &[u8],
) -> Result<LocalContextScoreResult, WireError> {
    check_layout::<LxAiResult>(result.size, result.version)?;
    if result.kind != LOCAL_CONTEXT_SCORE_RESULT_KIND {
        return Err(WireError::Tag);
    }
    if result.status != 0
        || result.error_code != 0
        || result.reserved0 != 0
        || result.reserved1 != 0
    {
        return Err(WireError::Header);
    }
    check_bytes(result.payload, payload, LOCAL_CONTEXT_SCORE_WIRE_BYTES)?;
    check_bytes(result.proof, &[], 0)?;
    decode_local_context_score(payload)
}

fn validate(result: &LocalContextScoreResult) -> Result<(), WireError> {
    result.request.validate().map_err(|_| WireError::Header)?;
    if result.scores.len() > LOCAL_CONTEXT_SCORE_MAX_ITEMS {
        return Err(WireError::Capacity);
    }
    for (index, score) in result.scores.iter().enumerate() {
        if !score.with_context.is_finite() || !score.without_context.is_finite() {
            return Err(WireError::Domain(TrackBCError::Result));
        }
        if result.scores[..index]
            .iter()
            .any(|previous| previous.source_digest == score.source_digest)
        {
            return Err(WireError::Domain(TrackBCError::Result));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::l2_codec::L2_RESULT_KIND;
    use super::*;
    use crate::abi::LxBytes;
    use crate::ai_abi::{LxAiIdentity, LxAiResult};
    use ai::l2_contract::AssociationMode;

    #[test]
    fn local_context_score_fixture_round_trips_twelve_items() {
        let value = fixture(12);
        let bytes = encode_local_context_score(&value).expect("fixture encodes");
        assert_eq!(
            u32::from_le_bytes(bytes[..4].try_into().unwrap()),
            super::super::L2_SCHEMA
        );
        assert_eq!(
            u32::from_le_bytes(bytes[4..8].try_into().unwrap()),
            LOCAL_CONTEXT_SCORE_RESULT_KIND
        );
        assert_eq!(
            decode_local_context_score(&bytes).expect("fixture decodes"),
            value
        );
    }

    #[test]
    fn fixture_matches_swift_golden_bytes() {
        // Independently packed LE fixture, shared verbatim with the Swift codec test.
        let golden = concat!(
            "04000000060000000100000007000000000000000100000000000000020000000000000003000000",
            "00000000040000000000000005000000000000000600000000000000010101010101010101010101",
            "01010101010101010101010101010101010101010202020202020202020202020202020202020202",
            "02020202020202020202020200000000000000000200000000000000030303030303030303030303",
            "03030303030303030303030303030303030303030800000000000000040404040404040404040404",
            "040404040404040404040404040404040404040409000000000000000a0000000000000007000000",
            "7175616e70696e00000000000b000000000000000505050505050505050505050505050505050505",
            "05050505050505050505050509090909090909090909090909090909090909090909090909090909",
            "09090909010000000808080808080808080808080808080808080808080808080808080808080808",
            "0100000001010101010101010101010101010101010101010101010101010101010101010000a0bf",
            "000020c0",
        );
        let bytes = encode_local_context_score(&fixture(1)).unwrap();
        let hex: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
        assert_eq!(hex, golden);
    }

    #[test]
    fn schema_and_stamp_padding_must_match() {
        let bytes = encode_local_context_score(&fixture(1)).unwrap();
        let mut wrong_schema = bytes.clone();
        wrong_schema[..4].copy_from_slice(&3u32.to_le_bytes());
        assert_eq!(
            decode_local_context_score(&wrong_schema),
            Err(WireError::Schema)
        );
        let mut padding = bytes;
        padding[247] = 1; // Final alignment byte after the stamp's "quanpin" string.
        assert_eq!(
            decode_local_context_score(&padding),
            Err(WireError::Padding)
        );
    }

    #[test]
    fn thirteen_scores_are_rejected() {
        let value = fixture(13);
        assert_eq!(encode_local_context_score(&value), Err(WireError::Capacity));

        let mut twelve = encode_local_context_score(&fixture(12)).expect("fixture encodes");
        twelve[score_start_offset() - 4..score_start_offset()]
            .copy_from_slice(&13u32.to_le_bytes());
        assert_eq!(
            decode_local_context_score(&twelve),
            Err(WireError::Capacity)
        );
    }

    #[test]
    fn truncated_trailing_nonfinite_and_duplicate_scores_are_rejected() {
        let value = fixture(2);
        let bytes = encode_local_context_score(&value).expect("fixture encodes");

        assert_eq!(
            decode_local_context_score(&bytes[..bytes.len() - 1]),
            Err(WireError::Truncated)
        );

        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(
            decode_local_context_score(&trailing),
            Err(WireError::Trailing)
        );

        let mut oversized = bytes.clone();
        oversized.resize(LOCAL_CONTEXT_SCORE_WIRE_BYTES + 1, 0);
        assert_eq!(
            decode_local_context_score(&oversized),
            Err(WireError::Capacity)
        );

        for invalid in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            for column in [32, 36] {
                let mut nonfinite = bytes.clone();
                let offset = score_start_offset() + column;
                nonfinite[offset..offset + 4].copy_from_slice(&invalid.to_bits().to_le_bytes());
                assert_eq!(
                    decode_local_context_score(&nonfinite),
                    Err(WireError::Domain(TrackBCError::Result))
                );
            }
        }

        let mut duplicate = bytes;
        let first = score_start_offset();
        let second = first + LOCAL_CONTEXT_SCORE_ITEM_BYTES;
        let first_digest = duplicate[first..first + 32].to_owned();
        duplicate[second..second + 32].copy_from_slice(&first_digest);
        assert_eq!(
            decode_local_context_score(&duplicate),
            Err(WireError::Domain(TrackBCError::Result))
        );
    }

    #[test]
    fn old_l2_kind_five_cannot_decode_numeric_scores() {
        let value = fixture(1);
        let mut bytes = encode_local_context_score(&value).expect("fixture encodes");
        bytes[4..8].copy_from_slice(&L2_RESULT_KIND.to_le_bytes());
        assert_eq!(decode_local_context_score(&bytes), Err(WireError::Tag));
    }

    #[test]
    fn native_kind_six_and_inner_kind_six_must_match() {
        let bytes = encode_local_context_score(&fixture(1)).expect("fixture encodes");
        let empty_bytes = LxBytes {
            ptr: core::ptr::null(),
            len: 0,
            _pad: 0,
        };
        let mut native = LxAiResult {
            size: core::mem::size_of::<LxAiResult>() as u32,
            version: crate::LX_ABI_VERSION,
            identity: LxAiIdentity {
                session_id: 1,
                generation: 3,
                request_id: 7,
                cohort_id: 0,
                client_token: 0,
                activation_token: 2,
                input_epoch: 0,
                composition_revision: 6,
                context_revision: 11,
                candidate_revision: 8,
                publication_revision: 0,
                anchor_revision: 0,
                frame_generation: 0,
                transaction_id: 0,
                apply_nonce: 0,
            },
            status: 0,
            kind: LOCAL_CONTEXT_SCORE_RESULT_KIND,
            error_code: 0,
            payload: LxBytes {
                ptr: bytes.as_ptr(),
                len: bytes.len() as u32,
                _pad: 0,
            },
            proof: empty_bytes,
            reserved0: 0,
            reserved1: 0,
        };
        assert!(decode_local_context_score_result(&native, &bytes).is_ok());
        native.status = 1;
        assert_eq!(
            decode_local_context_score_result(&native, &bytes),
            Err(WireError::Header)
        );
        native.status = 0;
        native.error_code = 1;
        assert_eq!(
            decode_local_context_score_result(&native, &bytes),
            Err(WireError::Header)
        );
        native.error_code = 0;
        native.kind = L2_RESULT_KIND;
        assert_eq!(
            decode_local_context_score_result(&native, &bytes),
            Err(WireError::Tag)
        );
    }

    fn fixture(count: usize) -> LocalContextScoreResult {
        LocalContextScoreResult {
            request: stamp(),
            model_digest: [9; 32],
            policy_version: 1,
            context_digest: [8; 32],
            scores: (0..count)
                .map(|index| LocalCandidateScore {
                    source_digest: [index as u8 + 1; 32],
                    with_context: -1.25 - index as f32,
                    without_context: -2.5 - index as f32,
                })
                .collect(),
        }
    }

    fn score_start_offset() -> usize {
        // schema/kind + stamp + model digest + policy + context digest + score count
        8 + 284 + 32 + 4 + 32 + 4
    }

    fn stamp() -> L2RequestStamp {
        L2RequestStamp {
            schema_version: format::constants::AI_CONTRACT_SCHEMA,
            request_id: 7,
            session_id: 1,
            activation_id: 2,
            generation: 3,
            config_revision: 4,
            privacy_revision: 5,
            composition_revision: 6,
            raw_key_digest: [1; 32],
            normalized_key_digest: [2; 32],
            remaining_key_span: format::ai_contract::ByteSpan { start: 0, end: 2 },
            selected_prefix_digest: [3; 32],
            l1_revision: 8,
            l1_candidate_digest: [4; 32],
            engine_instance: 9,
            dictionary_epoch: 10,
            scheme: "quanpin".to_owned(),
            association_mode: AssociationMode::DisabledWithoutContext,
            context_revision: 11,
            context_digest: [5; 32],
        }
    }
}
