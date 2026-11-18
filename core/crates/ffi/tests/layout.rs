// Track A ABI 类型布局测试。
//
// 断言每个 `#[repr(C)]` 类型的 size / align / 字段 offset 与 spec §14 冻结表一致；
// 断言事件 tag、status、kind / source / stage 常量精确匹配；断言 `LxBytes` 空表示合法。
//
// 逐字段 offset 断言同时排除了 `bool`（1 字节）与 C `long`（平台相关）——任何非固定宽度
// 字段都会改变下列 offset 或 size/align。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::mem::{align_of, offset_of, size_of};

use ffi::abi::*;

#[test]
fn distribution_v1_abi_is_declared() {
    assert_eq!(size_of::<LxHostDistributionV1>(), 136);
    assert_eq!(offset_of!(LxHostDistributionV1, distribution_root), 8);
    assert_eq!(offset_of!(LxHostDistributionV1, sidecars), 120);
    assert_eq!(size_of::<LxHostSidecarV1>(), 40);
    assert_eq!(size_of::<LxHostImportedResourceV1>(), 144);
    assert_eq!(size_of::<LxHostVerificationReceiptV1>(), 88);
}

#[test]
fn lx_bytes_layout() {
    assert_eq!(size_of::<LxBytes>(), 16);
    assert_eq!(align_of::<LxBytes>(), 8);
    assert_eq!(offset_of!(LxBytes, ptr), 0);
    assert_eq!(offset_of!(LxBytes, len), 8);
    assert_eq!(offset_of!(LxBytes, _pad), 12);

    // 空表示：NULL + len 0 合法。
    let empty = LxBytes {
        ptr: std::ptr::null(),
        len: 0,
        _pad: 0,
    };
    assert!(empty.ptr.is_null());
    assert_eq!(empty.len, 0);
}

#[test]
fn lx_event_layout() {
    assert_eq!(size_of::<LxEvent>(), 40);
    assert_eq!(align_of::<LxEvent>(), 8);
    assert_eq!(offset_of!(LxEvent, size), 0);
    assert_eq!(offset_of!(LxEvent, version), 4);
    assert_eq!(offset_of!(LxEvent, kind), 8);
    assert_eq!(offset_of!(LxEvent, flags), 12);
    assert_eq!(offset_of!(LxEvent, now_ms), 16);
    assert_eq!(offset_of!(LxEvent, arg0), 24);
    assert_eq!(offset_of!(LxEvent, arg1), 32);
}

#[test]
fn lx_preedit_layout() {
    assert_eq!(size_of::<LxPreedit>(), 24);
    assert_eq!(align_of::<LxPreedit>(), 8);
    assert_eq!(offset_of!(LxPreedit, text), 0);
    assert_eq!(offset_of!(LxPreedit, kind), 16);
    assert_eq!(offset_of!(LxPreedit, _pad), 20);
}

#[test]
fn lx_candidate_layout() {
    assert_eq!(size_of::<LxCandidateV1>(), 32);
    assert_eq!(offset_of!(LxCandidateV1, _pad), 28);
    assert_eq!(size_of::<LxCandidate>(), 32);
    assert_eq!(align_of::<LxCandidate>(), 8);
    assert_eq!(offset_of!(LxCandidate, text), 0);
    assert_eq!(offset_of!(LxCandidate, key_span), 16);
    assert_eq!(offset_of!(LxCandidate, kind), 20);
    assert_eq!(offset_of!(LxCandidate, source), 24);
    assert_eq!(offset_of!(LxCandidate, flags), 28);
}

