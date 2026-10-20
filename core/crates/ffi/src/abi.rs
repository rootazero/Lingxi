//! Track A 公开 C ABI 类型与冻结常量。
//!
//! 本模块是 Rust / Swift 之间唯一的数据契约，取值全部来自
//! `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §14
//! 「冻结决议记录（2026-10-06，方案 A）」。**不得自行发明数值。**
//!
//! 布局纪律：
//! - 公开类型一律 `#[repr(C)]`，字段只用固定宽度整数与裸指针，禁用 `bool` / C `long` / 隐式布局。
//! - 每个含 `size` / `version` / `flags` 的类型只在此处声明**语义**（注释 + 常量）；
//!   `size` / `version` / `flags` 的**校验**留给后续 decode / process 任务，本任务不实现。
//! - 解码器对 `size` / `version` / `flags` 的检查是**版本 / 长度偏移校验**，不是内存安全措施：
//!   调用方仍必须保证裸指针指向至少 `size_of::<LxEvent>()` 的可读内存，校验只用于拒绝
//!   不匹配的 ABI 版本 / 长度 / 保留位。
//! - Track A 不含 Provider / AI / callbacks / `User` 来源字段。

/// ABI 版本。每次调用严格校验 `version == LX_ABI_VERSION`（校验实现见后续任务）。
///
/// 该常量服务 `LxEvent` / `LxFrame` / `LxSliceRequest` / `LxViewRequest` 等固定布局类型；
/// [`LxHostConfig`] 自 2026-10-18 起改用独立版本号 [`LX_HOST_CONFIG_VERSION`]，二者互不影响。
pub const LX_ABI_VERSION: u32 = 1;

/// 宿主配置版本（`LxHostConfig.version`）。
///
/// 与 [`LX_ABI_VERSION`] **独立**：`LxHostConfig` 是唯一带尾部可选字段的结构，v1（48 字节、
/// 无 `jianpin_enabled`）继续用 `version == LX_ABI_VERSION` 读取；v2（56 字节，新增尾部
/// `jianpin_enabled`）要求 `version == LX_HOST_CONFIG_VERSION`。不得用它改写其它类型的版本语义。
pub const LX_HOST_CONFIG_VERSION: u32 = 2;

// === 事件 tag 全表（`lx_event.kind`）===
/// 空事件 / 占位。
pub const LX_EV_NONE: u32 = 0;
/// 字符输入；`arg0` 承载字符码点，`arg1` 未用。
pub const LX_EV_CHAR: u32 = 1;
/// 退格。
pub const LX_EV_BACKSPACE: u32 = 2;
/// 空格（选中第 0 位候选，保持引擎既有绝对下标语义）。
pub const LX_EV_SPACE: u32 = 3;
/// 回车。
pub const LX_EV_ENTER: u32 = 4;
/// 选择候选；`arg0` 承载**绝对**候选下标。
pub const LX_EV_SELECT: u32 = 5;
/// 移动高亮；`arg1` 承载**有符号**增量（在 FFI 层处理，不进入 `Engine::KeyEvent`）。
pub const LX_EV_MOVE_SELECTION: u32 = 6;
/// 翻页；`arg1` 承载**有符号**增量（在 FFI 层处理，不进入 `Engine::KeyEvent`）。
pub const LX_EV_MOVE_PAGE: u32 = 7;
/// 取消未完成组合，保留 `last_commit` 记忆。
pub const LX_EV_ESCAPE: u32 = 8;
/// 复位：清合成并清 `last_commit`（在 FFI 层路由到 `engine.reset()`）。
pub const LX_EV_RESET: u32 = 9;

// === preedit kind（`lx_preedit.kind`）===
/// 已上屏。
pub const LX_PREEDIT_KIND_COMMITTED: u32 = 0;
/// 待定（正在组字）。
pub const LX_PREEDIT_KIND_PENDING: u32 = 1;
/// 原始输入（degraded mode）。
pub const LX_PREEDIT_KIND_RAW: u32 = 2;

// === candidate kind（`lx_candidate.kind`）===
/// 整句候选。
pub const LX_CAND_KIND_SENTENCE: u32 = 0;
/// 词候选。
pub const LX_CAND_KIND_WORD: u32 = 1;
/// 单字候选。
pub const LX_CAND_KIND_CHAR: u32 = 2;
/// 原始输入候选。
pub const LX_CAND_KIND_RAW: u32 = 3;
/// 补全（前缀续写）候选。
pub const LX_CAND_KIND_COMPLETION: u32 = 4;

