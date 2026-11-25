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

/// 宿主配置版本 2（56 字节，2026-10-18）：尾部新增 `jianpin_enabled`。
///
/// 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
pub const LX_HOST_CONFIG_VERSION_V2: u32 = 2;

/// 宿主配置版本 3（72 字节，2026-10-21）：尾部新增 `max_candidates` / `fuzzy_mask` / 保留字段。
///
/// 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
pub const LX_HOST_CONFIG_VERSION_V3: u32 = 3;

/// 宿主配置版本 4（88 字节，2026-10-24）：尾部新增可选 `english_path`。
///
/// 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
pub const LX_HOST_CONFIG_VERSION_V4: u32 = 4;

/// 宿主配置版本（`LxHostConfig.version`），当前为 5（2026-10-29 emoji 资源与本地候选开关）。
///
/// 与 [`LX_ABI_VERSION`] **独立**：`LxHostConfig` 是唯一带尾部可选字段的结构。
/// 版本化读取矩阵：
/// - v1（48 字节）继续用 `version == LX_ABI_VERSION`，`jianpin_enabled` 取旧语义 1；
/// - v2（56 字节）要求 `version == LX_HOST_CONFIG_VERSION_V2`；
/// - v3（72 字节）要求 `version == LX_HOST_CONFIG_VERSION_V3`，英语路径取 `None`；
/// - v4（88 字节）要求 `version == LX_HOST_CONFIG_VERSION_V4`，尾部新增可选
///   `english_path`；emoji 路径取 `None`，两个本地候选开关取默认开；
/// - v5（112 字节，当前）要求 `version == LX_HOST_CONFIG_VERSION`，尾部新增可选
///   `emoji_path` 与 `english_candidates_enabled` / `emoji_candidates_enabled`。
///
/// 不得用它改写其它类型的版本语义。
pub const LX_HOST_CONFIG_VERSION: u32 = 5;

/// 候选 ABI v1：旧 frame / slice 结果携带的候选记录布局。
pub const LX_CANDIDATE_ABI_VERSION_V1: u32 = 1;
/// 候选 ABI v2：当前 frame / slice 结果携带的候选记录布局。
pub const LX_CANDIDATE_ABI_VERSION: u32 = 2;

// === 设置快照 / 词库 / 学习统计 / 输入方案查询（settings UI Task 6）===

/// [`LxHostSettings`] 的版本。
pub const LX_SETTINGS_VERSION: u32 = 1;
/// [`LxDictionaryInfo`] 的版本。
pub const LX_DICTIONARY_INFO_VERSION: u32 = 1;
/// [`LxLearningStatistics`] 的版本。
pub const LX_LEARNING_STATISTICS_VERSION: u32 = 1;
/// [`LxSchemeInfo`] 的版本。
pub const LX_SCHEME_INFO_VERSION: u32 = 1;