#[test]
fn lx_frame_layout() {
    assert_eq!(size_of::<LxFrameV1>(), 112);
    assert_eq!(size_of::<LxFrame>(), 136);
    assert_eq!(align_of::<LxFrame>(), 8);
    assert_eq!(offset_of!(LxFrame, size), 0);
    assert_eq!(offset_of!(LxFrame, version), 4);
    assert_eq!(offset_of!(LxFrame, generation), 8);
    assert_eq!(offset_of!(LxFrame, session_id), 16);
    assert_eq!(offset_of!(LxFrame, preedit_ptr), 24);
    assert_eq!(offset_of!(LxFrame, preedit_count), 32);
    assert_eq!(offset_of!(LxFrame, has_more), 36);
    assert_eq!(offset_of!(LxFrame, candidates_ptr), 40);
    assert_eq!(offset_of!(LxFrame, candidate_count), 48);
    assert_eq!(offset_of!(LxFrame, window_start), 52);
    assert_eq!(offset_of!(LxFrame, highlight), 56);
    assert_eq!(offset_of!(LxFrame, truncated), 60);
    assert_eq!(offset_of!(LxFrame, commit), 64);
    assert_eq!(offset_of!(LxFrame, persist_hint), 80);
    assert_eq!(offset_of!(LxFrame, error_stage), 84);
    assert_eq!(offset_of!(LxFrame, error_code), 88);
    assert_eq!(offset_of!(LxFrame, error_flags), 92);
    assert_eq!(offset_of!(LxFrame, error_detail), 96);
    assert_eq!(offset_of!(LxFrame, candidate_abi_version), 112);
    assert_eq!(offset_of!(LxFrame, candidate_stride), 116);
}

#[test]
fn lx_host_config_layout() {
    // v3（settings UI Task 6，2026-10-21）：尾部新增 `max_candidates` / `fuzzy_mask` /
    // 两个保留字段；v1（48）/ v2（56）只是读取视图，不再是当前布局。
    assert_eq!(size_of::<LxHostConfig>(), 112);
    assert_eq!(align_of::<LxHostConfig>(), 8);
    assert_eq!(offset_of!(LxHostConfig, size), 0);
    assert_eq!(offset_of!(LxHostConfig, version), 4);
    assert_eq!(offset_of!(LxHostConfig, dict_path), 8);
    assert_eq!(offset_of!(LxHostConfig, learn_dir), 24);
    assert_eq!(offset_of!(LxHostConfig, page_size), 40);
    assert_eq!(offset_of!(LxHostConfig, scheme), 44);
    assert_eq!(offset_of!(LxHostConfig, jianpin_enabled), 48);
    assert_eq!(offset_of!(LxHostConfig, max_candidates), 52);
    assert_eq!(offset_of!(LxHostConfig, fuzzy_mask), 56);
    assert_eq!(offset_of!(LxHostConfig, reserved0), 60);
    assert_eq!(offset_of!(LxHostConfig, reserved1), 64);
    assert_eq!(offset_of!(LxHostConfig, english_path), 72);
    assert_eq!(offset_of!(LxHostConfig, emoji_path), 88);
    assert_eq!(offset_of!(LxHostConfig, english_candidates_enabled), 104);
    assert_eq!(offset_of!(LxHostConfig, emoji_candidates_enabled), 108);
}

#[test]
fn catalog_refresh_keeps_legacy_abi_layouts_frozen() {
    assert_eq!(size_of::<LxHostConfig>(), 112);
    assert_eq!(offset_of!(LxHostConfig, dict_path), 8);
    assert_eq!(offset_of!(LxHostConfig, emoji_candidates_enabled), 108);
    assert_eq!(size_of::<LxDictionaryInfo>(), 40);
    assert_eq!(offset_of!(LxDictionaryInfo, dict_path), 24);
}

