#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::*;
use ai::l3_contract::{CorrectionKind, L3ProviderResponse, LocalEdit};
use format::ai_contract::digest;

fn proposal() -> KeyboardCorrectionProposal {
    KeyboardCorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![1, 2],
        edits: vec![KeyboardEditV2 {
            at: 4,
            from: Some(112),
            to: Some(111),
        }],
        confidence_bps: 9000,
    }
}
#[test]
fn rank_none_is_frozen_original_some_is_full_nonempty_permutation() {
    let mut result = RankWithCorrections {
        rank: None,
        corrections: vec![proposal()],
    };
    assert_eq!(result.normalized_rank(&[1, 2, 3]).unwrap(), [1, 2, 3]);
    result.rank = Some(vec![3, 1, 2]);
    assert_eq!(result.normalized_rank(&[1, 2, 3]).unwrap(), [3, 1, 2]);
    for ids in [
        vec![],
        vec![1, 2],
        vec![1, 1, 3],
        vec![1, 2, 4],
        vec![0, 1, 2],
    ] {
        result.rank = Some(ids);
        assert!(result.normalized_rank(&[1, 2, 3]).is_err());
    }
}
#[test]
fn semantic_bad_proposal_does_not_turn_valid_rank_into_a_wire_error() {
    let mut bad = proposal();
    bad.text.clear();
    assert!(bad.validate().is_err());
    let result = RankWithCorrections {
        rank: Some(vec![1, 2]),
        corrections: vec![bad],
    };
    assert_eq!(result.validate(), Ok(()));
    assert_eq!(result.normalized_rank(&[1, 2]).unwrap(), [1, 2]);
}
#[test]
fn narrow_values_and_independent_rank_and_correction_limits() {
    let mut result = RankWithCorrections {
        rank: Some((1..=512).collect()),
        corrections: vec![proposal(), proposal()],
    };
    assert!(result.validate().is_ok());
    result.rank.as_mut().unwrap().push(513);
    assert!(result.validate().is_err());
    result.rank = None;
    result.corrections.push(proposal());
    assert!(result.validate().is_err());
    for edit in [
        KeyboardEditV2 {
            at: 65536,
            from: None,
            to: Some(1),
        },
        KeyboardEditV2 {
            at: 1,
            from: Some(256),
            to: None,
        },
    ] {
        assert!(edit.validate_shape().is_err());
    }
    let mut bad = proposal();
    bad.syllables = vec![1; 33];
    assert!(bad.validate_shape().is_err());
}
#[test]
fn model_identity_is_optional_and_each_local_revision_is_bounded() {
    let cfg = L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: L2ProviderMode::Local,
        continuation_enabled: true,
        tail_slots: 2,
        cloud_policy: 0,
        consent_revision: 1,
        cloud_ready: false,
        local_model_identity: None,
    };
    assert!(cfg.validate().is_ok());
    for revision in ["".to_owned(), "x\0y".to_owned(), "x".repeat(129)] {
        for field in 0..3 {
            let mut model = ModelIdentity {
                provider_revision: "p".into(),
                model_revision: "m".into(),
                prompt_revision: "q".into(),
            };
            match field {
                0 => model.provider_revision = revision.clone(),
                1 => model.model_revision = revision.clone(),
                _ => model.prompt_revision = revision.clone(),
            }
            assert!(model.validate().is_err());
        }
    }
    assert!(
        ModelIdentity {
            provider_revision: "x".repeat(128),
            model_revision: "m".into(),
            prompt_revision: "q".into()
        }
        .validate()
        .is_ok()
    );
}
fn display() -> DisplayOrderV2 {
    let mut candidates: Vec<_> = (0..512)
        .map(|base| DisplayCandidate {
            stable_id: base as u64 + 1,
            text: "字".into(),
            source: DisplaySource::L1,
            target: DisplayTarget::L1 { base_index: base },
        })
        .collect();
    for n in 0..2 {
        candidates.push(DisplayCandidate {
            stable_id: 600 + n,
            text: "字".into(),
            source: DisplaySource::Correction,
            target: DisplayTarget::Correction { token: 700 + n },
        });
    }
    DisplayOrderV2 {
        display_revision: 4,
        geometry_revision: 5,
        first_page_count: 9,
        tail_slots: 2,
        candidates,
    }
}
#[test]
fn display_514_keeps_provenance_targets_and_geometry_distinct() {
    let mut order = display();
    assert_eq!(order.candidates.len(), 514);
    assert!(order.validate().is_ok());
    order.tail_slots = 1;
    assert!(order.validate().is_err());
    order.tail_slots = 2;
    order.first_page_count = 515;
    assert!(order.validate().is_err());
    order.first_page_count = 9;
    order.candidates[513].target = order.candidates[512].target;
    assert!(order.validate().is_err());
    let mut candidate = display().candidates.remove(512);
    candidate.stable_id = 700;
    assert!(candidate.validate().is_err());
    candidate.stable_id = 600;
    candidate.target = DisplayTarget::L1 { base_index: 0 };
    assert!(candidate.validate().is_ok()); // correction provenance 的 L1 等价项可复用真实 L1 target。
    candidate.source = DisplaySource::L1;
    candidate.target = DisplayTarget::Correction { token: 700 };
    assert!(candidate.validate().is_err());
}
#[test]
fn installed_revision_is_receipt_publication_and_geometry_is_explicit() {
    let mut value = RankInstalledV2 {
        receipt: InstallReceipt {
            prepared_request_id: 2,
            publication_revision: 4,
            frame_generation: 3,
        },
        order: display(),
    };
    assert!(value.validate().is_ok());
    value.order.display_revision = 6;
    assert!(value.validate().is_err());
    value.order.display_revision = 4;
    value.order.geometry_revision = 0;
    assert!(value.validate().is_err());
}

#[test]
fn l3_recognition_fixtures_freeze_typo_only_eligibility() {
    let cases = [
        (
            "same-pinyin substitution",
            "在家。",
            "再家。",
            "在",
            "再",
            true,
        ),
        (
            "near-pinyin substitution",
            "飞祥。",
            "非祥。",
            "飞",
            "非",
            true,
        ),
        (
            "common wrong Han character",
            "帐户。",
            "账户。",
            "帐",
            "账",
            true,
        ),
        (
            "repeated-character deletion",
            "好好。",
            "好。",
            "",
            "",
            false,
        ),
        (
            "intentional user rewrite",
            "我爱你。",
            "我恨你。",
            "爱",
            "恨",
            false,
        ),
        (
            "unrelated semantic rewrite",
            "天气好。",
            "天气坏。",
            "好",
            "坏",
            false,
        ),
    ];

    for (label, expected_text, replacement_text, from, to, eligible) in cases {
        let edits = if from.is_empty() {
            vec![]
        } else {
            let byte_offset = expected_text.find(from).unwrap();
            let offset = expected_text[..byte_offset].encode_utf16().count() as u64;
            vec![LocalEdit {
                relative_utf16_start: offset,
                relative_utf16_end: offset + 1,
                expected_text: from.into(),
                replacement_text: to.into(),
            }]
        };
        let response = L3ProviderResponse {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_utf8_digest: digest(expected_text.as_bytes()),
            replacement_text: replacement_text.into(),
            edits,
        };
        assert_eq!(
            response.validate_against(expected_text).is_ok(),
            eligible,
            "{label}"
        );
    }
}
