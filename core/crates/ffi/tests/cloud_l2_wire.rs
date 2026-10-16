//! 所有新 tag 的黄金字节与结构拒绝矩阵；期望值只来自独立 fixtures。
#![allow(clippy::unwrap_used, clippy::expect_used)]
#[path = "cloud_l2_wire/fixtures.rs"]
mod fixtures;
use ai::*;
use ffi::ai_wire::*;
use fixtures::*;

type Decode = fn(&[u8]) -> Result<(), WireError>;
struct Case {
    tag: u32,
    golden: Vec<u8>,
    encoded: Vec<u8>,
    decode: Decode,
}
fn cases() -> Vec<Case> {
    let mut values = event_cases();
    values.extend(effect_cases());
    values
}
fn event_cases() -> Vec<Case> {
    vec![
        Case {
            tag: 21,
            golden: config_bytes(),
            encoded: encode_config_changed_v2(&config()).unwrap(),
            decode: |b| decode_config_changed_v2(b).map(drop),
        },
        Case {
            tag: 22,
            golden: change_bytes(),
            encoded: encode_candidate_changed_v2(&change()).unwrap(),
            decode: |b| decode_candidate_changed_v2(b).map(drop),
        },
        Case {
            tag: 23,
            golden: order_install_bytes(),
            encoded: encode_order_install_v2(&order_install()).unwrap(),
            decode: |b| decode_order_install_v2(b).map(drop),
        },
        Case {
            tag: 24,
            golden: selection_bytes(),
            encoded: encode_selection_v2(&selection()).unwrap(),
            decode: |b| decode_selection_v2(identity(), b).map(drop),
        },
        Case {
            tag: 25,
            golden: preview_bytes(),
            encoded: encode_display_preview_v2(&preview()).unwrap(),
            decode: |b| decode_display_preview_v2(b).map(drop),
        },
        Case {
            tag: 26,
            golden: finalize_bytes(),
            encoded: encode_display_finalize_v2(&finalize()).unwrap(),
            decode: |b| decode_display_finalize_v2(b).map(drop),
        },
    ]
}
fn effect_cases() -> Vec<Case> {
    vec![
        Case {
            tag: 16,
            golden: rank_request_bytes(),
            encoded: encode_rank_request_v2(&rank_request()).unwrap(),
            decode: |b| decode_rank_request_v2(b).map(drop),
        },
        Case {
            tag: 17,
            golden: head(17, prepared_body()),
            encoded: encode_rank_prepared_v2(&prepared()).unwrap(),
            decode: |b| decode_rank_prepared_v2(b).map(drop),
        },
        Case {
            tag: 18,
            golden: installed_bytes(),
            encoded: encode_rank_installed_v2(&installed()).unwrap(),
            decode: |b| decode_rank_installed_v2(b).map(drop),
        },
        Case {
            tag: 19,
            golden: continuation_bytes(),
            encoded: encode_continuation_request_v2(&continuation_request()).unwrap(),
            decode: |b| decode_continuation_request_v2(b).map(drop),
        },
        Case {
            tag: 20,
            golden: preview_ready_bytes(),
            encoded: encode_display_preview_ready_v2(&preview_ready()).unwrap(),
            decode: |b| decode_display_preview_ready_v2(b).map(drop),
        },
        Case {
            tag: 4,
            golden: rank_bytes(),
            encoded: encode_rank_with_corrections(&rank()).unwrap(),
            decode: |b| decode_rank_with_corrections(b).map(drop),
        },
    ]
}
#[test]
fn every_v2_record_matches_independent_golden_and_decodes_it() {
    for c in cases() {
        assert_eq!(c.encoded, c.golden, "tag {} golden", c.tag);
        (c.decode)(&c.golden).unwrap();
    }
    assert_eq!(decode_config_changed_v2(&config_bytes()).unwrap(), config());
    assert_eq!(
        decode_candidate_changed_v2(&change_bytes()).unwrap(),
        change()
    );
    assert_eq!(
        decode_order_install_v2(&order_install_bytes()).unwrap(),
        order_install()
    );
    assert_eq!(
        decode_rank_request_v2(&rank_request_bytes()).unwrap(),
        rank_request()
    );
    assert_eq!(
        decode_rank_prepared_v2(&head(17, prepared_body())).unwrap(),
        prepared()
    );
    assert_eq!(
        decode_rank_installed_v2(&installed_bytes()).unwrap(),
        installed()
    );
    assert_eq!(
        decode_continuation_request_v2(&continuation_bytes()).unwrap(),
        continuation_request()
    );
    assert_eq!(
        decode_display_preview_v2(&preview_bytes()).unwrap(),
        preview()
    );
    assert_eq!(
        decode_display_finalize_v2(&finalize_bytes()).unwrap(),
        finalize()
    );
    assert_eq!(
        decode_display_preview_ready_v2(&preview_ready_bytes()).unwrap(),
        preview_ready()
    );
    assert_eq!(decode_rank_with_corrections(&rank_bytes()).unwrap(), rank());
}
#[test]
fn every_tag_rejects_every_truncation_wrong_schema_tag_and_trailing() {
    for c in cases() {
        for end in 0..c.golden.len() {
            assert!(
                (c.decode)(&c.golden[..end]).is_err(),
                "tag {} truncate {end}",
                c.tag
            );
        }
        for (offset, value) in [(0, 1), (0, 3), (4, 99)] {
            let mut bytes = c.golden.clone();
            bytes[offset..offset + 4].copy_from_slice(&d(value));
            assert!((c.decode)(&bytes).is_err());
        }
        let mut bytes = c.golden;
        bytes.push(0);
        assert!((c.decode)(&bytes).is_err());
    }
}
#[test]
fn preview_ready_rejects_page_overflow_and_rank_only_correction() {
    let valid = preview_ready();
    let bytes = preview_ready_bytes();
    let mut invalid_page = valid.clone();
    invalid_page.first_page_count = valid.candidates.len() as u32 + 1;
    assert!(encode_display_preview_ready_v2(&invalid_page).is_err());
    let mut invalid_bytes = bytes.clone();
    invalid_bytes[48..52].copy_from_slice(&d(invalid_page.first_page_count));
    assert!(decode_display_preview_ready_v2(&invalid_bytes).is_err());

    let mut rank_only = valid;
    rank_only.include_corrections = false;
    rank_only.candidates[0].source = DisplaySource::Correction;
    assert!(encode_display_preview_ready_v2(&rank_only).is_err());
    let mut invalid_bytes = bytes;
    invalid_bytes[56..60].copy_from_slice(&d(0));
    invalid_bytes[72..76].copy_from_slice(&d(1));
    assert!(decode_display_preview_ready_v2(&invalid_bytes).is_err());
}