/// settings UI Task 6：四个新增只读 / 快照类型的 size / align / 逐字段 offset。
#[test]
fn settings_snapshot_layout_exact() {
    assert_eq!(
        (size_of::<LxHostSettings>(), align_of::<LxHostSettings>()),
        (48, 4)
    );
    assert_eq!(offset_of!(LxHostSettings, size), 0);
    assert_eq!(offset_of!(LxHostSettings, version), 4);
    assert_eq!(offset_of!(LxHostSettings, scheme), 8);
    assert_eq!(offset_of!(LxHostSettings, jianpin_enabled), 12);
    assert_eq!(offset_of!(LxHostSettings, page_size), 16);
    assert_eq!(offset_of!(LxHostSettings, max_candidates), 20);
    assert_eq!(offset_of!(LxHostSettings, fuzzy_mask), 24);
    assert_eq!(offset_of!(LxHostSettings, learning_enabled), 28);
    assert_eq!(offset_of!(LxHostSettings, runtime_mutable_mask), 32);
    assert_eq!(offset_of!(LxHostSettings, restart_required_mask), 36);
    assert_eq!(offset_of!(LxHostSettings, reserved0), 40);
    assert_eq!(offset_of!(LxHostSettings, reserved1), 44);

    assert_eq!(
        (
            size_of::<LxLearningStatistics>(),
            align_of::<LxLearningStatistics>()
        ),
        (48, 4)
    );
    assert_eq!(offset_of!(LxLearningStatistics, size), 0);
    assert_eq!(offset_of!(LxLearningStatistics, version), 4);
    assert_eq!(offset_of!(LxLearningStatistics, learning_enabled), 8);
    assert_eq!(
        offset_of!(LxLearningStatistics, statistics_clear_pending),
        12
    );
    assert_eq!(offset_of!(LxLearningStatistics, user_words), 16);
    assert_eq!(offset_of!(LxLearningStatistics, counts), 20);
    assert_eq!(offset_of!(LxLearningStatistics, ngrams), 24);
    assert_eq!(offset_of!(LxLearningStatistics, tick), 28);
    assert_eq!(offset_of!(LxLearningStatistics, dropped_entries), 32);
    assert_eq!(offset_of!(LxLearningStatistics, skipped_lines), 36);
    assert_eq!(offset_of!(LxLearningStatistics, blocked_files), 40);
    assert_eq!(offset_of!(LxLearningStatistics, corrupt_files), 44);

    assert_eq!(
        (
            size_of::<LxDictionaryInfo>(),
            align_of::<LxDictionaryInfo>()
        ),
        (40, 8)
    );
    assert_eq!(offset_of!(LxDictionaryInfo, size), 0);
    assert_eq!(offset_of!(LxDictionaryInfo, version), 4);
    assert_eq!(offset_of!(LxDictionaryInfo, entry_count), 8);
    assert_eq!(offset_of!(LxDictionaryInfo, key_count), 12);
    assert_eq!(offset_of!(LxDictionaryInfo, has_language_model), 16);
    assert_eq!(offset_of!(LxDictionaryInfo, has_learner), 20);
    assert_eq!(offset_of!(LxDictionaryInfo, dict_path), 24);

    assert_eq!(
        (size_of::<LxSchemeInfo>(), align_of::<LxSchemeInfo>()),
        (32, 8)
    );
    assert_eq!(offset_of!(LxSchemeInfo, size), 0);
    assert_eq!(offset_of!(LxSchemeInfo, version), 4);
    assert_eq!(offset_of!(LxSchemeInfo, code), 8);
    assert_eq!(offset_of!(LxSchemeInfo, reserved0), 12);
    assert_eq!(offset_of!(LxSchemeInfo, protocol_key), 16);
}

#[test]
fn abi_version_and_event_tags() {
    assert_eq!(LX_ABI_VERSION, 1);
    // host config 版本与 `LX_ABI_VERSION` 独立演进；v2 是只读兼容视图。
    assert_eq!(LX_HOST_CONFIG_VERSION, 5);
    assert_eq!(LX_HOST_CONFIG_VERSION_V4, 4);
    assert_eq!(LX_HOST_CONFIG_VERSION_V3, 3);
    assert_eq!(LX_HOST_CONFIG_VERSION_V2, 2);
    assert_eq!(LX_EV_NONE, 0);
    assert_eq!(LX_EV_CHAR, 1);
    assert_eq!(LX_EV_BACKSPACE, 2);
    assert_eq!(LX_EV_SPACE, 3);
    assert_eq!(LX_EV_ENTER, 4);
    assert_eq!(LX_EV_SELECT, 5);
    assert_eq!(LX_EV_MOVE_SELECTION, 6);
    assert_eq!(LX_EV_MOVE_PAGE, 7);
    assert_eq!(LX_EV_ESCAPE, 8);
    assert_eq!(LX_EV_RESET, 9);
}

