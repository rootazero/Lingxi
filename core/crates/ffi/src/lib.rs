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

pub use abi::{
    LX_ABI_VERSION, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION, LX_CAND_KIND_RAW,
    LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD, LX_CAND_SOURCE_OWNED, LX_CAND_SOURCE_STATIC,
    LX_ERROR_FLAG_RECOVERABLE, LX_ERROR_FLAG_USER_VISIBLE, LX_EV_BACKSPACE, LX_EV_CHAR,
    LX_EV_ENTER, LX_EV_ESCAPE, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_NONE, LX_EV_RESET,
    LX_EV_SELECT, LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LX_PREEDIT_KIND_COMMITTED,
    LX_PREEDIT_KIND_PENDING, LX_PREEDIT_KIND_RAW, LX_STAGE_ABI, LX_STAGE_CONFIG, LX_STAGE_DICT,
    LX_STAGE_EVENT, LX_STAGE_FRAME, LX_STAGE_LEARN, LX_STAGE_MAINTAIN, LX_STAGE_NONE,
    LX_STAGE_PERSIST, LxBytes, LxCandidate, LxEvent, LxFrame, LxHostConfig, LxPreedit,
    LxSliceRequest, LxSliceResult, LxStatus, LxViewRequest,
};
pub use ai_abi::{
    lx_host_ai_deliver, lx_host_ai_process, lx_host_ai_snapshot, lx_host_select_candidate_v2,
};
pub use decode::{DecodedEvent, FfiError, decode_event, decode_slice_request, decode_view_request};
pub use host::{
    LxHost, lx_host_create, lx_host_current_frame, lx_host_destroy, lx_host_maintain,
    lx_host_persist, lx_host_process, lx_host_query_slice, lx_host_set_jianpin, lx_host_set_scheme,
    lx_host_set_view,
};
pub use slice::SliceStore;
