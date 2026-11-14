//! Track A 事件解码：校验单个 [`LxEvent`] 并解码为 [`DecodedEvent`]。
//!
//! 纪律（spec §3.2 / §3.3 / §14）：
//! - 所有字段校验先于任何状态借用或副作用；本模块不持有、不修改任何状态。
//! - 不解引用 `NULL`；先读 4 字节 `size` 头部并严格校验，再读完整结构体。
//! - 严格校验 `size == sizeof(LxEvent)`、`version == LX_ABI_VERSION`、`flags == 0`。
//! - 未使用的 `arg0` / `arg1` 严格拒绝（必须为 0）：冻结 ABI 注释把二者定义为
//!   「kind 相关」，未知 payload 会被静默忽略——这里选择严格拒绝，避免宿主用错字段
//!   而无声降级。见 `task-2b-report.md`。
//! - `unsafe` 只出现在本模块读取宿主裸指针的两处，且各自写明不变量；无整数运算溢出路径。

use core::mem::size_of;

use crate::abi::{
    LX_ABI_VERSION, LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_DIGIT, LX_EV_ENTER, LX_EV_ESCAPE,
    LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_RESET, LX_EV_SELECT, LX_EV_SELECT_PINYIN,
    LX_EV_SPACE, LX_STAGE_ABI, LxEvent, LxSliceRequest, LxStatus, LxViewRequest,
};

/// `LxSliceRequest` / `LxViewRequest` 共享的 `limit` 上界：spec §3.1 / §3.2。
/// 不属于 ABI 公开常量（`lx_host_query_slice` 是 1..=45；`set_view` 的窗宽是 45）。
const VIEW_WINDOW: u32 = 45;
/// `LxSliceRequest.limit` 下界：至少返回 1 项。
const SLICE_LIMIT_MIN: u32 = 1;

/// `Char` 事件允许的字符下界：可打印 ASCII 起点（空格）。
const CHAR_MIN: u64 = 0x20;
/// `Char` 事件允许的字符上界：可打印 ASCII 终点（`~`）。
const CHAR_MAX: u64 = 0x7e;

/// 一次被接受事件的 Rust 表示。
///
/// 只承载 Track A 九个事件；`MoveSelection` / `MovePage` 的 `delta` 已在 FFI 层按
/// 二补码解出为 `i16`（spec §3.3、§14 (9)）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DecodedEvent {
    /// 无修饰可打印 ASCII 字符。
    Char {
        ch: u8,
        now_ms: u64,
    },
    /// 退格。
    Backspace {
        now_ms: u64,
    },
    /// 空格（选中第 0 位候选）。
    Space {
        now_ms: u64,
    },
    /// 回车（上屏原始字母）。
    Enter {
        now_ms: u64,
    },
    /// 绝对候选下标选择。
    Select {
        index: u32,
        now_ms: u64,
    },
    Digit {
        digit: u8,
        now_ms: u64,
    },
    SelectPinyin {
        index: u32,
        now_ms: u64,
    },
    /// 高亮按步移动（有符号增量）。
    MoveSelection {
        delta: i16,
        now_ms: u64,
    },
    /// 候选翻页（有符号页增量）。
    MovePage {
        delta: i16,
        now_ms: u64,
    },
    /// 取消未完成组合，保留 `last_commit` 记忆。
    Escape {
        now_ms: u64,
    },
    /// 复位：清合成并清 `last_commit` 记忆。
    Reset {
        now_ms: u64,
    },
}

/// FFI 边界错误。
///
/// 至少携带可映射到 ABI `lx_status` 的 [`LxStatus`] 与 `lx_stage`；本任务只产生
/// `INVALID_ARGUMENT`（结构级：NULL / size / version / flags）与 `INVALID_EVENT`
/// （kind 未知或 kind 相关 payload 非法）。不新增 ABI status。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FfiError {
    status: LxStatus,
    stage: u32,
}

impl FfiError {
    /// 构造 ABI 阶段错误。
    pub const fn abi(status: LxStatus) -> Self {
        Self {
            status,
            stage: LX_STAGE_ABI,
        }
    }

    /// 对应的 ABI status。
    pub const fn status(self) -> LxStatus {
        self.status
    }

    /// 对应的 ABI stage。
    pub const fn stage(self) -> u32 {
        self.stage
    }
}