#[test]
fn status_values() {
    assert_eq!(size_of::<LxStatus>(), 4);
    assert_eq!(align_of::<LxStatus>(), 4);
    assert_eq!(LxStatus::Ok as u32, 0);
    assert_eq!(LxStatus::InvalidArgument as u32, 1);
    assert_eq!(LxStatus::InvalidUtf8 as u32, 2);
    assert_eq!(LxStatus::InvalidEvent as u32, 3);
    assert_eq!(LxStatus::StaleResult as u32, 4);
    assert_eq!(LxStatus::NotFound as u32, 5);
    assert_eq!(LxStatus::Backpressure as u32, 6);
    assert_eq!(LxStatus::TransactionRejected as u32, 7);
    assert_eq!(LxStatus::Internal as u32, 8);
}

#[test]
fn preedit_kind_values() {
    assert_eq!(LX_PREEDIT_KIND_COMMITTED, 0);
    assert_eq!(LX_PREEDIT_KIND_PENDING, 1);
    assert_eq!(LX_PREEDIT_KIND_RAW, 2);
}

#[test]
fn candidate_kind_values() {
    assert_eq!(LX_CAND_KIND_SENTENCE, 0);
    assert_eq!(LX_CAND_KIND_WORD, 1);
    assert_eq!(LX_CAND_KIND_CHAR, 2);
    assert_eq!(LX_CAND_KIND_RAW, 3);
    assert_eq!(LX_CAND_KIND_COMPLETION, 4);
    assert_eq!(LX_CAND_KIND_EMOJI, 5);
}

#[test]
fn candidate_source_values() {
    assert_eq!(LX_CAND_SOURCE_STATIC, 0);
    assert_eq!(LX_CAND_SOURCE_OWNED, 1);
}

#[test]
fn stage_values() {
    assert_eq!(LX_STAGE_NONE, 0);
    assert_eq!(LX_STAGE_ABI, 1);
    assert_eq!(LX_STAGE_CONFIG, 2);
    assert_eq!(LX_STAGE_DICT, 3);
    assert_eq!(LX_STAGE_LEARN, 4);
    assert_eq!(LX_STAGE_EVENT, 5);
    assert_eq!(LX_STAGE_FRAME, 6);
    assert_eq!(LX_STAGE_PERSIST, 7);
    assert_eq!(LX_STAGE_MAINTAIN, 8);
}

#[test]
fn error_flags_are_distinct_bits() {
    assert_eq!(LX_ERROR_FLAG_RECOVERABLE, 1);
    assert_eq!(LX_ERROR_FLAG_USER_VISIBLE, 2);
    assert_eq!(LX_ERROR_FLAG_RECOVERABLE & LX_ERROR_FLAG_USER_VISIBLE, 0);
}

