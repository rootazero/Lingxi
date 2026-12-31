//! Lingxi Track A 宿主与 Rust 核心之间唯一的 C ABI 边界。
//!
//! 本 crate 是平台无关的：不调用 Apple API、不联网、不读时钟、不起线程、不设 timer
//! （`core/CLAUDE.md` §6 硬约束）。`unsafe` 只允许出现在本 crate 与 `format`，且每处
//! 必须写明不变量。
//!
//! Task 2a 建立 ABI 类型与冻结常量并生成 cbindgen 头文件；Task 2b 加入 [`decode`]
//! 事件校验/解码；Task 2c 加入 [`frame`] 拥有型帧快照存储；Task 2d 加入 [`host`]
//! 宿主生命周期与 `create` / `process` / `persist` / `maintain` / `destroy`；Task 2e
//! 在每个 `extern "C"` 入口加统一 panic containment 边界（panic 不穿 C ABI）。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod abi;
pub mod ai_abi;
mod ai_host;
pub mod ai_wire;
pub use ai_host::contracts;
pub mod decode;
pub mod frame;
pub mod host;
pub mod slice;
pub mod utilities_abi;
pub use host::resources::lx_dictionary_entry_count;
pub use host::resources::{
    LX_RESOURCE_KIND_EMOJI, LX_RESOURCE_KIND_EMOJI_SEARCH, LX_RESOURCE_KIND_ENGLISH,
    LX_RESOURCE_KIND_LEVELS, LX_RESOURCE_KIND_LX, lx_resource_validate_file,
};
pub mod voice_abi;

pub use abi::{
    LxHostDistributionV1, LxHostImportedResourceV1, LxHostSidecarV1, LxHostVerificationReceiptV1,
};
pub use host::{lx_host_create_v1, lx_host_reload_v1};

