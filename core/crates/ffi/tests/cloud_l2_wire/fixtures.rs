//! 独立逐字段 LE 黄金表：不调用产品 Writer/Reader，不读取编码结果推导期望值。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::*;
use ffi::LxBytes;
use ffi::ai_abi::{LxAiEvent, LxAiIdentity, LxAiResult};

pub fn d(v: u32) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}
pub fn q(v: u64) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}
pub fn join(parts: &[Vec<u8>]) -> Vec<u8> {
    parts.concat()
}
pub fn s(v: &str) -> Vec<u8> {
    let mut out = d(v.len() as u32);
    out.extend_from_slice(v.as_bytes());
    out.resize(out.len() + (4 - v.len() % 4) % 4, 0);
    out
}
pub fn head(tag: u32, body: Vec<u8>) -> Vec<u8> {
    join(&[d(2), d(tag), body])
}
pub fn model() -> ModelIdentity {
    ModelIdentity {
        provider_revision: "p".into(),
        model_revision: "m".into(),
        prompt_revision: "q".into(),
    }
}
pub fn config() -> L2ConfigV2 {
    L2ConfigV2 {
        config_revision: 1,
        capability_revision: 2,
        ai_enabled: true,
        mode: L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 0,
        consent_revision: 3,
        cloud_ready: false,
        local_model_identity: Some(model()),
    }
}
pub fn config_bytes() -> Vec<u8> {
    head(
        21,
        join(&[
            q(1),
            q(2),
            d(1),
            d(0),
            d(0),
            d(2),
            d(0),
            q(3),
            d(0),
            d(1),
            s("p"),
            s("m"),
            s("q"),
        ]),
    )
}
pub fn request_config() -> RequestConfigV2 {
    RequestConfigV2 {
        mode: L2ProviderMode::Cloud,
        config_revision: 1,
        capability_revision: 2,
        local_model_identity: Some(model()),
    }
}
pub fn request_config_bytes() -> Vec<u8> {
    join(&[d(1), q(1), q(2), d(1), s("p"), s("m"), s("q")])
}
pub fn candidate() -> Candidate {
    Candidate {
        stable_id: 21,
        base_index: 0,
        key_span: 2,
        kind: CandidateKind::Word,
        text: "字".into(),
    }
}
pub fn candidate_bytes() -> Vec<u8> {
    join(&[q(21), d(0), d(2), d(2), s("字")])
}
pub fn anchor() -> FullSpanAnchor {
    FullSpanAnchor {
        candidate: candidate(),
        phonetic_len: 2,
        marked_range: Utf16Span {
            location: 0,
            length: 2,
        },
        expected_preedit: "zi".into(),
        expected_commit: "字".into(),
    }
}
pub fn anchor_bytes() -> Vec<u8> {
    join(&[candidate_bytes(), d(2), q(0), q(2), s("zi"), s("字")])
}
pub fn snapshot() -> FullSnapshot {
    FullSnapshot {
        phonetic: "zi".into(),
        candidates: vec![candidate()],
        anchor: Some(anchor()),
    }
}
pub fn snapshot_bytes() -> Vec<u8> {
    join(&[s("zi"), d(1), candidate_bytes(), vec![1], anchor_bytes()])
}
pub fn context() -> ContextRecord {
    ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 31,
            text: "前".into(),
        }],
    }
}
pub fn context_bytes() -> Vec<u8> {
    join(&[d(1), q(31), s("前")])
}
pub fn witness() -> KeyboardWitness {
    KeyboardWitness {
        original_keys: b"zi".to_vec(),
        selected_prefix: "".into(),
        scheme: 0,
    }
}
pub fn witness_bytes() -> Vec<u8> {
    join(&[s("zi"), d(0), s("")])
}
pub fn change() -> CandidateChangedV2 {
    CandidateChangedV2 {
        change: CandidateChangedRecord {
            candidate_revision: 4,
            total_count: 1,
            snapshot: Some(snapshot()),
            anchor: Some(anchor()),
        },
        witness: Some(witness()),
    }
}
pub fn change_bytes() -> Vec<u8> {
    head(
        22,
        join(&[
            q(4),
            d(1),
            vec![1],
            snapshot_bytes(),
            vec![1],
            anchor_bytes(),
            d(1),
            witness_bytes(),
        ]),
    )
}
pub fn rank_request() -> RankRequestV2 {
    RankRequestV2 {
        request: RankProviderRequest {
            snapshot: snapshot(),
            context: context(),
        },
        config: request_config(),
        witness: Some(witness()),
    }
}
pub fn rank_request_bytes() -> Vec<u8> {
    head(
        16,
        join(&[
            snapshot_bytes(),
            context_bytes(),
            request_config_bytes(),
            d(1),
            witness_bytes(),
        ]),
    )
}
pub fn continuation_request() -> ContinuationRequestV2 {
    ContinuationRequestV2 {
        request: ContinuationProviderRequest {
            anchor: anchor(),
            context: context(),
        },
        config: request_config(),
    }
}
pub fn continuation_bytes() -> Vec<u8> {
    head(
        19,
        join(&[anchor_bytes(), context_bytes(), request_config_bytes()]),
    )
}
pub fn proposal(insert: bool) -> KeyboardCorrectionProposal {
    KeyboardCorrectionProposal {
        original_keys: if insert {
            b"niha".to_vec()
        } else {
            b"nihap".to_vec()
        },
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![1, 2],
        edits: vec![KeyboardEditV2 {
            at: 4,
            from: if insert { None } else { Some(112) },
            to: Some(111),
        }],
        confidence_bps: 9000,
    }
}
pub fn proposal_bytes(insert: bool) -> Vec<u8> {
    join(&[
        s(if insert { "niha" } else { "nihap" }),
        s("nihao"),
        s("你好"),
        d(2),
        d(1),
        d(2),
        d(1),
        d(4),
        if insert { d(0) } else { join(&[d(1), d(112)]) },
        d(1),
        d(111),
        d(9000),
    ])
}
pub fn order() -> CandidateOrder {
    CandidateOrder {
        ids: vec![21],
        anchor: None,
    }
}
pub fn order_bytes() -> Vec<u8> {
    join(&[d(1), q(21), vec![0]])
}
pub fn prepared() -> RankPreparedV2 {
    RankPreparedV2 {
        order: order(),
        corrections: vec![proposal(false), proposal(true)],
    }
}
pub fn prepared_body() -> Vec<u8> {
    join(&[
        order_bytes(),
        d(2),
        proposal_bytes(false),
        proposal_bytes(true),
    ])
}
pub fn order_install() -> OrderInstallV2 {
    OrderInstallV2 {
        prepared_request_id: 5,
        prepared_publication_revision: 7,
        geometry_revision: 9,
        first_page_count: 2,
        prepared: prepared(),
    }
}
pub fn order_install_bytes() -> Vec<u8> {
    head(23, join(&[q(5), q(7), q(9), d(2), prepared_body()]))
}
pub fn preview() -> DisplayPreviewV2 {
    DisplayPreviewV2 {
        include_corrections: true,
        install: order_install(),
    }
}
pub fn preview_bytes() -> Vec<u8> {
    head(25, join(&[d(1), q(5), q(7), q(9), d(2), prepared_body()]))
}
pub fn finalize() -> DisplayFinalizeV2 {
    DisplayFinalizeV2 {
        preview_revision: 11,
        prepared_request_id: 5,
        prepared_publication_revision: 7,
        geometry_revision: 9,
        first_page_count: 2,
    }
}
pub fn finalize_bytes() -> Vec<u8> {
    head(26, join(&[q(11), q(5), q(7), q(9), d(2)]))
}
pub fn preview_ready_candidates() -> Vec<DisplayPreviewCandidateV2> {
    vec![
        DisplayPreviewCandidateV2 {
            stable_id: 21,
            source: DisplaySource::L1,
            text: "字".into(),
        },
        DisplayPreviewCandidateV2 {
            stable_id: 91,
            source: DisplaySource::Correction,
            text: "你好".into(),
        },
    ]
}
pub fn preview_ready() -> DisplayPreviewReadyV2 {
    DisplayPreviewReadyV2 {
        preview_revision: 11,
        prepared_request_id: 5,
        prepared_publication_revision: 7,
        display_revision: 8,
        geometry_revision: 9,
        first_page_count: 2,
        tail_slots: 2,
        include_corrections: true,
        candidates: preview_ready_candidates(),
    }
}
pub fn preview_ready_bytes() -> Vec<u8> {
    join(&[
        head(20, vec![]),
        q(11),
        q(5),
        q(7),
        q(8),
        q(9),
        d(2),
        d(2),
        d(1),
        d(2),
        q(21),
        d(0),
        s("字"),
        q(91),
        d(1),
        s("你好"),
    ])
}
pub fn preview_ready_entry_bytes(stable_id: u64, source: DisplaySource, text: &str) -> Vec<u8> {
    join(&[q(stable_id), d(source.wire_value()), s(text)])
}
pub fn preview_ready_bytes_for(candidates: &[DisplayPreviewCandidateV2]) -> Vec<u8> {
    let mut body = join(&[
        q(11),
        q(5),
        q(7),
        q(8),
        q(9),
        d(candidates.len().min(2) as u32),
        d(2),
        d(1),
        d(candidates.len() as u32),
    ]);
    for candidate in candidates {
        body.extend(preview_ready_entry_bytes(
            candidate.stable_id,
            candidate.source,
            &candidate.text,
        ));
    }
    head(20, body)
}
pub fn display() -> DisplayOrderV2 {
    DisplayOrderV2 {
        display_revision: 7,
        geometry_revision: 9,
        first_page_count: 2,
        tail_slots: 2,
        candidates: vec![
            DisplayCandidate {
                stable_id: 21,
                text: "字".into(),
                source: DisplaySource::L1,
                target: DisplayTarget::L1 { base_index: 0 },
            },
            DisplayCandidate {
                stable_id: 91,
                text: "你好".into(),
                source: DisplaySource::Correction,
                target: DisplayTarget::Correction { token: 999 },
            },
        ],
    }
}
pub fn display_bytes() -> Vec<u8> {
    join(&[
        q(7),
        q(9),
        d(2),
        d(2),
        d(2),
        q(21),
        s("字"),
        d(0),
        d(0),
        d(0),
        q(91),
        s("你好"),
        d(1),
        d(1),
        q(999),
    ])
}
pub fn installed() -> RankInstalledV2 {
    RankInstalledV2 {
        receipt: InstallReceipt {
            prepared_request_id: 5,
            publication_revision: 7,
            frame_generation: 3,
        },
        order: display(),
    }
}
pub fn installed_bytes() -> Vec<u8> {
    head(18, join(&[q(5), q(7), q(3), display_bytes()]))
}
pub fn rank() -> RankWithCorrections {
    RankWithCorrections {
        rank: Some(vec![21, 22]),
        corrections: vec![proposal(false), proposal(true)],
    }
}
pub fn rank_bytes() -> Vec<u8> {
    head(
        4,
        join(&[
            d(1),
            d(2),
            q(21),
            q(22),
            d(2),
            proposal_bytes(false),
            proposal_bytes(true),
        ]),
    )
}
pub fn native_identity() -> LxAiIdentity {
    LxAiIdentity {
        session_id: 1,
        generation: 1,
        request_id: 5,
        cohort_id: 1,
        client_token: 1,
        activation_token: 1,
        input_epoch: 1,
        composition_revision: 1,
        context_revision: 1,
        candidate_revision: 4,
        publication_revision: 7,
        anchor_revision: 1,
        frame_generation: 3,
        transaction_id: 0,
        apply_nonce: 0,
    }
}
pub fn identity() -> TrackBCIdentity {
    TrackBCIdentity {
        session_id: 1,
        generation: 1,
        request_id: 5,
        cohort_id: 1,
        client_token: 1,
        activation_token: 1,
        input_epoch: 1,
        composition_revision: 1,
        context_revision: 1,
        candidate_revision: 4,
        publication_revision: 7,
        anchor_revision: 1,
        frame_generation: 3,
        transaction_id: 0,
        apply_nonce: 0,
    }
}
pub fn selection() -> SelectionRecordV2 {
    SelectionRecordV2 {
        identity: identity(),
        display_revision: 7,
        geometry_revision: 9,
        stable_id: 91,
    }
}
pub fn selection_bytes() -> Vec<u8> {
    head(24, join(&[q(7), q(9), q(91)]))
}
pub fn lx_bytes(bytes: &[u8]) -> LxBytes {
    LxBytes {
        ptr: bytes.as_ptr(),
        len: bytes.len() as u32,
        _pad: 0,
    }
}
pub fn native_event(kind: u32, bytes: &[u8]) -> LxAiEvent {
    LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: 1,
        identity: native_identity(),
        kind,
        flags: 0,
        now_ms: 0,
        payload: lx_bytes(bytes),
        reserved0: 0,
        reserved1: 0,
    }
}
pub fn native_result(status: u32, error: u64, bytes: &[u8]) -> LxAiResult {
    LxAiResult {
        size: size_of::<LxAiResult>() as u32,
        version: 1,
        identity: native_identity(),
        status,
        kind: 4,
        error_code: error,
        payload: lx_bytes(bytes),
        proof: LxBytes {
            ptr: core::ptr::null(),
            len: 0,
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    }
}