pub const LX_STATISTICS_VERSION: u32 = 1;
pub const LX_STATISTICS_SECTION_USAGE: u32 = 1;
pub const LX_STATISTICS_SECTION_VOCABULARY: u32 = 2;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LxUsageCounts {
    pub hanzi: u64,
    pub chinese_words: u64,
    pub english_words: u64,
    pub commits: u64,
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LxUsageSummary {
    pub today: LxUsageCounts,
    pub recent_7_days: LxUsageCounts,
    pub total: LxUsageCounts,
    pub active_days: u64,
    pub first_day: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LxVocabularyLevel {
    pub level: [u8; 2],
    pub total: u64,
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LxVocabularySummary {
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
    pub used: u64,
    pub new_this_week: u64,
    pub levels: [LxVocabularyLevel; 6],
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LxStatisticsSummary {
    pub size: u32,
    pub version: u32,
    pub available: u32,
    pub levels_available: u32,
    pub usage: LxUsageSummary,
    pub vocabulary: LxVocabularySummary,
}

pub const LX_MAX_CANDIDATES_LIMIT: u32 = 64;
/// `page_size` 的有效上限（与 `LxHostConfig.page_size` 校验一致）。
pub const LX_PAGE_SIZE_LIMIT: u32 = 64;

// F2 模糊音位映射（2026-10-21）：一位一条规则，位序与 `pinyin::FUZZY_RULES` 完全一致。
// 宿主只按位打包，不得自行发明位序；未定义位必须为 0。
/// `z/zh`。
pub const LX_FUZZY_Z_ZH: u32 = 1 << 0;
/// `c/ch`。
pub const LX_FUZZY_C_CH: u32 = 1 << 1;
/// `s/sh`。
pub const LX_FUZZY_S_SH: u32 = 1 << 2;
/// `n/l`。
pub const LX_FUZZY_N_L: u32 = 1 << 3;
/// `f/h`。
pub const LX_FUZZY_F_H: u32 = 1 << 4;
/// `r/l`。
pub const LX_FUZZY_R_L: u32 = 1 << 5;
/// `an/ang`。
pub const LX_FUZZY_AN_ANG: u32 = 1 << 6;
/// `en/eng`。
pub const LX_FUZZY_EN_ENG: u32 = 1 << 7;
/// `in/ing`。
pub const LX_FUZZY_IN_ING: u32 = 1 << 8;
/// `ian/iang`。
pub const LX_FUZZY_IAN_IANG: u32 = 1 << 9;
/// `uan/uang`。
pub const LX_FUZZY_UAN_UANG: u32 = 1 << 10;
/// 全部 11 条规则；`fuzzy_mask & !LX_FUZZY_MASK_ALL != 0` 为非法。
pub const LX_FUZZY_MASK_ALL: u32 = (1 << 11) - 1;

// F4 运行时可变更边界（2026-10-21）：位图同时用于 `LxHostSettings` 的两个掩码字段。
/// 输入方案：运行时可切换（`lx_host_set_scheme`）。
pub const LX_SETTING_SCHEME: u32 = 1 << 0;
/// 简拼开关：运行时可切换（`lx_host_set_jianpin`）。
pub const LX_SETTING_JIANPIN: u32 = 1 << 1;
/// 每页候选数：运行时可切换（`lx_host_set_page_size`）。
pub const LX_SETTING_PAGE_SIZE: u32 = 1 << 2;
/// 候选总数上限：运行时可切换（`lx_host_set_max_candidates`）。
pub const LX_SETTING_MAX_CANDIDATES: u32 = 1 << 3;
/// 模糊音掩码：运行时可切换（`lx_host_set_fuzzy_mask`）。
pub const LX_SETTING_FUZZY_MASK: u32 = 1 << 4;
/// 学习开关：运行时可切换（`lx_host_set_learning_enabled`）。
pub const LX_SETTING_LEARNING_ENABLED: u32 = 1 << 5;
/// 基础词库路径：只在 `lx_host_create` 生效，换库必须重建宿主（restart required）。
pub const LX_SETTING_DICT_PATH: u32 = 1 << 6;
/// 学习目录：只在 `lx_host_create` 生效，换目录必须重建宿主（restart required）。
pub const LX_SETTING_LEARN_DIR: u32 = 1 << 7;
/// 可在运行中通过 setter 修改的设置全集。
pub const LX_SETTINGS_RUNTIME_MUTABLE: u32 = LX_SETTING_SCHEME
    | LX_SETTING_JIANPIN
    | LX_SETTING_PAGE_SIZE
    | LX_SETTING_MAX_CANDIDATES
    | LX_SETTING_FUZZY_MASK
    | LX_SETTING_LEARNING_ENABLED;
/// 只能重建宿主才能修改的设置全集。
pub const LX_SETTINGS_RESTART_REQUIRED: u32 = LX_SETTING_DICT_PATH | LX_SETTING_LEARN_DIR;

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
pub const LX_EV_DIGIT: u32 = 10;
pub const LX_EV_SELECT_PINYIN: u32 = 11;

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
/// 本地 emoji 注释候选（Rust 生成、`LX_CAND_SOURCE_OWNED`、无英文 flag、无 AI 星标）。
pub const LX_CAND_KIND_EMOJI: u32 = 5;
/// Engine-owned confirmed local expression; opaque token remains inside Rust.
pub const LX_CAND_KIND_PERSONAL_EXPRESSION: u32 = 6;
/// Engine-owned utility suggestion; selection emits an external CommitPlan.
pub const LX_CAND_KIND_UTILITY: u32 = 7;
/// Native Wubi 86 shape-code hit, never a phonetic identity.
pub const LX_CAND_KIND_WUBI86: u32 = 8;
/// Native Wubi 86 input scheme.
pub const LX_SCHEME_WUBI86: u32 = 9;

// === candidate source（`lx_candidate.source`）===
/// 候选来源（`lx_candidate.source`）。
///
/// 候选身份由 `flags` 承载，`source` 仍然是所有权 / 生命周期分类。
/// 来自 mmap 静态词库，宿主不得释放。
pub const LX_CAND_SOURCE_STATIC: u32 = 0;
/// Rust 生成或复制的文本，宿主不得释放。
pub const LX_CAND_SOURCE_OWNED: u32 = 1;
// Track A 无 `User` 来源：用户词统一按 `Owned` 呈现（spec §14 (2)）。

/// 候选 flags（`lx_candidate.flags`）的唯一定义位。
///
/// v1 布局把末位记为 `_pad == 0`；v2 布局由所属 frame / slice 结果的候选 ABI 标记显式
/// 选定，旧记录绝不会被当成 flags 解码。
/// 英语 exact 候选；其余候选必须保持为 0。
pub const LX_CAND_FLAG_ENGLISH: u32 = 1 << 0;
/// 当前候选 flags 的全集；未知位必须被宿主拒绝。
pub const LX_CAND_FLAGS_ALL: u32 = LX_CAND_FLAG_ENGLISH;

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
    /// Unsupported by this FFI boundary.
    Unsupported = 9,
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

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostByteArrayV1 {
    pub ptr: *const LxBytes,
    pub count: u32,
    pub _pad: u32,
}

/// Explicitly selected sidecar: 2 (English), 3 (Emoji), or 6 (Wubi 86), at most one of each.
/// Role 6 must match the Wubi resource ID and path in the active manifest and its verified
/// receipt. An active manifest declaring Wubi requires this role. Invalid or duplicate files
/// and platform-owned roles (e.g. levels and auxiliary) return `LxStatus::InvalidArgument`.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostSidecarV1 {
    pub resource_id: LxBytes,
    pub path: LxBytes,
    pub role: u32,
    pub _pad: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostVerificationReceiptV1 {
    pub resource_id: LxBytes,
    pub release_id: LxBytes,
    pub relative_path: LxBytes,
    pub sha256: LxBytes,
    pub byte_length: u64,
    pub modified_seconds: u64,
    pub modified_nanoseconds: u32,
    pub _pad: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostImportedResourceV1 {
    pub id: LxBytes,
    pub path: LxBytes,
    pub kind: u32,
    pub _pad: u32,
    pub byte_length: u64,
    pub entry_count: u32,
    pub _pad2: u32,
    pub receipt: LxHostVerificationReceiptV1,
}

/// Repeatable distribution sidecar role for opting out of an official extension.
/// The resource ID and path must match the active manifest; no payload is opened for this role.
pub const LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION: u32 = 7;

/// Borrowed distribution metadata. All pointed-to data is consumed during the call only.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostDistributionV1 {
    pub size: u32,
    pub version: u32,
    pub distribution_root: LxBytes,
    pub manifest_bytes: LxBytes,
    pub active_release_id: LxBytes,
    pub previous_release_id: LxBytes,
    pub imported_selection_ids: LxHostByteArrayV1,
    pub imported: *const LxHostImportedResourceV1,
    pub imported_count: u32,
    pub imported_pad: u32,
    pub receipts: *const LxHostVerificationReceiptV1,
    pub receipts_count: u32,
    pub receipts_pad: u32,
    pub sidecars: *const LxHostSidecarV1,
    pub sidecars_count: u32,
    pub sidecars_pad: u32,
}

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

/// 旧版候选记录（v1，32 字节），仅由旧 frame / slice 结果携带。
///
/// 末位是填充，必须保持为 0；保留为具名类型，使旧结果能在不赋予旧字节新含义的前提下解码。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxCandidateV1 {
    pub text: LxBytes,
    pub key_span: u32,
    pub kind: u32,
    pub source: u32,
    pub _pad: u32,
}

/// 当前候选记录（v2，32 字节）。
///
/// `flags` 是新布局对旧 `_pad` 的正式替换，**只有**当所属结果声明
/// [`LX_CANDIDATE_ABI_VERSION`] 时才有意义；旧结果末位一律按 0 处理。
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
    /// 偏移 28：`LX_CAND_FLAG_*` 位域；未定义位必须为 0。
    pub flags: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxPinyinChoice {
    pub text: LxBytes,
    pub key_span: u32,
    pub _pad: u32,
}

/// 调用期间有效的语义快照。
///
/// `size` 必须等于 `sizeof(LxFrame)`；`version` 必须等于 [`LX_ABI_VERSION`]。
/// 返回的 `lx_frame` 只在下一次同一 handle 调用前有效；宿主跨调用保存必须复制字节。
///
/// size = 136，align = 8。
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
    /// 偏移 112：候选记录 ABI 版本；当前为 [`LX_CANDIDATE_ABI_VERSION`]。
    pub candidate_abi_version: u32,
    pub candidate_stride: u32,
    /// 偏移 120：九宫格拼音选择数组指针。
    pub pinyin_choices_ptr: *const LxPinyinChoice,
    /// 偏移 128：九宫格拼音选择数量。
    pub pinyin_choices_count: u32,
    /// 偏移 132：九宫格拼音选择记录步长。
    pub pinyin_choices_stride: u32,
}

/// 旧版 frame 头（v1，112 字节）：保留用于有界兼容解码。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxFrameV1 {
    pub size: u32,
    pub version: u32,
    pub generation: u64,
    pub session_id: u64,
    pub preedit_ptr: *const LxPreedit,
    pub preedit_count: u32,
    pub has_more: u32,
    pub candidates_ptr: *const LxCandidateV1,
    pub candidate_count: u32,
    pub window_start: u32,
    pub highlight: u32,
    pub truncated: u32,
    pub commit: LxBytes,
    pub persist_hint: u32,
    pub error_stage: u32,
    pub error_code: u32,
    pub error_flags: u32,
    pub error_detail: LxBytes,
}

/// 宿主创建配置。
///
/// 版本化读取（2026-10-21 修订，settings UI Task 6）：解码器先只读偏移 0 的 `size`，再按声明
/// `size` 分支：
/// - `size == 48`（v1）：`version` 必须等于 [`LX_ABI_VERSION`]，结构在偏移 48 结束，
///   `jianpin_enabled` 默认 1（旧宿主语义：简拼开），`max_candidates` 取引擎默认，
///   `fuzzy_mask` 取 0。
/// - `size == 56`（v2）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V2`]，读取偏移 48 的
///   `jianpin_enabled`；`max_candidates` 取引擎默认，`fuzzy_mask` 取 0。
/// - `size == 72`（v3）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V3`]，读取尾部
///   `max_candidates` / `fuzzy_mask` / `reserved0` / `reserved1`，`english_path` 取空。
/// - `size == 88`（v4）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V4`]，读取到
///   `english_path` 为止；`emoji_path` 取空，两个本地候选开关取 1（旧宿主语义：默认开）。
/// - `size == 112`（v5，当前）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION`]，读取全部字段；
///   两个开关只接受 0 / 1，传入的 0 原样生效。
///
/// 其余 `size`、或 `size` / `version` 组合不匹配返回 `INVALID_ARGUMENT`；解码只按声明 `size`
/// 读取，绝不读边界外内存。`dict_path` / `learn_dir` / `english_path` 为绝对路径、UTF-8、
/// 非 NUL 的 [`LxBytes`]；`learn_dir` 为空（`len == 0`）表示不启用 learner。`emoji_path` 为空、
/// 非法（空指针、非 UTF-8、含 NUL、非绝对路径）或资源不可用时只禁用 emoji，不影响中文与英文。
/// Track A 不含 Provider / AI 字段。
///
/// size = 112，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostConfig {
    /// 偏移 0：`sizeof(LxHostConfig)`（112）。
    pub size: u32,
    /// 偏移 4：[`LX_HOST_CONFIG_VERSION`]（v5）；v1/v2/v3/v4 为各自的版本号。
    pub version: u32,
    /// 偏移 8：词典绝对路径。
    pub dict_path: LxBytes,
    /// 偏移 24：学习目录绝对路径；空表示无 learner。
    pub learn_dir: LxBytes,
    /// 偏移 40：分页大小，默认 9，有效范围 1..=64。
    pub page_size: u32,
    /// 偏移 44：scheme，`0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、
    /// `4 = sogou`、`5 = abc`、`6 = jiajia`、`7 = ziguang`、`8 = ninekey`；其余值非法。
    pub scheme: u32,
    /// 偏移 48：简拼开关，`0 = 关`、`1 = 开`（v2 起）。v1 不读取该字段，按 1 处理。
    pub jianpin_enabled: u32,
    /// 偏移 52（v3）：候选总数上限，有效范围 1..=64；v1/v2 取引擎默认 64。
    pub max_candidates: u32,
    /// 偏移 56（v3）：模糊音位掩码，位序见 `LX_FUZZY_*`；未定义位必须为 0。
    pub fuzzy_mask: u32,
    /// 偏移 60（v3）：保留字段，必须为 0。
    pub reserved0: u32,
    /// 偏移 64（v3）：保留字段，必须为 0。
    pub reserved1: u32,
    /// 偏移 72（v4）：可选英语资源路径；空表示未启用英语层。
    pub english_path: LxBytes,
    /// 偏移 88（v5）：可选 emoji 资源路径；空或不可用只禁用 emoji 候选。
    pub emoji_path: LxBytes,
    /// 偏移 104（v5）：英文精确词与前缀补全候选开关，`0 = 关`、`1 = 开`；v1–v4 按 1 处理。
    pub english_candidates_enabled: u32,
    /// 偏移 108（v5）：emoji 候选开关，`0 = 关`、`1 = 开`；v1–v4 按 1 处理。
    pub emoji_candidates_enabled: u32,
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
/// size = 56，align = 8。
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
    /// 偏移 48：候选记录 ABI 版本；当前为 [`LX_CANDIDATE_ABI_VERSION`]。
    pub candidate_abi_version: u32,
    /// 偏移 52：候选记录步长；当前为 `sizeof(LxCandidate)`（32）。
    pub candidate_stride: u32,
}