pub use abi::{
    LX_ABI_VERSION, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION, LX_CAND_KIND_EMOJI,
    LX_CAND_KIND_RAW, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD, LX_CAND_SOURCE_OWNED,
    LX_CAND_SOURCE_STATIC, LX_DICTIONARY_INFO_VERSION, LX_ERROR_FLAG_RECOVERABLE,
    LX_ERROR_FLAG_USER_VISIBLE, LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_ENTER, LX_EV_ESCAPE,
    LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_NONE, LX_EV_RESET, LX_EV_SELECT, LX_EV_SPACE,
    LX_FUZZY_AN_ANG, LX_FUZZY_C_CH, LX_FUZZY_EN_ENG, LX_FUZZY_F_H, LX_FUZZY_IAN_IANG,
    LX_FUZZY_IN_ING, LX_FUZZY_MASK_ALL, LX_FUZZY_N_L, LX_FUZZY_R_L, LX_FUZZY_S_SH,
    LX_FUZZY_UAN_UANG, LX_FUZZY_Z_ZH, LX_HOST_CONFIG_VERSION, LX_HOST_CONFIG_VERSION_V2,
    LX_HOST_CONFIG_VERSION_V4, LX_LEARNING_STATISTICS_VERSION, LX_MAX_CANDIDATES_LIMIT,
    LX_PAGE_SIZE_LIMIT, LX_PREEDIT_KIND_COMMITTED, LX_PREEDIT_KIND_PENDING, LX_PREEDIT_KIND_RAW,
    LX_SCHEME_INFO_VERSION, LX_SETTING_DICT_PATH, LX_SETTING_FUZZY_MASK, LX_SETTING_JIANPIN,
    LX_SETTING_LEARN_DIR, LX_SETTING_LEARNING_ENABLED, LX_SETTING_MAX_CANDIDATES,
    LX_SETTING_PAGE_SIZE, LX_SETTING_SCHEME, LX_SETTINGS_RESTART_REQUIRED,
    LX_SETTINGS_RUNTIME_MUTABLE, LX_SETTINGS_VERSION, LX_STAGE_ABI, LX_STAGE_CONFIG, LX_STAGE_DICT,
    LX_STAGE_EVENT, LX_STAGE_FRAME, LX_STAGE_LEARN, LX_STAGE_MAINTAIN, LX_STAGE_NONE,
    LX_STAGE_PERSIST, LX_STATISTICS_VERSION, LxBytes, LxCandidate, LxDictionaryInfo, LxEvent,
    LxFrame, LxHostConfig, LxHostSettings, LxLearningStatistics, LxPinyinChoice, LxPreedit,
    LxSchemeInfo, LxSliceRequest, LxSliceResult, LxStatisticsSummary, LxStatus, LxUsageCounts,
    LxUsageSummary, LxViewRequest, LxVocabularyLevel, LxVocabularySummary,
};
pub use ai_abi::{
    LX_AI_L2_DISPATCHED, LX_AI_L2_DISPLAYED, LX_AI_L2_IN_FLIGHT, LX_AI_L2_UNAVAILABLE,
    lx_host_ai_deliver, lx_host_ai_manual_l2, lx_host_ai_process, lx_host_ai_process_input,
    lx_host_ai_snapshot, lx_host_select_candidate_v2, lx_host_select_candidate_v2_deferred,
    lx_host_select_candidate_v2_with_intent, lx_host_select_l2_candidate_deferred,
    lx_host_select_l2_candidate_with_intent, lx_host_select_l2_promotion_target_deferred,
    lx_host_select_l2_promotion_target_with_intent,
};
pub use decode::{DecodedEvent, FfiError, decode_event, decode_slice_request, decode_view_request};
pub use host::auxiliary::{
    LX_AUXILIARY_ACTIVE, LX_AUXILIARY_ANNOTATIONS, LX_AUXILIARY_AVAILABLE, LX_AUXILIARY_ENABLED,
    LX_AUXILIARY_KEEP_EMPTY, LX_AUXILIARY_RULE_FIRST_LAST, LX_AUXILIARY_RULE_NONE,
    LX_AUXILIARY_RULE_STROKE, LX_AUXILIARY_VERSION, LxAuxiliaryConfig, LxAuxiliaryImportStats,
    LxAuxiliaryView, lx_auxiliary_inspect_table, lx_host_auxiliary_slice, lx_host_auxiliary_view,
    lx_host_load_auxiliary_table, lx_host_set_auxiliary_config,
};
pub use host::selection_intent::{LX_SELECTION_INTENT_EXPLICIT, LX_SELECTION_INTENT_PASSIVE};
pub use host::{
    LxHost, lx_host_create, lx_host_create_with_domain, lx_host_current_frame, lx_host_destroy,
    lx_host_dictionary_info, lx_host_finish_selection, lx_host_learning_statistics,
    lx_host_maintain, lx_host_persist, lx_host_process, lx_host_process_deferred,
    lx_host_process_with_selection_intent, lx_host_query_slice, lx_host_record_english_exposure,
    lx_host_record_text_commit, lx_host_reload_catalog, lx_host_scheme_info,
    lx_host_select_wubi_checked_deferred, lx_host_set_fuzzy_mask, lx_host_set_jianpin,
    lx_host_set_learning_enabled, lx_host_set_max_candidates, lx_host_set_page_size,
    lx_host_set_scheme, lx_host_set_selection_threshold, lx_host_set_statistics_day,
    lx_host_set_view, lx_host_settings, lx_host_statistics, lx_host_utilities_v1,
    lx_host_utilities_v1_deferred,
};
pub use slice::SliceStore;
pub use utilities_abi::{LX_UTILITIES_VERSION, LxUtilitiesFrameV1};
pub use voice_abi::{
    LX_VOICE_API_VERSION, LX_VOICE_MAX_PAYLOAD_BYTES, LX_VOICE_MAX_RESPONSE_BYTES, LxVoiceEnvelope,
    LxVoiceHost, lx_voice_create, lx_voice_deliver, lx_voice_destroy, lx_voice_process,
};

mod translation_utilities;