#[test]
fn event_effect_dispatch_preserves_wire_tag_and_identity() {
    let events = [
        TrackBEventV2::ConfigChanged(config()),
        TrackBEventV2::CandidateChanged(change()),
        TrackBEventV2::OrderInstall(order_install()),
        TrackBEventV2::SelectCandidate(selection()),
        TrackBEventV2::DisplayPreview(preview()),
        TrackBEventV2::DisplayFinalize(finalize()),
    ];
    let goldens = [
        config_bytes(),
        change_bytes(),
        order_install_bytes(),
        selection_bytes(),
        preview_bytes(),
        finalize_bytes(),
    ];
    for (v, bytes) in events.iter().zip(goldens) {
        assert_eq!(encode_track_b_event_v2(v).unwrap(), bytes);
        assert_eq!(
            decode_track_b_event_v2(&native_event(v.wire_tag(), &bytes), &bytes).unwrap(),
            *v
        );
    }
    let effects = [
        TrackBEffectV2::RankRequest(rank_request()),
        TrackBEffectV2::RankPrepared(prepared()),
        TrackBEffectV2::RankInstalled(installed()),
        TrackBEffectV2::ContinuationRequest(continuation_request()),
        TrackBEffectV2::DisplayPreviewReady(preview_ready()),
    ];
    let goldens = [
        rank_request_bytes(),
        head(17, prepared_body()),
        installed_bytes(),
        continuation_bytes(),
        preview_ready_bytes(),
    ];
    for (v, bytes) in effects.iter().zip(goldens) {
        assert_eq!(encode_track_b_effect_v2(v).unwrap(), bytes);
        assert_eq!(decode_track_b_effect_v2(v.wire_tag(), &bytes).unwrap(), *v);
    }
}
#[test]
fn preview_wire_rejects_malformed_bool_and_ready_rejects_duplicate_stable_ids() {
    let mut preview = preview_bytes();
    preview[8..12].copy_from_slice(&d(2));
    assert!(decode_display_preview_v2(&preview).is_err());

    let duplicate = vec![
        DisplayPreviewCandidateV2 {
            stable_id: 21,
            source: DisplaySource::L1,
            text: "a".into(),
        },
        DisplayPreviewCandidateV2 {
            stable_id: 21,
            source: DisplaySource::Correction,
            text: "b".into(),
        },
    ];
    let bytes = preview_ready_bytes_for(&duplicate);
    assert!(decode_display_preview_ready_v2(&bytes).is_err());
}