// === candidate source（`lx_candidate.source`）===
/// 来自 mmap 静态词库，宿主不得释放。
pub const LX_CAND_SOURCE_STATIC: u32 = 0;
/// Rust 生成或复制的文本，宿主不得释放。
pub const LX_CAND_SOURCE_OWNED: u32 = 1;
// Track A 无 `User` 来源：用户词统一按 `Owned` 呈现（spec §14 (2)）。

// === error flags（`lx_frame.error_flags` 位域）===
/// bit0：错误可恢复（宿主可继续使用上一有效 frame）。
pub const LX_ERROR_FLAG_RECOVERABLE: u32 = 1 << 0;
/// bit1：错误对用户可见。
pub const LX_ERROR_FLAG_USER_VISIBLE: u32 = 1 << 1;

// === stage（`lx_frame.error_stage`）===
/// 无 stage。
pub const LX_STAGE_NONE: u32 = 0;
/// ABI 校验阶段。
pub const LX_STAGE_ABI: u32 = 1;
/// 配置解析阶段。
pub const LX_STAGE_CONFIG: u32 = 2;
/// 词典加载阶段。
pub const LX_STAGE_DICT: u32 = 3;
/// 学习数据阶段。
pub const LX_STAGE_LEARN: u32 = 4;
/// 事件处理阶段。
pub const LX_STAGE_EVENT: u32 = 5;
/// 帧构造阶段。
pub const LX_STAGE_FRAME: u32 = 6;
/// 落盘阶段。
pub const LX_STAGE_PERSIST: u32 = 7;
/// 维护阶段。
pub const LX_STAGE_MAINTAIN: u32 = 8;

/// `lx_host_create` / 各入口的统一返回码。
///
/// 非 `OK` 时返回上一有效 frame；宿主**只消费 `OK`**（spec §14 (6)）。
#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LxStatus {
    /// 成功。
    Ok = 0,
    /// 参数非法（size / version / flags / 指针组合不匹配）。
    InvalidArgument = 1,
    /// 非法 UTF-8。
    InvalidUtf8 = 2,
    /// 非法事件（未知 kind 等）。
    InvalidEvent = 3,
    /// 结果过期。
    StaleResult = 4,
    /// 未找到。
    NotFound = 5,
    /// 背压。
    Backpressure = 6,
    /// 事务被拒绝。
    TransactionRejected = 7,
    /// 内部错误（含 panic containment）。
    Internal = 8,
}

/// 不拥有内存、只在调用期间有效的字节切片。
///
/// `ptr == NULL && len == 0` 表示空字节；`len > 0` 时 `ptr` 必须非空且内容为
/// 有效 UTF-8（除非字段明确声明为不透明 bytes）。`_pad` 仅用于显式对齐，值恒为 0。
///
/// size = 16，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxBytes {
    /// 偏移 0：字节起始指针（只读，借用，不转移所有权）。
    pub ptr: *const u8,
    /// 偏移 8：字节长度。
    pub len: u32,
    /// 偏移 12：显式填充，恒为 0。
    pub _pad: u32,
}

/// 单次输入事件。
///
/// `size` 必须等于 `sizeof(LxEvent)`；`version` 必须等于 [`LX_ABI_VERSION`]；
/// `flags` Track A 未用，必须为 0。三项校验不匹配返回 `INVALID_ARGUMENT`；
/// 未知 `kind`、或 kind 相关 payload 非法返回 `INVALID_EVENT`。校验实现见后续任务。
///
/// `arg0` / `arg1` 按 `kind` 解释；Track A **未使用的字段必须为 0**，非零 reserved
/// payload 返回 `INVALID_EVENT`：
/// - `CHAR`：`arg0` 为可打印 ASCII 码点（`0x20..=0x7e`），`arg1 == 0`。
/// - `BACKSPACE` / `SPACE` / `ENTER` / `ESCAPE` / `RESET`：`arg0 == 0 && arg1 == 0`。
/// - `SELECT`：`arg0` 为绝对候选下标（`<= u32::MAX`），`arg1 == 0`。
/// - `MOVE_SELECTION` / `MOVE_PAGE`：`arg1` 为有符号增量（二补码，`i16` 范围），`arg0 == 0`。
///
/// size = 40，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxEvent {
    /// 偏移 0：`sizeof(LxEvent)`。
    pub size: u32,
    /// 偏移 4：`LX_ABI_VERSION`。
    pub version: u32,
    /// 偏移 8：`LX_EV_*` tag。
    pub kind: u32,
    /// 偏移 12：标志位，Track A 必须为 0。
    pub flags: u32,
    /// 偏移 16：宿主注入的单调时间。
    pub now_ms: u64,
    /// 偏移 24：kind 相关（`CHAR`：字符；`SELECT`：绝对下标）。
    pub arg0: u64,
    /// 偏移 32：kind 相关（`MOVE_SELECTION` / `MOVE_PAGE`：有符号增量）。
    pub arg1: u64,
}