/// 旧版 slice 结果（v1，48 字节）：保留用于有界兼容解码。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxSliceResultV1 {
    pub size: u32,
    pub version: u32,
    pub generation: u64,
    pub session_id: u64,
    pub total: u32,
    pub actual_start: u32,
    pub count: u32,
    pub has_more: u32,
    pub items: *const LxCandidateV1,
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

/// 运行时设置快照（`lx_host_settings` 的只读输出，settings UI Task 6，2026-10-21）。
///
/// 调用方必须先把 `size` 填成 `sizeof(LxHostSettings)`（48）、`version` 填成
/// [`LX_SETTINGS_VERSION`]；其余字段由实现覆盖。失败时不写入任何字段。
///
/// `runtime_mutable_mask` / `restart_required_mask` 是 [`LX_SETTING_*`] 位图：
/// 前者列出可经 setter 在运行中修改的设置，后者列出只能重建宿主才能修改的设置。
/// 布尔项一律 `0` / `1`。
///
/// size = 48，align = 4。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxHostSettings {
    /// 偏移 0：`sizeof(LxHostSettings)`。
    pub size: u32,
    /// 偏移 4：[`LX_SETTINGS_VERSION`]。
    pub version: u32,
    /// 偏移 8：当前输入方案编码（0..=8）。
    pub scheme: u32,
    /// 偏移 12：简拼开关，0 / 1。
    pub jianpin_enabled: u32,
    /// 偏移 16：每页候选数（1..=64）。
    pub page_size: u32,
    /// 偏移 20：候选总数上限（1..=64）。
    pub max_candidates: u32,
    /// 偏移 24：模糊音位掩码（见 `LX_FUZZY_*`）。
    pub fuzzy_mask: u32,
    /// 偏移 28：学习开关，0 / 1。
    pub learning_enabled: u32,
    /// 偏移 32：可运行时修改的设置位图。
    pub runtime_mutable_mask: u32,
    /// 偏移 36：只能重建宿主才能修改的设置位图。
    pub restart_required_mask: u32,
    /// 偏移 40：保留字段，恒为 0。
    pub reserved0: u32,
    /// 偏移 44：保留字段，恒为 0。
    pub reserved1: u32,
}