impl core::fmt::Display for FfiError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        write!(f, "ffi error: {:?} at stage {}", self.status, self.stage)
    }
}

impl std::error::Error for FfiError {}

/// 校验并解码宿主传入的单个事件。
///
/// 校验顺序：非空 → `size` 严格相等 → 完整读取 → `version` / `flags` → `kind` 分发
/// → kind 相关 `arg0` / `arg1`。任一失败返回 [`FfiError`]，不 panic、不写任何状态。
///
/// # Safety
///
/// `raw` 为 `NULL` 时直接返回错误、绝不解引用。`raw` 非空时，调用方必须保证它指向一块
/// **至少可读 `size_of::<LxEvent>()`（40）字节**、按 `LxEvent` 布局填充的内存；首字段
/// `size` 声明的长度被信任。函数只做只读访问，不使用 `slice::from_raw_parts`。
pub unsafe fn decode_event(raw: *const LxEvent) -> Result<DecodedEvent, FfiError> {
    // (1) 空指针：在任何读取之前拒绝。
    if raw.is_null() {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }

    // (2) 先读首字段 `size`（偏移 0，4 字节），此步不读完整结构体。
    // SAFETY: `raw` 非空；调用方保证其至少指向可读的 `LxEvent` 首 4 字节。
    let declared_size = unsafe { core::ptr::read_unaligned(raw.cast::<u32>()) };
    if declared_size != size_of::<LxEvent>() as u32 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }

    // (3) `size` 匹配后读取完整事件；固定 40 字节，无整数运算。
    // SAFETY: 调用方保证 `declared_size` 可信且缓冲区至少 `sizeof(LxEvent)` 字节。
    let ev = unsafe { core::ptr::read_unaligned(raw) };

    // (4) 结构级校验：version 严格相等、flags 必须为 0。
    if ev.version != LX_ABI_VERSION || ev.flags != 0 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }

    // (5) 按 kind 解码；`NONE` 与未知 kind 一律 INVALID_EVENT。
    let now_ms = ev.now_ms;
    match ev.kind {
        LX_EV_CHAR => Ok(DecodedEvent::Char {
            ch: decode_char(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_BACKSPACE => {
            decode_no_args(ev.arg0, ev.arg1)?;
            Ok(DecodedEvent::Backspace { now_ms })
        }
        LX_EV_SPACE => {
            decode_no_args(ev.arg0, ev.arg1)?;
            Ok(DecodedEvent::Space { now_ms })
        }
        LX_EV_ENTER => {
            decode_no_args(ev.arg0, ev.arg1)?;
            Ok(DecodedEvent::Enter { now_ms })
        }
        LX_EV_SELECT => Ok(DecodedEvent::Select {
            index: decode_select(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_DIGIT => Ok(DecodedEvent::Digit {
            digit: decode_digit(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_SELECT_PINYIN => Ok(DecodedEvent::SelectPinyin {
            index: decode_select(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_MOVE_SELECTION => Ok(DecodedEvent::MoveSelection {
            delta: decode_delta(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_MOVE_PAGE => Ok(DecodedEvent::MovePage {
            delta: decode_delta(ev.arg0, ev.arg1)?,
            now_ms,
        }),
        LX_EV_ESCAPE => {
            decode_no_args(ev.arg0, ev.arg1)?;
            Ok(DecodedEvent::Escape { now_ms })
        }
        LX_EV_RESET => {
            decode_no_args(ev.arg0, ev.arg1)?;
            Ok(DecodedEvent::Reset { now_ms })
        }
        _ => Err(FfiError::abi(LxStatus::InvalidEvent)),
    }
}

/// 解码 `Char`：`arg0` 为可打印 ASCII（0x20..=0x7e），`arg1` 必须为 0。
fn decode_char(arg0: u64, arg1: u64) -> Result<u8, FfiError> {
    if !(CHAR_MIN..=CHAR_MAX).contains(&arg0) || arg1 != 0 {
        return Err(FfiError::abi(LxStatus::InvalidEvent));
    }
    Ok(arg0 as u8)
}

/// Decode the numeric ABI digit and convert it to the ASCII byte consumed by the engine.
fn decode_digit(arg0: u64, arg1: u64) -> Result<u8, FfiError> {
    if arg1 != 0 || !(arg0 == 1 || (2..=9).contains(&arg0)) {
        return Err(FfiError::abi(LxStatus::InvalidEvent));
    }
    Ok(b'0' + arg0 as u8)
}

/// 无参数事件：`arg0` 与 `arg1` 必须都为 0（严格拒绝未使用 payload）。
fn decode_no_args(arg0: u64, arg1: u64) -> Result<(), FfiError> {
    if arg0 != 0 || arg1 != 0 {
        return Err(FfiError::abi(LxStatus::InvalidEvent));
    }
    Ok(())
}

/// 解码 `Select`：`arg0` 必须能表示为 `u32`（高 32 位为 0），`arg1` 必须为 0。
fn decode_select(arg0: u64, arg1: u64) -> Result<u32, FfiError> {
    if arg1 != 0 || arg0 > u64::from(u32::MAX) {
        return Err(FfiError::abi(LxStatus::InvalidEvent));
    }
    Ok(arg0 as u32)
}

/// 解码有符号增量：`arg0` 必须为 0；`arg1` 先按 `as i64`（二补码）解释再收窄到 `i16`。
fn decode_delta(arg0: u64, arg1: u64) -> Result<i16, FfiError> {
    if arg0 != 0 {
        return Err(FfiError::abi(LxStatus::InvalidEvent));
    }
    let signed = arg1 as i64;
    i16::try_from(signed).map_err(|_| FfiError::abi(LxStatus::InvalidEvent))
}

/// Task 4：解码 `lx_host_query_slice` 的只读输入 [`LxSliceRequest`]。
///
/// 校验顺序：非空 → `size` 严格相等 → 完整读取 → `version` / `flags` / `reserved0`
/// → `limit ∈ 1..=45`。任一失败返回 [`FfiError`]。**不**做 `expected_generation` /
/// `start` 的范围校验——这两项属于 host 在 generation 之后、range 之前的语义校验。
///
/// # Safety
/// `raw` 非空时调用方必须保证它指向至少可读 `size_of::<LxSliceRequest>()` 字节的
/// 合法内存；首字段 `size` 声明的长度被信任。函数只做只读访问。
pub unsafe fn decode_slice_request(raw: *const LxSliceRequest) -> Result<LxSliceRequest, FfiError> {
    // (1) 空指针。
    if raw.is_null() {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    // (2) 先读首字段 `size`（4 字节），不读完整结构体。
    // SAFETY: `raw` 非空；调用方保证首 4 字节可读。
    let declared_size = unsafe { core::ptr::read_unaligned(raw.cast::<u32>()) };
    if declared_size != size_of::<LxSliceRequest>() as u32 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    // (3) 完整读取。
    // SAFETY: `declared_size` 可信且缓冲区至少 `sizeof(LxSliceRequest)` 字节。
    let req = unsafe { core::ptr::read_unaligned(raw) };
    // (4) 结构级校验：version、flags、reserved0。
    if req.version != LX_ABI_VERSION || req.flags != 0 || req.reserved0 != 0 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    // (5) `limit` 必须在 1..=45 之间；范围校验留给 host。
    if !(SLICE_LIMIT_MIN..=VIEW_WINDOW).contains(&req.limit) {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    Ok(req)
}

/// Task 4：解码 `lx_host_set_view` 的只读输入 [`LxViewRequest`]。
///
/// 校验顺序：非空 → `size` 严格相等 → 完整读取 → `version` / `flags` / `reserved0`。
/// `start` / `highlight` 的范围（`total == 0` 仅 0/0；`total > 0` 时
/// `start < total` 且 `highlight ∈ [start, min(start + 45, total))`）由 host 在
/// generation 校验之后判断——结构层不区分组合是否非空。
///
/// # Safety
/// `raw` 非空时调用方必须保证它指向至少可读 `size_of::<LxViewRequest>()` 字节的
/// 合法内存；首字段 `size` 声明的长度被信任。函数只做只读访问。
pub unsafe fn decode_view_request(raw: *const LxViewRequest) -> Result<LxViewRequest, FfiError> {
    if raw.is_null() {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    let declared_size = unsafe { core::ptr::read_unaligned(raw.cast::<u32>()) };
    if declared_size != size_of::<LxViewRequest>() as u32 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    let req = unsafe { core::ptr::read_unaligned(raw) };
    if req.version != LX_ABI_VERSION || req.flags != 0 || req.reserved0 != 0 {
        return Err(FfiError::abi(LxStatus::InvalidArgument));
    }
    Ok(req)
}