/// 帧内的 preedit 项。
///
/// size = 24，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxPreedit {
    /// 偏移 0：文本。
    pub text: LxBytes,
    /// 偏移 16：`LX_PREEDIT_KIND_*`。
    pub kind: u32,
    /// 偏移 20：显式填充，恒为 0。
    pub _pad: u32,
}

/// 帧内的候选项。
///
/// size = 32，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxCandidate {
    /// 偏移 0：候选文本。
    pub text: LxBytes,
    /// 偏移 16：该候选覆盖的剩余键数。
    pub key_span: u32,
    /// 偏移 20：`LX_CAND_KIND_*`。
    pub kind: u32,
    /// 偏移 24：`LX_CAND_SOURCE_*`（无 `User`）。
    pub source: u32,
    /// 偏移 28：显式填充，恒为 0。
    pub _pad: u32,
}

/// 调用期间有效的语义快照。
///
/// `size` 必须等于 `sizeof(LxFrame)`；`version` 必须等于 [`LX_ABI_VERSION`]。
/// 返回的 `lx_frame` 只在下一次同一 handle 调用前有效；宿主跨调用保存必须复制字节。
///
/// size = 112，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxFrame {
    /// 偏移 0：`sizeof(LxFrame)`。
    pub size: u32,
    /// 偏移 4：`LX_ABI_VERSION`。
    pub version: u32,
    /// 偏移 8：结果 generation。
    pub generation: u64,
    /// 偏移 16：宿主生成的 session id。
    pub session_id: u64,
    /// 偏移 24：preedit 数组指针。
    pub preedit_ptr: *const LxPreedit,
    /// 偏移 32：preedit 数量。
    pub preedit_count: u32,
    /// 偏移 36：候选是否还有更多（分页）。
    pub has_more: u32,
    /// 偏移 40：候选数组指针。
    pub candidates_ptr: *const LxCandidate,
    /// 偏移 48：候选数量。
    pub candidate_count: u32,
    /// 偏移 52：窗口起点（FFI 持有的展示层状态）。
    pub window_start: u32,
    /// 偏移 56：当前高亮下标（FFI 持有的展示层状态）。
    pub highlight: u32,
    /// 偏移 60：候选是否被截断。
    pub truncated: u32,
    /// 偏移 64：最终上屏字节。
    pub commit: LxBytes,
    /// 偏移 80：落盘提示。
    pub persist_hint: u32,
    /// 偏移 84：`LX_STAGE_*`。
    pub error_stage: u32,
    /// 偏移 88：`LxStatus` 值。
    pub error_code: u32,
    /// 偏移 92：`LX_ERROR_FLAG_*` 位域。
    pub error_flags: u32,
    /// 偏移 96：非敏感错误明细。
    pub error_detail: LxBytes,
}

/// 宿主创建配置。
///
/// 版本化读取（2026-10-18 修订）：解码器先只读偏移 0 的 `size`，再按声明 `size` 分支：
/// - `size == 48`（v1）：要求 `version == `[`LX_ABI_VERSION`]，结构在偏移 48 结束，
///   `jianpin_enabled` 默认 1（旧宿主语义：简拼开）。
/// - `size == 56`（v2，当前）：要求 `version == `[`LX_HOST_CONFIG_VERSION`]，读取偏移 48 的
///   `jianpin_enabled`。
///
/// 其余 `size`、或 `size` / `version` 组合不匹配返回 `INVALID_ARGUMENT`；解码只按声明 `size`
/// 读取，绝不读边界外内存。`dict_path` / `learn_dir` 为绝对路径、UTF-8、非 NUL 的 [`LxBytes`]；
/// `learn_dir` 为空（`len == 0`）表示不启用 learner。Track A 不含 Provider / AI 字段。
///
/// size = 56，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostConfig {
    /// 偏移 0：`sizeof(LxHostConfig)`（56）。
    pub size: u32,
    /// 偏移 4：[`LX_HOST_CONFIG_VERSION`]（v2）；v1 为 [`LX_ABI_VERSION`]。
    pub version: u32,
    /// 偏移 8：词典绝对路径。
    pub dict_path: LxBytes,
    /// 偏移 24：学习目录绝对路径；空表示无 learner。
    pub learn_dir: LxBytes,
    /// 偏移 40：分页大小，默认 9，有效范围 1..=64。
    pub page_size: u32,
    /// 偏移 44：scheme，`0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、
    /// `4 = sogou`、`5 = abc`、`6 = jiajia`、`7 = ziguang`；其余值非法。
    pub scheme: u32,
    /// 偏移 48：简拼开关，`0 = 关`、`1 = 开`（仅 v2）。v1 不读取该字段，按 1 处理。
    pub jianpin_enabled: u32,
}