/// 学习统计快照（`lx_host_learning_statistics` 的只读输出，settings UI Task 6）。
///
/// 只读、无副作用、不落盘；调用方必须先把 `size` 填成 `sizeof(LxLearningStatistics)`
/// （48）、`version` 填成 [`LX_LEARNING_STATISTICS_VERSION`]。没有 learner 时除
/// `learning_enabled` 外的计数全为 0。计数按饱和转换，绝不回绕。
///
/// size = 48，align = 4。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxLearningStatistics {
    /// 偏移 0：`sizeof(LxLearningStatistics)`。
    pub size: u32,
    /// 偏移 4：[`LX_LEARNING_STATISTICS_VERSION`]。
    pub version: u32,
    /// 偏移 8：引擎学习开关，0 / 1。
    pub learning_enabled: u32,
    /// 偏移 12：磁盘上仍有「清理学习统计」标记，0 / 1。
    pub statistics_clear_pending: u32,
    /// 偏移 16：用户词条数。
    pub user_words: u32,
    /// 偏移 20：个人热度表条目数。
    pub counts: u32,
    /// 偏移 24：个人 n-gram 表条目数。
    pub ngrams: u32,
    /// 偏移 28：逻辑 tick。
    pub tick: u32,
    /// 偏移 32：加载 / 落盘累计丢弃条目数。
    pub dropped_entries: u32,
    /// 偏移 36：加载跳过的坏行数。
    pub skipped_lines: u32,
    /// 偏移 40：加载受阻的文件数（> 0 时本实例禁写）。
    pub blocked_files: u32,
    /// 偏移 44：已隔离的坏文件数。
    pub corrupt_files: u32,
}