#[test]
fn preview_ready_accepts_minimum_entries_for_one_four_and_longer_utf8() {
    for (stable_id, text, expected_entry_bytes) in [(31, "a", 20), (32, "😀", 20), (33, "你好", 24)]
    {
        let candidate = [DisplayPreviewCandidateV2 {
            stable_id,
            source: DisplaySource::L1,
            text: text.into(),
        }];
        let entry = preview_ready_entry_bytes(stable_id, DisplaySource::L1, text);
        assert_eq!(entry.len(), expected_entry_bytes);
        let bytes = preview_ready_bytes_for(&candidate);
        assert_eq!(
            decode_display_preview_ready_v2(&bytes).unwrap().candidates,
            candidate
        );
    }
}

#[test]
fn preview_ready_rejects_zero_and_over_capacity_counts() {
    for count in [0, 515] {
        let mut bytes = preview_ready_bytes_for(&[DisplayPreviewCandidateV2 {
            stable_id: 31,
            source: DisplaySource::L1,
            text: "a".into(),
        }]);
        bytes[60..64].copy_from_slice(&d(count));
        assert!(
            decode_display_preview_ready_v2(&bytes).is_err(),
            "count {count}"
        );
    }
}

#[test]
fn result_kind_four_is_logical_rank_and_all_status_layouts_are_frozen() {
    let bytes = rank_bytes();
    let result = decode_track_bc_result(&native_result(0, 0, &bytes), &bytes).unwrap();
    assert_eq!(result.kind, TrackBCKind::Rank);
    assert_eq!(encode_result_v2(&result).unwrap(), bytes);
    for (status, error) in [(1, 1), (1, 2), (1, 3), (1, 4), (1, 5), (2, 6)] {
        let bytes = head(4, q(error));
        let result = decode_track_bc_result(&native_result(status, error, &bytes), &bytes).unwrap();
        assert!(result.output.is_none());
        assert_eq!(result.kind, TrackBCKind::Rank);
        assert_eq!(encode_result_v2(&result).unwrap(), bytes);
        for end in 0..bytes.len() {
            assert!(
                decode_result_v2(&native_result(status, error, &bytes[..end]), &bytes[..end])
                    .is_err()
            );
        }
        for bad in [0, 7, if status == 1 { 6 } else { 5 }] {
            assert!(decode_result_v2(&native_result(status, bad, &bytes), &bytes).is_err());
        }
        let mut trailing = bytes;
        trailing.push(0);
        assert!(decode_result_v2(&native_result(status, error, &trailing), &trailing).is_err());
    }
}
#[test]
fn native_v1_and_all_reserved_or_pointer_padding_fields_are_checked() {
    let bytes = config_bytes();
    let base = native_event(21, &bytes);
    for which in 0..8 {
        let mut ev = base;
        match which {
            0 => ev.version = 2,
            1 => ev.size -= 1,
            2 => ev.reserved0 = 1,
            3 => ev.reserved1 = 1,
            4 => ev.flags = 1,
            5 => ev.payload._pad = 1,
            6 => ev.payload.len -= 1,
            _ => ev.payload.ptr = core::ptr::null(),
        }
        assert!(decode_track_b_event_v2(&ev, &bytes).is_err());
    }
    let bytes = rank_bytes();
    for which in 0..9 {
        let mut res = native_result(0, 0, &bytes);
        match which {
            0 => res.version = 2,
            1 => res.size -= 1,
            2 => res.reserved0 = 1,
            3 => res.reserved1 = 1,
            4 => res.payload._pad = 1,
            5 => res.proof._pad = 1,
            6 => res.proof.len = 1,
            7 => res.status = 3,
            _ => res.error_code = 1,
        }
        assert!(decode_track_bc_result(&res, &bytes).is_err());
    }
}
#[test]
fn utf8_padding_enums_presence_narrow_width_and_caps_reject_whole_packet() {
    for (offset, value) in [(24, 2), (28, 2), (56, 2), (60, 129), (64, 255), (65, 1)] {
        let mut bytes = config_bytes();
        bytes[offset] = value;
        assert!(
            decode_config_changed_v2(&bytes).is_err(),
            "config offset {offset}"
        );
    }
    for (offset, value) in [
        (8, 2),
        (12, 513),
        (32, 3),
        (36, 4097),
        (72, 33),
        (76, 65536),
        (84, 3),
        (88, 65536),
        (92, 2),
        (96, 256),
    ] {
        let mut bytes = rank_bytes();
        bytes[offset..offset + 4].copy_from_slice(&d(value));
        assert!(
            decode_rank_with_corrections(&bytes).is_err(),
            "rank offset {offset}"
        );
    }
    let mut bytes = installed_bytes();
    bytes[56..60].copy_from_slice(&d(515));
    assert!(decode_rank_installed_v2(&bytes).is_err());
    let mut bytes = change_bytes();
    bytes[20] = 2; // 旧 nested optional 仍然是 u8。
    assert!(decode_candidate_changed_v2(&bytes).is_err());
}
#[test]
fn semantic_bad_correction_is_dropped_while_complete_rank_survives() {
    let mut bytes = rank_bytes();
    bytes[108..112].copy_from_slice(&d(10001));
    let decoded = decode_rank_with_corrections(&bytes).unwrap();
    assert_eq!(decoded.rank, Some(vec![21, 22]));
    assert_eq!(decoded.corrections, vec![proposal(true)]);
    let mut structural = bytes;
    structural[96..100].copy_from_slice(&d(256));
    assert!(decode_rank_with_corrections(&structural).is_err());
}
#[test]
fn none_optionals_have_no_body_and_some_rank_must_be_complete() {
    let mut cfg = config();
    cfg.local_model_identity = None;
    let expected = head(
        21,
        join(&[q(1), q(2), d(1), d(0), d(0), d(2), d(0), q(3), d(0), d(0)]),
    );
    assert_eq!(encode_config_changed_v2(&cfg).unwrap(), expected);
    assert_eq!(expected.len(), 60);
    let bytes = head(4, join(&[d(0), d(0)]));
    let decoded = decode_rank_with_corrections(&bytes).unwrap();
    assert_eq!(decoded.normalized_rank(&[21, 22]).unwrap(), vec![21, 22]);
    assert_eq!(encode_rank_with_corrections(&decoded).unwrap(), bytes);
    assert!(
        RankWithCorrections {
            rank: Some(vec![21]),
            corrections: vec![]
        }
        .normalized_rank(&[21, 22])
        .is_err()
    );
}