/// 候选切片查询请求（`lx_host_query_slice` 的只读输入）。
///
/// `size` 必须等于 `sizeof(LxSliceRequest)`；`version` 必须等于 [`LX_ABI_VERSION`]；
/// `flags` / `reserved0` 必须为 0；`limit` 有效范围 `1..=45`。请求按 **exact start**
/// 解释：`0 <= start <= total`，`start == total` 返回空尾，不回拉、不对齐。
///
/// size = 32，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxSliceRequest {
    /// 偏移 0：`sizeof(LxSliceRequest)`。
    pub size: u32,
    /// 偏移 4：`LX_ABI_VERSION`。
    pub version: u32,
    /// 偏移 8：宿主持有的当前 generation；不匹配返回 `STALE_RESULT`。
    pub expected_generation: u64,
    /// 偏移 16：绝对起始下标（exact）。
    pub start: u32,
    /// 偏移 20：最多返回项数，`1..=45`。
    pub limit: u32,
    /// 偏移 24：保留标志，必须为 0。
    pub flags: u32,
    /// 偏移 28：保留字段，必须为 0。
    pub reserved0: u32,
}

/// 候选切片结果（Rust 独立 slice store 持有）。
///
/// `size` 恒为 `sizeof(LxSliceResult)`、`version` 恒为 [`LX_ABI_VERSION`]；`has_more` 只取
/// 0 / 1；`count == 0` 时 `items == NULL`。结果、`items` 与全部文本均为借用，只在
/// **下一次任意同一 handle 调用开始前**有效（含失败调用）；宿主必须在此前复制。
///
/// size = 48，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxSliceResult {
    /// 偏移 0：`sizeof(LxSliceResult)`。
    pub size: u32,
    /// 偏移 4：`LX_ABI_VERSION`。
    pub version: u32,
    /// 偏移 8：结果所属 generation。
    pub generation: u64,
    /// 偏移 16：宿主 session id（Track A 恒为 0）。
    pub session_id: u64,
    /// 偏移 24：完整候选表总数。
    pub total: u32,
    /// 偏移 28：实际起点，恒等于请求 `start`。
    pub actual_start: u32,
    /// 偏移 32：返回项数，`min(limit, total - start)`。
    pub count: u32,
    /// 偏移 36：`start + count < total` 时为 1，否则为 0。
    pub has_more: u32,
    /// 偏移 40：候选数组指针；`count == 0` 时为 NULL。
    pub items: *const LxCandidate,
}

/// 精确视窗请求（`lx_host_set_view` 的只读输入）。
///
/// `size` 必须等于 `sizeof(LxViewRequest)`；`version` 必须等于 [`LX_ABI_VERSION`]；
/// `flags` / `reserved0` 必须为 0。`total > 0` 时要求 `start < total` 且
/// `highlight ∈ [start, min(start + 45, total))`；`total == 0` 仅接受 `0 / 0`。
/// 非法目标拒绝，不 clamp。
///
/// size = 32，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxViewRequest {
    /// 偏移 0：`sizeof(LxViewRequest)`。
    pub size: u32,
    /// 偏移 4：`LX_ABI_VERSION`。
    pub version: u32,
    /// 偏移 8：宿主持有的当前 generation；不匹配返回 `STALE_RESULT`。
    pub expected_generation: u64,
    /// 偏移 16：可见窗口绝对起点（exact）。
    pub start: u32,
    /// 偏移 20：绝对高亮下标。
    pub highlight: u32,
    /// 偏移 24：保留标志，必须为 0。
    pub flags: u32,
    /// 偏移 28：保留字段，必须为 0。
    pub reserved0: u32,
}