/// 基础词库信息（`lx_host_dictionary_info` 的只读输出，settings UI Task 6）。
///
/// `dict_path` is the **borrowed active source path**: legacy mode returns the base
/// dictionary file path, and versioned distribution mode returns the selected base payload
/// file. It never returns the distribution root. It is valid until the next call on the same
/// handle; the host must copy it during that interval.
/// Callers must set `size` to `sizeof(LxDictionaryInfo)` (40) and `version` to
/// [`LX_DICTIONARY_INFO_VERSION`].
///
/// size = 40, align = 8.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxDictionaryInfo {
    /// 偏移 0：`sizeof(LxDictionaryInfo)`。
    pub size: u32,
    /// 偏移 4：[`LX_DICTIONARY_INFO_VERSION`]。
    pub version: u32,
    /// 偏移 8：词条总数。
    pub entry_count: u32,
    /// 偏移 12：不同拼音键数。
    pub key_count: u32,
    /// 偏移 16：词库是否带语言模型，0 / 1。
    pub has_language_model: u32,
    /// 偏移 20：当前宿主是否启用了 learner，0 / 1。
    pub has_learner: u32,
    /// 偏移 24：当前 active source path（legacy 模式为基础词库绝对路径，catalog 模式为
    /// catalog root；UTF-8，不含 NUL）。
    pub dict_path: LxBytes,
}

/// 输入方案信息（`lx_host_scheme_info` 的只读输出，settings UI Task 6）。
///
/// `protocol_key` 指向**静态**字节（生命周期与进程一致），不是借用，宿主可长期保存。
/// 调用方必须先把 `size` 填成 `sizeof(LxSchemeInfo)`（32）、`version` 填成
/// [`LX_SCHEME_INFO_VERSION`]。
///
/// size = 32，align = 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxSchemeInfo {
    /// 偏移 0：`sizeof(LxSchemeInfo)`。
    pub size: u32,
    /// 偏移 4：[`LX_SCHEME_INFO_VERSION`]。
    pub version: u32,
    /// 偏移 8：方案编码（与 `LxHostConfig.scheme` 同一冻结顺序，0..=8）。
    pub code: u32,
    /// 偏移 12：保留字段，恒为 0。
    pub reserved0: u32,
    /// 偏移 16：协议名（ASCII 小写，如 `quanpin` / `xiaohe`）。
    pub protocol_key: LxBytes,
}