/// Task 4：spec §3.1 三个新增类型的 size / align / 逐字段 offset。
#[test]
fn slice_view_layout_exact() {
    assert_eq!(
        (size_of::<LxSliceRequest>(), align_of::<LxSliceRequest>()),
        (32, 8)
    );
    assert_eq!(offset_of!(LxSliceRequest, size), 0);
    assert_eq!(offset_of!(LxSliceRequest, version), 4);
    assert_eq!(offset_of!(LxSliceRequest, expected_generation), 8);
    assert_eq!(offset_of!(LxSliceRequest, start), 16);
    assert_eq!(offset_of!(LxSliceRequest, limit), 20);
    assert_eq!(offset_of!(LxSliceRequest, flags), 24);
    assert_eq!(offset_of!(LxSliceRequest, reserved0), 28);

    assert_eq!(size_of::<LxSliceResultV1>(), 48);
    assert_eq!(size_of::<LxSliceResult>(), 56);
    assert_eq!(align_of::<LxSliceResult>(), 8);
    assert_eq!(offset_of!(LxSliceResult, size), 0);
    assert_eq!(offset_of!(LxSliceResult, version), 4);
    assert_eq!(offset_of!(LxSliceResult, generation), 8);
    assert_eq!(offset_of!(LxSliceResult, session_id), 16);
    assert_eq!(offset_of!(LxSliceResult, total), 24);
    assert_eq!(offset_of!(LxSliceResult, actual_start), 28);
    assert_eq!(offset_of!(LxSliceResult, count), 32);
    assert_eq!(offset_of!(LxSliceResult, has_more), 36);
    assert_eq!(offset_of!(LxSliceResult, items), 40);
    assert_eq!(offset_of!(LxSliceResult, candidate_abi_version), 48);
    assert_eq!(offset_of!(LxSliceResult, candidate_stride), 52);

    assert_eq!(
        (size_of::<LxViewRequest>(), align_of::<LxViewRequest>()),
        (32, 8)
    );
    assert_eq!(offset_of!(LxViewRequest, size), 0);
    assert_eq!(offset_of!(LxViewRequest, version), 4);
    assert_eq!(offset_of!(LxViewRequest, expected_generation), 8);
    assert_eq!(offset_of!(LxViewRequest, start), 16);
    assert_eq!(offset_of!(LxViewRequest, highlight), 20);
    assert_eq!(offset_of!(LxViewRequest, flags), 24);
    assert_eq!(offset_of!(LxViewRequest, reserved0), 28);
}

/// settings UI Task 6：模糊音位序 / 运行时可变掩码 / 版本号全部冻结。
///
/// 位序必须与 `pinyin::FUZZY_RULES` 的迭代顺序一致，宿主不得自行发明位序。
#[test]
fn settings_bitmaps_and_versions_frozen() {
    assert_eq!(LX_FUZZY_Z_ZH, 1 << 0);
    assert_eq!(LX_FUZZY_C_CH, 1 << 1);
    assert_eq!(LX_FUZZY_S_SH, 1 << 2);
    assert_eq!(LX_FUZZY_N_L, 1 << 3);
    assert_eq!(LX_FUZZY_F_H, 1 << 4);
    assert_eq!(LX_FUZZY_R_L, 1 << 5);
    assert_eq!(LX_FUZZY_AN_ANG, 1 << 6);
    assert_eq!(LX_FUZZY_EN_ENG, 1 << 7);
    assert_eq!(LX_FUZZY_IN_ING, 1 << 8);
    assert_eq!(LX_FUZZY_IAN_IANG, 1 << 9);
    assert_eq!(LX_FUZZY_UAN_UANG, 1 << 10);
    assert_eq!(LX_FUZZY_MASK_ALL, 0x7FF);

    assert_eq!(LX_SETTINGS_VERSION, 1);
    assert_eq!(LX_DICTIONARY_INFO_VERSION, 1);
    assert_eq!(LX_LEARNING_STATISTICS_VERSION, 1);
    assert_eq!(LX_SCHEME_INFO_VERSION, 1);
    assert_eq!(LX_MAX_CANDIDATES_LIMIT, 64);
    assert_eq!(LX_PAGE_SIZE_LIMIT, 64);

    // 运行时可变与必须重建的两组互不相交，且并集覆盖全部已知设置位。
    assert_eq!(
        LX_SETTINGS_RUNTIME_MUTABLE & LX_SETTINGS_RESTART_REQUIRED,
        0
    );
    assert_eq!(
        LX_SETTINGS_RUNTIME_MUTABLE | LX_SETTINGS_RESTART_REQUIRED,
        LX_SETTING_SCHEME
            | LX_SETTING_JIANPIN
            | LX_SETTING_PAGE_SIZE
            | LX_SETTING_MAX_CANDIDATES
            | LX_SETTING_FUZZY_MASK
            | LX_SETTING_LEARNING_ENABLED
            | LX_SETTING_DICT_PATH
            | LX_SETTING_LEARN_DIR
    );
}
