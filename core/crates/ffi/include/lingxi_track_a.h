/* lingxi_track_a.h — 由 cbindgen 生成，请勿手写。 */

/*
 * Lingxi Track A 唯一 C ABI 边界（Rust core/crates/ffi ←→ Swift apple/macos）。
 *
 * 所有权与调用约定：
 *  - `lx_host` 是 opaque handle；create/process/persist/maintain/destroy 必须由宿主
 *    同一串行执行上下文调用。公开 handle 没有内部状态锁，ABI 不承诺并发安全；
 *    panic containment 为 process-global panic hook swap 使用一段内部短临界区
 *    （Task 2e 防御性保护），调用契约仍要求同一 handle 串行。
 *  - ABI 只读宿主传入字节；返回的 frame 只在下一次同一 handle 调用前有效，
 *    跨调用保存必须复制字节。
 *  - 所有公开结构使用固定宽度整数与显式 size/version/flags；禁止 C bool/long。
 *
 * 布局数值来自 spec §14「冻结决议记录（2026-10-06，方案 A）」；不得自行发明数值。
 */

#ifndef LINGXI_TRACK_A_H
#define LINGXI_TRACK_A_H

/* 自动生成，请勿手改。运行 cbindgen 重新生成。 */

#include <stdint.h>
/*
 * Track A 常量（数值冻结，见 spec §14 (6)）：
 * 事件 tag `LX_EV_*`；preedit kind `LX_PREEDIT_KIND_*`；
 * candidate kind `LX_CAND_KIND_*`；candidate source `LX_CAND_SOURCE_*`；
 * error flags `LX_ERROR_FLAG_*`；stage `LX_STAGE_*`。
 */


/**
 * ABI 版本。每次调用严格校验 `version == LX_ABI_VERSION`（校验实现见后续任务）。
 *
 * 该常量服务 `LxEvent` / `LxFrame` / `LxSliceRequest` / `LxViewRequest` 等固定布局类型；
 * [`LxHostConfig`] 自 2026-10-18 起改用独立版本号 [`LX_HOST_CONFIG_VERSION`]，二者互不影响。
 */
#define LX_ABI_VERSION 1

/**
 * 宿主配置版本 2（56 字节，2026-10-18）：尾部新增 `jianpin_enabled`。
 *
 * 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
 */
#define LX_HOST_CONFIG_VERSION_V2 2

/**
 * 宿主配置版本 3（72 字节，2026-10-21）：尾部新增 `max_candidates` / `fuzzy_mask` / 保留字段。
 *
 * 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
 */
#define LX_HOST_CONFIG_VERSION_V3 3

/**
 * 宿主配置版本 4（88 字节，2026-10-24）：尾部新增可选 `english_path`。
 *
 * 仅用于**读取**旧宿主；新宿主必须写 [`LX_HOST_CONFIG_VERSION`]。
 */
#define LX_HOST_CONFIG_VERSION_V4 4

/**
 * 宿主配置版本（`LxHostConfig.version`），当前为 5（2026-10-29 emoji 资源与本地候选开关）。
 *
 * 与 [`LX_ABI_VERSION`] **独立**：`LxHostConfig` 是唯一带尾部可选字段的结构。
 * 版本化读取矩阵：
 * - v1（48 字节）继续用 `version == LX_ABI_VERSION`，`jianpin_enabled` 取旧语义 1；
 * - v2（56 字节）要求 `version == LX_HOST_CONFIG_VERSION_V2`；
 * - v3（72 字节）要求 `version == LX_HOST_CONFIG_VERSION_V3`，英语路径取 `None`；
 * - v4（88 字节）要求 `version == LX_HOST_CONFIG_VERSION_V4`，尾部新增可选
 *   `english_path`；emoji 路径取 `None`，两个本地候选开关取默认开；
 * - v5（112 字节，当前）要求 `version == LX_HOST_CONFIG_VERSION`，尾部新增可选
 *   `emoji_path` 与 `english_candidates_enabled` / `emoji_candidates_enabled`。
 *
 * 不得用它改写其它类型的版本语义。
 */
#define LX_HOST_CONFIG_VERSION 5

/**
 * 候选 ABI v1：旧 frame / slice 结果携带的候选记录布局。
 */
#define LX_CANDIDATE_ABI_VERSION_V1 1

/**
 * 候选 ABI v2：当前 frame / slice 结果携带的候选记录布局。
 */
#define LX_CANDIDATE_ABI_VERSION 2

/**
 * [`LxHostSettings`] 的版本。
 */
#define LX_SETTINGS_VERSION 1

/**
 * [`LxDictionaryInfo`] 的版本。
 */
#define LX_DICTIONARY_INFO_VERSION 1

/**
 * [`LxLearningStatistics`] 的版本。
 */
#define LX_LEARNING_STATISTICS_VERSION 1

/**
 * [`LxSchemeInfo`] 的版本。
 */
#define LX_SCHEME_INFO_VERSION 1

#define LX_STATISTICS_VERSION 1

#define LX_STATISTICS_SECTION_USAGE 1

#define LX_STATISTICS_SECTION_VOCABULARY 2

#define LX_MAX_CANDIDATES_LIMIT 64

/**
 * `page_size` 的有效上限（与 `LxHostConfig.page_size` 校验一致）。
 */
#define LX_PAGE_SIZE_LIMIT 64

/**
 * `z/zh`。
 */
#define LX_FUZZY_Z_ZH (1 << 0)

/**
 * `c/ch`。
 */
#define LX_FUZZY_C_CH (1 << 1)

/**
 * `s/sh`。
 */
#define LX_FUZZY_S_SH (1 << 2)

/**
 * `n/l`。
 */
#define LX_FUZZY_N_L (1 << 3)

/**
 * `f/h`。
 */
#define LX_FUZZY_F_H (1 << 4)

/**
 * `r/l`。
 */
#define LX_FUZZY_R_L (1 << 5)

/**
 * `an/ang`。
 */
#define LX_FUZZY_AN_ANG (1 << 6)

/**
 * `en/eng`。
 */
#define LX_FUZZY_EN_ENG (1 << 7)

/**
 * `in/ing`。
 */
#define LX_FUZZY_IN_ING (1 << 8)

/**
 * `ian/iang`。
 */
#define LX_FUZZY_IAN_IANG (1 << 9)

/**
 * `uan/uang`。
 */
#define LX_FUZZY_UAN_UANG (1 << 10)

/**
 * 全部 11 条规则；`fuzzy_mask & !LX_FUZZY_MASK_ALL != 0` 为非法。
 */
#define LX_FUZZY_MASK_ALL ((1 << 11) - 1)

/**
 * 输入方案：运行时可切换（`lx_host_set_scheme`）。
 */
#define LX_SETTING_SCHEME (1 << 0)

/**
 * 简拼开关：运行时可切换（`lx_host_set_jianpin`）。
 */
#define LX_SETTING_JIANPIN (1 << 1)

/**
 * 每页候选数：运行时可切换（`lx_host_set_page_size`）。
 */
#define LX_SETTING_PAGE_SIZE (1 << 2)

/**
 * 候选总数上限：运行时可切换（`lx_host_set_max_candidates`）。
 */
#define LX_SETTING_MAX_CANDIDATES (1 << 3)

/**
 * 模糊音掩码：运行时可切换（`lx_host_set_fuzzy_mask`）。
 */
#define LX_SETTING_FUZZY_MASK (1 << 4)

/**
 * 学习开关：运行时可切换（`lx_host_set_learning_enabled`）。
 */
#define LX_SETTING_LEARNING_ENABLED (1 << 5)

/**
 * 基础词库路径：只在 `lx_host_create` 生效，换库必须重建宿主（restart required）。
 */
#define LX_SETTING_DICT_PATH (1 << 6)

/**
 * 学习目录：只在 `lx_host_create` 生效，换目录必须重建宿主（restart required）。
 */
#define LX_SETTING_LEARN_DIR (1 << 7)

/**
 * 可在运行中通过 setter 修改的设置全集。
 */
#define LX_SETTINGS_RUNTIME_MUTABLE (((((LX_SETTING_SCHEME | LX_SETTING_JIANPIN) | LX_SETTING_PAGE_SIZE) | LX_SETTING_MAX_CANDIDATES) | LX_SETTING_FUZZY_MASK) | LX_SETTING_LEARNING_ENABLED)

/**
 * 只能重建宿主才能修改的设置全集。
 */
#define LX_SETTINGS_RESTART_REQUIRED (LX_SETTING_DICT_PATH | LX_SETTING_LEARN_DIR)

/**
 * 空事件 / 占位。
 */
#define LX_EV_NONE 0

/**
 * 字符输入；`arg0` 承载字符码点，`arg1` 未用。
 */
#define LX_EV_CHAR 1

/**
 * 退格。
 */
#define LX_EV_BACKSPACE 2

/**
 * 空格（选中第 0 位候选，保持引擎既有绝对下标语义）。
 */
#define LX_EV_SPACE 3

/**
 * 回车。
 */
#define LX_EV_ENTER 4

/**
 * 选择候选；`arg0` 承载**绝对**候选下标。
 */
#define LX_EV_SELECT 5

/**
 * 移动高亮；`arg1` 承载**有符号**增量（在 FFI 层处理，不进入 `Engine::KeyEvent`）。
 */
#define LX_EV_MOVE_SELECTION 6

/**
 * 翻页；`arg1` 承载**有符号**增量（在 FFI 层处理，不进入 `Engine::KeyEvent`）。
 */
#define LX_EV_MOVE_PAGE 7

/**
 * 取消未完成组合，保留 `last_commit` 记忆。
 */
#define LX_EV_ESCAPE 8

/**
 * 复位：清合成并清 `last_commit`（在 FFI 层路由到 `engine.reset()`）。
 */
#define LX_EV_RESET 9

#define LX_EV_DIGIT 10

#define LX_EV_SELECT_PINYIN 11

/**
 * 已上屏。
 */
#define LX_PREEDIT_KIND_COMMITTED 0

/**
 * 待定（正在组字）。
 */
#define LX_PREEDIT_KIND_PENDING 1

/**
 * 原始输入（degraded mode）。
 */
#define LX_PREEDIT_KIND_RAW 2

/**
 * 整句候选。
 */
#define LX_CAND_KIND_SENTENCE 0

/**
 * 词候选。
 */
#define LX_CAND_KIND_WORD 1

/**
 * 单字候选。
 */
#define LX_CAND_KIND_CHAR 2

/**
 * 原始输入候选。
 */
#define LX_CAND_KIND_RAW 3

/**
 * 补全（前缀续写）候选。
 */
#define LX_CAND_KIND_COMPLETION 4

/**
 * 本地 emoji 注释候选（Rust 生成、`LX_CAND_SOURCE_OWNED`、无英文 flag、无 AI 星标）。
 */
#define LX_CAND_KIND_EMOJI 5

/**
 * Engine-owned confirmed local expression; opaque token remains inside Rust.
 */
#define LX_CAND_KIND_PERSONAL_EXPRESSION 6

/**
 * Engine-owned utility suggestion; selection emits an external CommitPlan.
 */
#define LX_CAND_KIND_UTILITY 7

/**
 * Native Wubi 86 shape-code hit, never a phonetic identity.
 */
#define LX_CAND_KIND_WUBI86 8

/**
 * Native Wubi 86 input scheme.
 */
#define LX_SCHEME_WUBI86 9

/**
 * 候选来源（`lx_candidate.source`）。
 *
 * 候选身份由 `flags` 承载，`source` 仍然是所有权 / 生命周期分类。
 * 来自 mmap 静态词库，宿主不得释放。
 */
#define LX_CAND_SOURCE_STATIC 0

/**
 * Rust 生成或复制的文本，宿主不得释放。
 */
#define LX_CAND_SOURCE_OWNED 1

/**
 * 候选 flags（`lx_candidate.flags`）的唯一定义位。
 *
 * v1 布局把末位记为 `_pad == 0`；v2 布局由所属 frame / slice 结果的候选 ABI 标记显式
 * 选定，旧记录绝不会被当成 flags 解码。
 * 英语 exact 候选；其余候选必须保持为 0。
 */
#define LX_CAND_FLAG_ENGLISH (1 << 0)

/**
 * 当前候选 flags 的全集；未知位必须被宿主拒绝。
 */
#define LX_CAND_FLAGS_ALL LX_CAND_FLAG_ENGLISH

/**
 * bit0：错误可恢复（宿主可继续使用上一有效 frame）。
 */
#define LX_ERROR_FLAG_RECOVERABLE (1 << 0)

/**
 * bit1：错误对用户可见。
 */
#define LX_ERROR_FLAG_USER_VISIBLE (1 << 1)

/**
 * 无 stage。
 */
#define LX_STAGE_NONE 0

/**
 * ABI 校验阶段。
 */
#define LX_STAGE_ABI 1

/**
 * 配置解析阶段。
 */
#define LX_STAGE_CONFIG 2

/**
 * 词典加载阶段。
 */
#define LX_STAGE_DICT 3

/**
 * 学习数据阶段。
 */
#define LX_STAGE_LEARN 4

/**
 * 事件处理阶段。
 */
#define LX_STAGE_EVENT 5

/**
 * 帧构造阶段。
 */
#define LX_STAGE_FRAME 6

/**
 * 落盘阶段。
 */
#define LX_STAGE_PERSIST 7

/**
 * 维护阶段。
 */
#define LX_STAGE_MAINTAIN 8

/**
 * Repeatable distribution sidecar role for opting out of an official extension.
 * The resource ID and path must match the active manifest; no payload is opened for this role.
 */
#define LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION 7

#define CONTRACT_MAGIC 827480140

#define L3_CONFIG_EVENT 72

#define L3_TIMER_EVENT 73

#define L3_DELIVERY_EVENT 74

#define L3_OBSERVE_EVENT 70

#define L3_INVALIDATE_EVENT 71

/**
 * FFI L2 wire schema. Distinct from TrackBC (`SCHEMA=1`) and V2 (`V2_SCHEMA=2`).
 */
#define L2_SCHEMA 4

/**
 * L2 effect kind — emitted by `SchedulerEffect::L2Request`.
 */
#define L2_REQUEST_KIND 27

/**
 * L2 dispatch event kind — accepted by `process_impl` to drive `AiRuntime::dispatch_l2`.
 */
#define L2_DISPATCH_KIND 27

/**
 * L2 result kind — accepted by `deliver_impl` to drive `AiRuntime::deliver_l2`.
 */
#define L2_RESULT_KIND 5

/**
 * Privacy discriminator. Matches `ai::L2Privacy` (Local=0, Cloud=1).
 */
#define PRIVACY_LOCAL 0

#define PRIVACY_CLOUD 1

/**
 * Hard cap on L2 wire bytes. Doubles the in-memory 8 KiB budget to absorb length prefixes.
 */
#define L2_OWNED_WIRE_BYTES (16 * 1024)

/**
 * Hard cap on `u32(len)` field for any single string/array inside the L2 envelope.
 */
#define L2_LEN_FIELD_CAP L2_OWNED_WIRE_BYTES

/**
 * Section tag for the appended structured sentence candidate.
 */
#define L2_SENTENCE_SECTION 2

/**
 * Section tag for the appended structured decision. Frozen: it is the only
 * section the reader accepts in the trailing position today; a different value
 * is a wire error (never silently ignored).
 */
#define L2_DECISION_SECTION 1

#define L2_OVERLAY_KIND 28

#define L2_WAKE_KIND 29

#define L2_TIMER_KIND 28

#define L2_TIMER_BYTES 24

/**
 * Dedicated local score result kind. Legacy L2 results remain kind 5.
 */
#define LOCAL_CONTEXT_SCORE_RESULT_KIND 6

/**
 * Maximum bytes for any local score envelope.
 */
#define LOCAL_CONTEXT_SCORE_WIRE_BYTES (16 * 1024)

/**
 * Maximum number of source-bound scores in one local preview.
 */
#define LOCAL_CONTEXT_SCORE_MAX_ITEMS 12

/**
 * Each score is a fixed digest plus two IEEE754 little-endian f32 values.
 */
#define LOCAL_CONTEXT_SCORE_ITEM_BYTES 40

#define LX_AUXILIARY_VERSION 1

#define LX_AUXILIARY_ENABLED 1

#define LX_AUXILIARY_AVAILABLE 2

#define LX_AUXILIARY_ACTIVE 4

#define LX_AUXILIARY_ANNOTATIONS 8

#define LX_AUXILIARY_KEEP_EMPTY 16

#define LX_AUXILIARY_RULE_NONE 0

#define LX_AUXILIARY_RULE_FIRST_LAST 1

#define LX_AUXILIARY_RULE_STROKE 2

#define LX_RESOURCE_KIND_LX 1

#define LX_RESOURCE_KIND_ENGLISH 2

#define LX_RESOURCE_KIND_EMOJI 3

#define LX_RESOURCE_KIND_EMOJI_SEARCH 4

#define LX_RESOURCE_KIND_LEVELS 5

#define LX_RESOURCE_KIND_WUBI86 6

#define LX_SELECTION_INTENT_PASSIVE 0

#define LX_SELECTION_INTENT_EXPLICIT 1

#define LX_UTILITIES_VERSION 1

/**
 * `lx_host_create` / 各入口的统一返回码。
 *
 * 非 `OK` 时返回上一有效 frame；宿主**只消费 `OK`**（spec §14 (6)）。
 */
enum LxStatus
#if defined(__cplusplus) || __STDC_VERSION__ >= 202311L
  : uint32_t
#endif // defined(__cplusplus) || __STDC_VERSION__ >= 202311L
 {
    /**
     * 成功。
     */
    Ok = 0,
    /**
     * 参数非法（size / version / flags / 指针组合不匹配）。
     */
    InvalidArgument = 1,
    /**
     * 非法 UTF-8。
     */
    InvalidUtf8 = 2,
    /**
     * 非法事件（未知 kind 等）。
     */
    InvalidEvent = 3,
    /**
     * 结果过期。
     */
    StaleResult = 4,
    /**
     * 未找到。
     */
    NotFound = 5,
    /**
     * 背压。
     */
    Backpressure = 6,
    /**
     * 事务被拒绝。
     */
    TransactionRejected = 7,
    /**
     * 内部错误（含 panic containment）。
     */
    Internal = 8,
    /**
     * Unsupported by this FFI boundary.
     */
    Unsupported = 9,
};
#ifndef __cplusplus
#if __STDC_VERSION__ >= 202311L
typedef enum LxStatus LxStatus;
#else
typedef uint32_t LxStatus;
#endif // __STDC_VERSION__ >= 202311L
#endif // __cplusplus

/**
 * 不透明宿主句柄。C 侧只持有其指针，看不到内部布局；由 [`lx_host_create`] 分配、
 * [`lx_host_destroy`] 释放。内部实际类型是私有的 `LxHostInner`。
 */
typedef struct lx_host lx_host;

/**
 * 不拥有内存、只在调用期间有效的字节切片。
 *
 * `ptr == NULL && len == 0` 表示空字节；`len > 0` 时 `ptr` 必须非空且内容为
 * 有效 UTF-8（除非字段明确声明为不透明 bytes）。`_pad` 仅用于显式对齐，值恒为 0。
 *
 * size = 16，align = 8。
 */
typedef struct LxBytes {
    /**
     * 偏移 0：字节起始指针（只读，借用，不转移所有权）。
     */
    const uint8_t *ptr;
    /**
     * 偏移 8：字节长度。
     */
    uint32_t len;
    /**
     * 偏移 12：显式填充，恒为 0。
     */
    uint32_t _pad;
} LxBytes;

/**
 * 帧内的 preedit 项。
 *
 * size = 24，align = 8。
 */
typedef struct LxPreedit {
    /**
     * 偏移 0：文本。
     */
    struct LxBytes text;
    /**
     * 偏移 16：`LX_PREEDIT_KIND_*`。
     */
    uint32_t kind;
    /**
     * 偏移 20：显式填充，恒为 0。
     */
    uint32_t _pad;
} LxPreedit;

/**
 * 当前候选记录（v2，32 字节）。
 *
 * `flags` 是新布局对旧 `_pad` 的正式替换，**只有**当所属结果声明
 * [`LX_CANDIDATE_ABI_VERSION`] 时才有意义；旧结果末位一律按 0 处理。
 */
typedef struct LxCandidate {
    /**
     * 偏移 0：候选文本。
     */
    struct LxBytes text;
    /**
     * 偏移 16：该候选覆盖的剩余键数。
     */
    uint32_t key_span;
    /**
     * 偏移 20：`LX_CAND_KIND_*`。
     */
    uint32_t kind;
    /**
     * 偏移 24：`LX_CAND_SOURCE_*`（无 `User`）。
     */
    uint32_t source;
    /**
     * 偏移 28：`LX_CAND_FLAG_*` 位域；未定义位必须为 0。
     */
    uint32_t flags;
} LxCandidate;

typedef struct LxPinyinChoice {
    struct LxBytes text;
    uint32_t key_span;
    uint32_t _pad;
} LxPinyinChoice;

/**
 * 调用期间有效的语义快照。
 *
 * `size` 必须等于 `sizeof(LxFrame)`；`version` 必须等于 [`LX_ABI_VERSION`]。
 * 返回的 `lx_frame` 只在下一次同一 handle 调用前有效；宿主跨调用保存必须复制字节。
 *
 * size = 136，align = 8。
 */
typedef struct LxFrame {
    /**
     * 偏移 0：`sizeof(LxFrame)`。
     */
    uint32_t size;
    /**
     * 偏移 4：`LX_ABI_VERSION`。
     */
    uint32_t version;
    /**
     * 偏移 8：结果 generation。
     */
    uint64_t generation;
    /**
     * 偏移 16：宿主生成的 session id。
     */
    uint64_t session_id;
    /**
     * 偏移 24：preedit 数组指针。
     */
    const struct LxPreedit *preedit_ptr;
    /**
     * 偏移 32：preedit 数量。
     */
    uint32_t preedit_count;
    /**
     * 偏移 36：候选是否还有更多（分页）。
     */
    uint32_t has_more;
    /**
     * 偏移 40：候选数组指针。
     */
    const struct LxCandidate *candidates_ptr;
    /**
     * 偏移 48：候选数量。
     */
    uint32_t candidate_count;
    /**
     * 偏移 52：窗口起点（FFI 持有的展示层状态）。
     */
    uint32_t window_start;
    /**
     * 偏移 56：当前高亮下标（FFI 持有的展示层状态）。
     */
    uint32_t highlight;
    /**
     * 偏移 60：候选是否被截断。
     */
    uint32_t truncated;
    /**
     * 偏移 64：最终上屏字节。
     */
    struct LxBytes commit;
    /**
     * 偏移 80：落盘提示。
     */
    uint32_t persist_hint;
    /**
     * 偏移 84：`LX_STAGE_*`。
     */
    uint32_t error_stage;
    /**
     * 偏移 88：`LxStatus` 值。
     */
    uint32_t error_code;
    /**
     * 偏移 92：`LX_ERROR_FLAG_*` 位域。
     */
    uint32_t error_flags;
    /**
     * 偏移 96：非敏感错误明细。
     */
    struct LxBytes error_detail;
    /**
     * 偏移 112：候选记录 ABI 版本；当前为 [`LX_CANDIDATE_ABI_VERSION`]。
     */
    uint32_t candidate_abi_version;
    uint32_t candidate_stride;
    /**
     * 偏移 120：九宫格拼音选择数组指针。
     */
    const struct LxPinyinChoice *pinyin_choices_ptr;
    /**
     * 偏移 128：九宫格拼音选择数量。
     */
    uint32_t pinyin_choices_count;
    /**
     * 偏移 132：九宫格拼音选择记录步长。
     */
    uint32_t pinyin_choices_stride;
} LxFrame;

/**
 * 宿主创建配置。
 *
 * 版本化读取（2026-10-21 修订，settings UI Task 6）：解码器先只读偏移 0 的 `size`，再按声明
 * `size` 分支：
 * - `size == 48`（v1）：`version` 必须等于 [`LX_ABI_VERSION`]，结构在偏移 48 结束，
 *   `jianpin_enabled` 默认 1（旧宿主语义：简拼开），`max_candidates` 取引擎默认，
 *   `fuzzy_mask` 取 0。
 * - `size == 56`（v2）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V2`]，读取偏移 48 的
 *   `jianpin_enabled`；`max_candidates` 取引擎默认，`fuzzy_mask` 取 0。
 * - `size == 72`（v3）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V3`]，读取尾部
 *   `max_candidates` / `fuzzy_mask` / `reserved0` / `reserved1`，`english_path` 取空。
 * - `size == 88`（v4）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION_V4`]，读取到
 *   `english_path` 为止；`emoji_path` 取空，两个本地候选开关取 1（旧宿主语义：默认开）。
 * - `size == 112`（v5，当前）：`version` 必须等于 [`LX_HOST_CONFIG_VERSION`]，读取全部字段；
 *   两个开关只接受 0 / 1，传入的 0 原样生效。
 *
 * 其余 `size`、或 `size` / `version` 组合不匹配返回 `INVALID_ARGUMENT`；解码只按声明 `size`
 * 读取，绝不读边界外内存。`dict_path` / `learn_dir` / `english_path` 为绝对路径、UTF-8、
 * 非 NUL 的 [`LxBytes`]；`learn_dir` 为空（`len == 0`）表示不启用 learner。`emoji_path` 为空、
 * 非法（空指针、非 UTF-8、含 NUL、非绝对路径）或资源不可用时只禁用 emoji，不影响中文与英文。
 * Track A 不含 Provider / AI 字段。
 *
 * size = 112，align = 8。
 */
typedef struct LxHostConfig {
    /**
     * 偏移 0：`sizeof(LxHostConfig)`（112）。
     */
    uint32_t size;
    /**
     * 偏移 4：[`LX_HOST_CONFIG_VERSION`]（v5）；v1/v2/v3/v4 为各自的版本号。
     */
    uint32_t version;
    /**
     * 偏移 8：词典绝对路径。
     */
    struct LxBytes dict_path;
    /**
     * 偏移 24：学习目录绝对路径；空表示无 learner。
     */
    struct LxBytes learn_dir;
    /**
     * 偏移 40：分页大小，默认 9，有效范围 1..=64。
     */
    uint32_t page_size;
    /**
     * 偏移 44：scheme，`0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、
     * `4 = sogou`、`5 = abc`、`6 = jiajia`、`7 = ziguang`、`8 = ninekey`；其余值非法。
     */
    uint32_t scheme;
    /**
     * 偏移 48：简拼开关，`0 = 关`、`1 = 开`（v2 起）。v1 不读取该字段，按 1 处理。
     */
    uint32_t jianpin_enabled;
    /**
     * 偏移 52（v3）：候选总数上限，有效范围 1..=64；v1/v2 取引擎默认 64。
     */
    uint32_t max_candidates;
    /**
     * 偏移 56（v3）：模糊音位掩码，位序见 `LX_FUZZY_*`；未定义位必须为 0。
     */
    uint32_t fuzzy_mask;
    /**
     * 偏移 60（v3）：保留字段，必须为 0。
     */
    uint32_t reserved0;
    /**
     * 偏移 64（v3）：保留字段，必须为 0。
     */
    uint32_t reserved1;
    /**
     * 偏移 72（v4）：可选英语资源路径；空表示未启用英语层。
     */
    struct LxBytes english_path;
    /**
     * 偏移 88（v5）：可选 emoji 资源路径；空或不可用只禁用 emoji 候选。
     */
    struct LxBytes emoji_path;
    /**
     * 偏移 104（v5）：英文精确词与前缀补全候选开关，`0 = 关`、`1 = 开`；v1–v4 按 1 处理。
     */
    uint32_t english_candidates_enabled;
    /**
     * 偏移 108（v5）：emoji 候选开关，`0 = 关`、`1 = 开`；v1–v4 按 1 处理。
     */
    uint32_t emoji_candidates_enabled;
} LxHostConfig;

typedef struct LxHostByteArrayV1 {
    const struct LxBytes *ptr;
    uint32_t count;
    uint32_t _pad;
} LxHostByteArrayV1;

typedef struct LxHostVerificationReceiptV1 {
    struct LxBytes resource_id;
    struct LxBytes release_id;
    struct LxBytes relative_path;
    struct LxBytes sha256;
    uint64_t byte_length;
    uint64_t modified_seconds;
    uint32_t modified_nanoseconds;
    uint32_t _pad;
} LxHostVerificationReceiptV1;

typedef struct LxHostImportedResourceV1 {
    struct LxBytes id;
    struct LxBytes path;
    uint32_t kind;
    uint32_t _pad;
    uint64_t byte_length;
    uint32_t entry_count;
    uint32_t _pad2;
    struct LxHostVerificationReceiptV1 receipt;
} LxHostImportedResourceV1;

/**
 * Explicitly selected sidecar: 2 (English), 3 (Emoji), or 6 (Wubi 86), at most one of each.
 * Role 6 must match the Wubi resource ID and path in the active manifest and its verified
 * receipt. An active manifest declaring Wubi requires this role. Invalid or duplicate files
 * and platform-owned roles (e.g. levels and auxiliary) return `LxStatus::InvalidArgument`.
 */
typedef struct LxHostSidecarV1 {
    struct LxBytes resource_id;
    struct LxBytes path;
    uint32_t role;
    uint32_t _pad;
} LxHostSidecarV1;

/**
 * Borrowed distribution metadata. All pointed-to data is consumed during the call only.
 */
typedef struct LxHostDistributionV1 {
    uint32_t size;
    uint32_t version;
    struct LxBytes distribution_root;
    struct LxBytes manifest_bytes;
    struct LxBytes active_release_id;
    struct LxBytes previous_release_id;
    struct LxHostByteArrayV1 imported_selection_ids;
    const struct LxHostImportedResourceV1 *imported;
    uint32_t imported_count;
    uint32_t imported_pad;
    const struct LxHostVerificationReceiptV1 *receipts;
    uint32_t receipts_count;
    uint32_t receipts_pad;
    const struct LxHostSidecarV1 *sidecars;
    uint32_t sidecars_count;
    uint32_t sidecars_pad;
} LxHostDistributionV1;

/**
 *
 * `size` 必须等于 `sizeof(LxEvent)`；`version` 必须等于 [`LX_ABI_VERSION`]；
 * `flags` Track A 未用，必须为 0。三项校验不匹配返回 `INVALID_ARGUMENT`；
 * 未知 `kind`、或 kind 相关 payload 非法返回 `INVALID_EVENT`。校验实现见后续任务。
 *
 * `arg0` / `arg1` 按 `kind` 解释；Track A **未使用的字段必须为 0**，非零 reserved
 * payload 返回 `INVALID_EVENT`：
 * - `CHAR`：`arg0` 为可打印 ASCII 码点（`0x20..=0x7e`），`arg1 == 0`。
 * - `BACKSPACE` / `SPACE` / `ENTER` / `ESCAPE` / `RESET`：`arg0 == 0 && arg1 == 0`。
 * - `SELECT`：`arg0` 为绝对候选下标（`<= u32::MAX`），`arg1 == 0`。
 * - `MOVE_SELECTION` / `MOVE_PAGE`：`arg1` 为有符号增量（二补码，`i16` 范围），`arg0 == 0`。
 *
 * size = 40，align = 8。
 */
typedef struct LxEvent {
    /**
     * 偏移 0：`sizeof(LxEvent)`。
     */
    uint32_t size;
    /**
     * 偏移 4：`LX_ABI_VERSION`。
     */
    uint32_t version;
    /**
     * 偏移 8：`LX_EV_*` tag。
     */
    uint32_t kind;
    /**
     * 偏移 12：标志位，Track A 必须为 0。
     */
    uint32_t flags;
    /**
     * 偏移 16：宿主注入的单调时间。
     */
    uint64_t now_ms;
    /**
     * 偏移 24：kind 相关（`CHAR`：字符；`SELECT`：绝对下标）。
     */
    uint64_t arg0;
    /**
     * 偏移 32：kind 相关（`MOVE_SELECTION` / `MOVE_PAGE`：有符号增量）。
     */
    uint64_t arg1;
} LxEvent;

/**
 * 候选切片查询请求（`lx_host_query_slice` 的只读输入）。
 *
 * `size` 必须等于 `sizeof(LxSliceRequest)`；`version` 必须等于 [`LX_ABI_VERSION`]；
 * `flags` / `reserved0` 必须为 0；`limit` 有效范围 `1..=45`。请求按 **exact start**
 * 解释：`0 <= start <= total`，`start == total` 返回空尾，不回拉、不对齐。
 *
 * size = 32，align = 8。
 */
typedef struct LxSliceRequest {
    /**
     * 偏移 0：`sizeof(LxSliceRequest)`。
     */
    uint32_t size;
    /**
     * 偏移 4：`LX_ABI_VERSION`。
     */
    uint32_t version;
    /**
     * 偏移 8：宿主持有的当前 generation；不匹配返回 `STALE_RESULT`。
     */
    uint64_t expected_generation;
    /**
     * 偏移 16：绝对起始下标（exact）。
     */
    uint32_t start;
    /**
     * 偏移 20：最多返回项数，`1..=45`。
     */
    uint32_t limit;
    /**
     * 偏移 24：保留标志，必须为 0。
     */
    uint32_t flags;
    /**
     * 偏移 28：保留字段，必须为 0。
     */
    uint32_t reserved0;
} LxSliceRequest;

/**
 * 候选切片结果（Rust 独立 slice store 持有）。
 *
 * `size` 恒为 `sizeof(LxSliceResult)`、`version` 恒为 [`LX_ABI_VERSION`]；`has_more` 只取
 * 0 / 1；`count == 0` 时 `items == NULL`。结果、`items` 与全部文本均为借用，只在
 * **下一次任意同一 handle 调用开始前**有效（含失败调用）；宿主必须在此前复制。
 *
 * size = 56，align = 8。
 */
typedef struct LxSliceResult {
    /**
     * 偏移 0：`sizeof(LxSliceResult)`。
     */
    uint32_t size;
    /**
     * 偏移 4：`LX_ABI_VERSION`。
     */
    uint32_t version;
    /**
     * 偏移 8：结果所属 generation。
     */
    uint64_t generation;
    /**
     * 偏移 16：宿主 session id（Track A 恒为 0）。
     */
    uint64_t session_id;
    /**
     * 偏移 24：完整候选表总数。
     */
    uint32_t total;
    /**
     * 偏移 28：实际起点，恒等于请求 `start`。
     */
    uint32_t actual_start;
    /**
     * 偏移 32：返回项数，`min(limit, total - start)`。
     */
    uint32_t count;
    /**
     * 偏移 36：`start + count < total` 时为 1，否则为 0。
     */
    uint32_t has_more;
    /**
     * 偏移 40：候选数组指针；`count == 0` 时为 NULL。
     */
    const struct LxCandidate *items;
    /**
     * 偏移 48：候选记录 ABI 版本；当前为 [`LX_CANDIDATE_ABI_VERSION`]。
     */
    uint32_t candidate_abi_version;
    /**
     * 偏移 52：候选记录步长；当前为 `sizeof(LxCandidate)`（32）。
     */
    uint32_t candidate_stride;
} LxSliceResult;

/**
 * 精确视窗请求（`lx_host_set_view` 的只读输入）。
 *
 * `size` 必须等于 `sizeof(LxViewRequest)`；`version` 必须等于 [`LX_ABI_VERSION`]；
 * `flags` / `reserved0` 必须为 0。`total > 0` 时要求 `start < total` 且
 * `highlight ∈ [start, min(start + 45, total))`；`total == 0` 仅接受 `0 / 0`。
 * 非法目标拒绝，不 clamp。
 *
 * size = 32，align = 8。
 */
typedef struct LxViewRequest {
    /**
     * 偏移 0：`sizeof(LxViewRequest)`。
     */
    uint32_t size;
    /**
     * 偏移 4：`LX_ABI_VERSION`。
     */
    uint32_t version;
    /**
     * 偏移 8：宿主持有的当前 generation；不匹配返回 `STALE_RESULT`。
     */
    uint64_t expected_generation;
    /**
     * 偏移 16：可见窗口绝对起点（exact）。
     */
    uint32_t start;
    /**
     * 偏移 20：绝对高亮下标。
     */
    uint32_t highlight;
    /**
     * 偏移 24：保留标志，必须为 0。
     */
    uint32_t flags;
    /**
     * 偏移 28：保留字段，必须为 0。
     */
    uint32_t reserved0;
} LxViewRequest;

/**
 * 运行时设置快照（`lx_host_settings` 的只读输出，settings UI Task 6，2026-10-21）。
 *
 * 调用方必须先把 `size` 填成 `sizeof(LxHostSettings)`（48）、`version` 填成
 * [`LX_SETTINGS_VERSION`]；其余字段由实现覆盖。失败时不写入任何字段。
 *
 * `runtime_mutable_mask` / `restart_required_mask` 是 [`LX_SETTING_*`] 位图：
 * 前者列出可经 setter 在运行中修改的设置，后者列出只能重建宿主才能修改的设置。
 * 布尔项一律 `0` / `1`。
 *
 * size = 48，align = 4。
 */
typedef struct LxHostSettings {
    /**
     * 偏移 0：`sizeof(LxHostSettings)`。
     */
    uint32_t size;
    /**
     * 偏移 4：[`LX_SETTINGS_VERSION`]。
     */
    uint32_t version;
    /**
     * 偏移 8：当前输入方案编码（0..=8）。
     */
    uint32_t scheme;
    /**
     * 偏移 12：简拼开关，0 / 1。
     */
    uint32_t jianpin_enabled;
    /**
     * 偏移 16：每页候选数（1..=64）。
     */
    uint32_t page_size;
    /**
     * 偏移 20：候选总数上限（1..=64）。
     */
    uint32_t max_candidates;
    /**
     * 偏移 24：模糊音位掩码（见 `LX_FUZZY_*`）。
     */
    uint32_t fuzzy_mask;
    /**
     * 偏移 28：学习开关，0 / 1。
     */
    uint32_t learning_enabled;
    /**
     * 偏移 32：可运行时修改的设置位图。
     */
    uint32_t runtime_mutable_mask;
    /**
     * 偏移 36：只能重建宿主才能修改的设置位图。
     */
    uint32_t restart_required_mask;
    /**
     * 偏移 40：保留字段，恒为 0。
     */
    uint32_t reserved0;
    /**
     * 偏移 44：保留字段，恒为 0。
     */
    uint32_t reserved1;
} LxHostSettings;

/**
 * 学习统计快照（`lx_host_learning_statistics` 的只读输出，settings UI Task 6）。
 *
 * 只读、无副作用、不落盘；调用方必须先把 `size` 填成 `sizeof(LxLearningStatistics)`
 * （48）、`version` 填成 [`LX_LEARNING_STATISTICS_VERSION`]。没有 learner 时除
 * `learning_enabled` 外的计数全为 0。计数按饱和转换，绝不回绕。
 *
 * size = 48，align = 4。
 */
typedef struct LxLearningStatistics {
    /**
     * 偏移 0：`sizeof(LxLearningStatistics)`。
     */
    uint32_t size;
    /**
     * 偏移 4：[`LX_LEARNING_STATISTICS_VERSION`]。
     */
    uint32_t version;
    /**
     * 偏移 8：引擎学习开关，0 / 1。
     */
    uint32_t learning_enabled;
    /**
     * 偏移 12：磁盘上仍有「清理学习统计」标记，0 / 1。
     */
    uint32_t statistics_clear_pending;
    /**
     * 偏移 16：用户词条数。
     */
    uint32_t user_words;
    /**
     * 偏移 20：个人热度表条目数。
     */
    uint32_t counts;
    /**
     * 偏移 24：个人 n-gram 表条目数。
     */
    uint32_t ngrams;
    /**
     * 偏移 28：逻辑 tick。
     */
    uint32_t tick;
    /**
     * 偏移 32：加载 / 落盘累计丢弃条目数。
     */
    uint32_t dropped_entries;
    /**
     * 偏移 36：加载跳过的坏行数。
     */
    uint32_t skipped_lines;
    /**
     * 偏移 40：加载受阻的文件数（> 0 时本实例禁写）。
     */
    uint32_t blocked_files;
    /**
     * 偏移 44：已隔离的坏文件数。
     */
    uint32_t corrupt_files;
} LxLearningStatistics;

/**
 * 基础词库信息（`lx_host_dictionary_info` 的只读输出，settings UI Task 6）。
 *
 * `dict_path` is the **borrowed active source path**: legacy mode returns the base
 * dictionary file path, and versioned distribution mode returns the selected base payload
 * file. It never returns the distribution root. It is valid until the next call on the same
 * handle; the host must copy it during that interval.
 * Callers must set `size` to `sizeof(LxDictionaryInfo)` (40) and `version` to
 * [`LX_DICTIONARY_INFO_VERSION`].
 *
 * size = 40, align = 8.
 */
typedef struct LxDictionaryInfo {
    /**
     * 偏移 0：`sizeof(LxDictionaryInfo)`。
     */
    uint32_t size;
    /**
     * 偏移 4：[`LX_DICTIONARY_INFO_VERSION`]。
     */
    uint32_t version;
    /**
     * 偏移 8：词条总数。
     */
    uint32_t entry_count;
    /**
     * 偏移 12：不同拼音键数。
     */
    uint32_t key_count;
    /**
     * 偏移 16：词库是否带语言模型，0 / 1。
     */
    uint32_t has_language_model;
    /**
     * 偏移 20：当前宿主是否启用了 learner，0 / 1。
     */
    uint32_t has_learner;
    /**
     * 偏移 24：当前 active source path（legacy 模式为基础词库绝对路径，catalog 模式为
     * catalog root；UTF-8，不含 NUL）。
     */
    struct LxBytes dict_path;
} LxDictionaryInfo;

/**
 * 输入方案信息（`lx_host_scheme_info` 的只读输出，settings UI Task 6）。
 *
 * `protocol_key` 指向**静态**字节（生命周期与进程一致），不是借用，宿主可长期保存。
 * 调用方必须先把 `size` 填成 `sizeof(LxSchemeInfo)`（32）、`version` 填成
 * [`LX_SCHEME_INFO_VERSION`]。
 *
 * size = 32，align = 8。
 */
typedef struct LxSchemeInfo {
    /**
     * 偏移 0：`sizeof(LxSchemeInfo)`。
     */
    uint32_t size;
    /**
     * 偏移 4：[`LX_SCHEME_INFO_VERSION`]。
     */
    uint32_t version;
    /**
     * 偏移 8：方案编码（与 `LxHostConfig.scheme` 同一冻结顺序，0..=8）。
     */
    uint32_t code;
    /**
     * 偏移 12：保留字段，恒为 0。
     */
    uint32_t reserved0;
    /**
     * 偏移 16：协议名（ASCII 小写，如 `quanpin` / `xiaohe`）。
     */
    struct LxBytes protocol_key;
} LxSchemeInfo;

typedef struct LxUsageCounts {
    uint64_t hanzi;
    uint64_t chinese_words;
    uint64_t english_words;
    uint64_t commits;
} LxUsageCounts;

typedef struct LxUsageSummary {
    struct LxUsageCounts today;
    struct LxUsageCounts recent_7_days;
    struct LxUsageCounts total;
    uint64_t active_days;
    uint32_t first_day;
} LxUsageSummary;

typedef struct LxVocabularyLevel {
    uint8_t level[2];
    uint64_t total;
    uint64_t seen;
    uint64_t familiar;
    uint64_t committed;
} LxVocabularyLevel;

typedef struct LxVocabularySummary {
    uint64_t seen;
    uint64_t familiar;
    uint64_t committed;
    uint64_t used;
    uint64_t new_this_week;
    struct LxVocabularyLevel levels[6];
} LxVocabularySummary;

typedef struct LxStatisticsSummary {
    uint32_t size;
    uint32_t version;
    uint32_t available;
    uint32_t levels_available;
    struct LxUsageSummary usage;
    struct LxVocabularySummary vocabulary;
} LxStatisticsSummary;

typedef struct LxUtilitiesFrameV1 {
    uint32_t version;
    uint32_t struct_size;
    uint64_t revision;
    const struct LxFrame *frame;
    const uint8_t *payload;
    uint32_t payload_len;
    uint32_t reserved;
} LxUtilitiesFrameV1;

/**
 * Versioned runtime options; does not change LxHostConfig.
 */
typedef struct LxAuxiliaryConfig {
    uint32_t size;
    uint32_t version;
    uint32_t enabled;
    uint32_t trigger;
    uint32_t show_annotations;
    uint32_t keep_empty;
    uint32_t reserved0;
    uint32_t reserved1;
} LxAuxiliaryConfig;

/**
 * Import preview counts. Inspecting a table never changes a host.
 */
typedef struct LxAuxiliaryImportStats {
    uint32_t size;
    uint32_t version;
    uint32_t read;
    uint32_t usable;
    uint32_t skipped;
    uint32_t reserved;
} LxAuxiliaryImportStats;

/**
 * Borrowed metadata for exactly one already-published candidate window.
 * Copy strings before any subsequent mutable call on this host.
 */
typedef struct LxAuxiliaryView {
    uint32_t size;
    uint32_t version;
    uint64_t generation;
    uint32_t window_start;
    uint32_t row_count;
    uint32_t flags;
    uint32_t trigger;
    struct LxBytes code;
    const struct LxBytes *annotations;
} LxAuxiliaryView;

/**
 * 旧版候选记录（v1，32 字节），仅由旧 frame / slice 结果携带。
 *
 * 末位是填充，必须保持为 0；保留为具名类型，使旧结果能在不赋予旧字节新含义的前提下解码。
 */
typedef struct LxCandidateV1 {
    struct LxBytes text;
    uint32_t key_span;
    uint32_t kind;
    uint32_t source;
    uint32_t _pad;
} LxCandidateV1;

/**
 * 旧版 frame 头（v1，112 字节）：保留用于有界兼容解码。
 */
typedef struct LxFrameV1 {
    uint32_t size;
    uint32_t version;
    uint64_t generation;
    uint64_t session_id;
    const struct LxPreedit *preedit_ptr;
    uint32_t preedit_count;
    uint32_t has_more;
    const struct LxCandidateV1 *candidates_ptr;
    uint32_t candidate_count;
    uint32_t window_start;
    uint32_t highlight;
    uint32_t truncated;
    struct LxBytes commit;
    uint32_t persist_hint;
    uint32_t error_stage;
    uint32_t error_code;
    uint32_t error_flags;
    struct LxBytes error_detail;
} LxFrameV1;

/**
 * 旧版 slice 结果（v1，48 字节）：保留用于有界兼容解码。
 */
typedef struct LxSliceResultV1 {
    uint32_t size;
    uint32_t version;
    uint64_t generation;
    uint64_t session_id;
    uint32_t total;
    uint32_t actual_start;
    uint32_t count;
    uint32_t has_more;
    const struct LxCandidateV1 *items;
} LxSliceResultV1;

#ifdef __cplusplus
extern "C" {
#endif // __cplusplus

/**
 * Acknowledge the most recent canonical Engine output; no host text crosses this boundary.
 * # Safety
 * `host` must be null or a live keyboard handle, serialized with other calls.
 */
LxStatus lx_host_observe_expression_output(struct lx_host *host,
                                           uint64_t receipt_id,
                                           uint64_t expected_generation,
                                           uint64_t field_scope,
                                           uint64_t now_ms,
                                           uint32_t verified);

/**
 * Clear ephemeral output facts, including any delayed acknowledgement.
 * # Safety
 * `host` follows the same lifetime and serialization contract as process.
 */
LxStatus lx_host_clear_expression_memory(struct lx_host *host);

/**
 * `lx_host_select_l2_candidate`：选择一枚已发布 L2 token 并上屏（普通候选提交，
 * 不要求 L3 原子替换回执，不伪造 receipt）。
 *
 * 失败语义：`expected_generation` 不是当前 generation、或 L2 与 mixed_v2/已安装
 * 展示排序互斥、或 overlay 不持有该 token（未知/过期/已消费）→ `STALE_RESULT`，
 * 不提交、不学习、不改变任何状态。成功时 `*out_frame` 指向 host 借用的正常帧，
 * 其 `commit` 即实际上屏字节，有效期与既有帧借用规范一致。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `*const LxFrame`。
 */
LxStatus lx_host_select_l2_candidate(struct lx_host *host,
                                     uint64_t token_id,
                                     uint64_t expected_generation,
                                     const struct LxFrame **out);

/**
 * Select a published L2 token with explicit action intent, using the unchanged identity gates.
 * # Safety
 * The caller supplies a live serially owned host and a writable frame-pointer output.
 */
LxStatus lx_host_select_l2_candidate_with_intent(struct lx_host *host,
                                                 uint64_t token_id,
                                                 uint64_t expected_generation,
                                                 uint32_t intent,
                                                 const struct LxFrame **out);

/**
 * Deferred counterpart of `lx_host_select_l2_candidate_with_intent`. Finish a nonzero
 * write token exactly once with `lx_host_finish_selection`.
 * # Safety
 * Same handle and inputs as the synchronous entry, plus disjoint writable outputs.
 */
LxStatus lx_host_select_l2_candidate_deferred(struct lx_host *host,
                                              uint64_t token_id,
                                              uint64_t expected_generation,
                                              uint32_t intent,
                                              const struct LxFrame **out,
                                              uint64_t *out_token);

/**
 * `lx_host_promoted_l2`：读取当前 generation 的 promoted 视图。
 *
 * 失败闭合语义：promotion 只在本地策略放行时才存在（见 `ai::l2_promotion`）。
 * `*out_token_id == 0` 表示没有 L2 token（promotion 移动的是**既有 L1 候选**）；
 * `*out_l1_index == u32::MAX` 表示目标不是既有 L1 候选（而是 L2 追加词，
 * 由 `out_token_id` 经既有 token/选择流程上屏）。`expected_generation` 陈旧 →
 * `STALE_RESULT` 且两个出参都写成 `0`/`u32::MAX`。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；两个出参指向可写的 `u64`/`u32`。
 */
LxStatus lx_host_promoted_l2(struct lx_host *host,
                             uint64_t expected_generation,
                             uint64_t *out_token_id,
                             uint32_t *out_l1_index);

/**
 * `lx_host_set_first_row_count`：上报 UI 首行候选条数（纯展示度量）。
 *
 * 语义（冻结）：`expected_generation` 不匹配 → `STALE_RESULT`；`first_row_count==0`
 * 或超过当前 L1 可见候选总数 → `INVALID_ARGUMENT`。成功时只在**本 generation**
 * 记录该值：不改 generation、不重排/不修改候选、不清组合与上屏状态。若已有用
 * 旧度量算出的 L2 overlay/token/decision，会被安全丢弃（不取消尚未返回的 L2 请求）。
 * 未上报时内部保守退化为 `page_size` 并视为未校验。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁。
 */
LxStatus lx_host_set_first_row_count(struct lx_host *host,
                                     uint64_t expected_generation,
                                     uint32_t first_row_count);

/**
 * `lx_host_display_pinyin`：取当前 generation 的显示文本（标准拼音或五笔原码，
 * UTF-8、无空格）。owned 借用缓冲，`LxPreedit` 与所有既有结构体布局不变。
 *
 * `expected_generation` 陈旧 → `STALE_RESULT` 且不返回旧文本；空串返回 `len=0`、
 * `ptr=null` 的 `Ok`。`out->ptr` 有效期与既有借用规范一致（下一次同 host 调用前）。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_display_pinyin(struct lx_host *host,
                                uint64_t expected_generation,
                                struct LxBytes *out);

/**
 * 读取 L2 promotion readiness：写一段**冻结** wire 到 `*out`（kind = 29）。
 *
 * 只有 `rejection == 0` 的 pending 才能被 `lx_host_apply_l2_promotion` 应用；
 * `rejection` 是 `ai::PromotionRejection::code()`，`risk_dimension` 是
 * `ai::RiskDimension::code()`（0 = 无）。`display_revision` / `stable_id` 是**即将
 * 生效**（pending）或**已安装**的标识，直接回传给 apply / select。
 *
 * 只读：不改候选、不改 generation、不授予执行权。失败时 `*out` 保持空。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_l2_promotion_readiness(struct lx_host *host,
                                        uint64_t expected_generation,
                                        struct LxBytes *out);

/**
 * 应用一个已授予的 promotion：安装统一投影表并发布投影后的帧。
 *
 * 每输入**最多一次**；apply 不推进 input generation，因此同一 generation 的旧
 * payload 由 `display_revision` + `stable_id` 拒绝。任何校验失败 → `STALE_RESULT`
 * 且零副作用（不安装、不消费、不发布）。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
 */
LxStatus lx_host_apply_l2_promotion(struct lx_host *host,
                                    uint64_t expected_generation,
                                    uint64_t display_revision,
                                    uint64_t stable_id,
                                    const struct LxFrame **out_frame);

/**
 * 读取已安装投影的 owned snapshot（冻结 wire，kind = 30）：完整槽位映射 +
 * `display_revision` + 完整原 L2 stamp 身份。只读，不授予执行权。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_l2_promotion_snapshot(struct lx_host *host,
                                       uint64_t expected_generation,
                                       struct LxBytes *out);

/**
 * 按 `(display_revision, stable_id)` 选择投影槽位并上屏。
 *
 * 与 `lx_host_select_l2_candidate` 的区别：这里选择的是**统一投影表**里的槽位，
 * 首槽可能是 L1 既有候选（正常 Select，学习层照常）或已注册的 L2 token（一次性
 * 提交、不学习）。只读 snapshot 不授予执行权：所有校验在本次调用内重跑。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
 */
LxStatus lx_host_select_l2_promotion_target(struct lx_host *host,
                                            uint64_t expected_generation,
                                            uint64_t display_revision,
                                            uint64_t stable_id,
                                            const struct LxFrame **out_frame);

/**
 * Select a projection slot with action intent; display identity and token gates are unchanged.
 * # Safety
 * The caller supplies a live serially owned host and a writable frame-pointer output.
 */
LxStatus lx_host_select_l2_promotion_target_with_intent(struct lx_host *host,
                                                        uint64_t expected_generation,
                                                        uint64_t display_revision,
                                                        uint64_t stable_id,
                                                        uint32_t intent,
                                                        const struct LxFrame **out_frame);

/**
 * Deferred counterpart of `lx_host_select_l2_promotion_target_with_intent`. Finish a nonzero
 * write token exactly once with `lx_host_finish_selection`.
 * # Safety
 * Same handle and inputs as the synchronous entry, plus disjoint writable outputs.
 */
LxStatus lx_host_select_l2_promotion_target_deferred(struct lx_host *host,
                                                     uint64_t expected_generation,
                                                     uint64_t display_revision,
                                                     uint64_t stable_id,
                                                     uint32_t intent,
                                                     const struct LxFrame **out_frame,
                                                     uint64_t *out_token);

/**
 * 建立宿主。成功时写入 `*out_host`（唯一写入点）并返回 [`LxStatus::Ok`]。
 *
 * panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
 * [`LxStatus::Internal`]，且**不**改写 `*out_host`。
 *
 * # Safety
 * `config` 指向合法 `lx_host_config`；`out_host` 指向可写的 `*mut LxHost`。
 */
LxStatus lx_host_create(const struct LxHostConfig *config, struct lx_host **out_host);

/**
 * 建立宿主并挂上可选领域词典（additive 入口，`lx_host_create` 的 ABI/行为不变）。
 *
 * `domain_path.len == 0` ⇒ 与 [`lx_host_create`] 完全等价（`ptr` 可为 NULL）。非空时按
 * [`Base::open_with_domain`] 加载独立 `domain.lx`：只贡献词条，不读 `BOFF`/`BSUC`/
 * `SSUC`，也不得伪装成 base 语言模型。
 *
 * 校验：空指针 / 非 UTF-8 / 含 NUL / 非绝对路径 ⇒ `INVALID_ARGUMENT`；文件不存在 ⇒
 * `NOT_FOUND`；不是合法 `.lx` ⇒ `INTERNAL_ERROR`。成功时写入 `*out_host`（唯一写入点）。
 *
 * # Safety
 * `config` 指向合法 `lx_host_config`（或 null）；`domain_path` 非空时必须指向
 * `domain_path.len` 个可读字节且在本调用期间有效；`out_host` 指向可写的 `*mut LxHost`。
 */
LxStatus lx_host_create_with_domain(const struct LxHostConfig *config,
                                    struct LxBytes domain_path,
                                    struct lx_host **out_host);

/**
 * Versioned distribution-backed creation. Platform-owned metadata is borrowed for this call.
 *
 * # Safety
 * `config` must satisfy the requirements of [`lx_host_create`]. When non-null,
 * `distribution` must point to a readable [`LxHostDistributionV1`] with all
 * nested pointers valid for the declared lengths/counts for this call, and
 * `out_host` must point to writable handle storage.
 */
LxStatus lx_host_create_v1(const struct LxHostConfig *config,
                           const struct LxHostDistributionV1 *distribution,
                           struct lx_host **out_host);

/**
 * Versioned distribution-backed reload. Failed validation/open leaves the current host intact.
 *
 * # Safety
 * `host` must be null or a live, exclusively accessed host handle. When non-null,
 * `distribution` and its nested pointers must satisfy the requirements of [`lx_host_create_v1`].
 */
LxStatus lx_host_reload_v1(struct lx_host *host, const struct LxHostDistributionV1 *distribution);

/**
 * Refresh the running host from an enabled lexicon catalog.
 *
 * This additive entry point leaves all legacy creation APIs and `LxHostConfig` versions
 * unchanged. Failed refreshes do not publish a frame or update dictionary information.
 *
 * # Safety
 * `host` must be a live handle returned by [`lx_host_create`] and not yet destroyed. When
 * non-empty, `catalog_root.ptr` must point to `catalog_root.len` readable bytes for this call.
 */
LxStatus lx_host_reload_catalog(struct lx_host *host, struct LxBytes catalog_root);

/**
 * 处理一个事件，成功时把新帧指针写入 `*out_frame`。
 *
 * panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
 * [`LxStatus::Internal`]，且**不**改写 `*out_frame`（调用者保留的上一有效帧保持不变）。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`event` 是合法 `lx_event`；
 * `out_frame` 指向可写的 `*const LxFrame`。
 */
LxStatus lx_host_process(struct lx_host *host,
                         const struct LxEvent *event,
                         const struct LxFrame **out_frame);

/**
 * Task 4：只读候选切片查询。
 *
 * 成功时把指向内部 [`LxSliceResult`] 的指针写入 `*out_slice`；失败时**不**写入
 * `out_slice`，调用者保留的上一有效切片 / 帧保持不变。返回值与同 handle 下一次
 * 调用开始前有效，借用终止后旧指针不得解引用。
 *
 * panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
 * [`LxStatus::Internal`]，且**不**改写 `out_slice`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
 * `LxSliceRequest`（或 null）；`out_slice` 指向可写的 `*const LxSliceResult`。
 */
LxStatus lx_host_query_slice(struct lx_host *host,
                             const struct LxSliceRequest *request,
                             const struct LxSliceResult **out_slice);

/**
 * Task 4：精确视窗设置。成功时把新帧指针写入 `*out_frame`；失败时不写入。
 *
 * panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
 * [`LxStatus::Internal`]，且**不**改写 `out_frame`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
 * `LxViewRequest`（或 null）；`out_frame` 指向可写的 `*const LxFrame`。
 */
LxStatus lx_host_set_view(struct lx_host *host,
                          const struct LxViewRequest *request,
                          const struct LxFrame **out_frame);

/**
 * 切换输入方案（settings UI Task 4）。成功时把新帧写入 `FrameStore`。
 *
 * `scheme` 编码：`0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、
 * `4 = sogou`、`5 = abc`、`6 = jiajia`、`7 = ziguang`、`8 = ninekey`、`9 = wubi86`。
 * `9` 在未装入码表时返回 [`LxStatus::NotFound`]；未知值返回
 * [`LxStatus::InvalidArgument`]。
 * 失败不改写 `FrameStore`，也不改变 engine 已安装方案、候选与展示层状态；但本入口与其他
 * 入口一致，在参数校验**之前**无条件终止上一帧的 slice / AI 借用（`clear_slice_borrow` /
 * `clear_ai_borrow`），所以失败返回后之前取得的帧指针同样不再有效。
 *
 * 取帧约定（调用方义务）：本入口只返回状态码，不发帧。需要渲染 setter 结果的宿主必须
 * 紧接着调用 [`lx_host_current_frame`]，且两次调用必须是同一 handle 上**连续**的
 * `lx_host_*` 调用：期间不得插入 `process` / `maintain` / 另一个 setter 或任何其它
 * `lx_host_*` 入口。违反该约定不会破坏内存安全（帧仍由 `FrameStore` 持有），但
 * [`lx_host_current_frame`] 返回的是插入调用之后的最新已发布帧，而不是本入口刚发布的
 * 那一帧。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_scheme(struct lx_host *host,
                            uint32_t scheme);

/**
 * Reports whether this host has a validated Wubi 86 table (0 or 1).
 * Like other host calls, this terminates outstanding frame slice and AI borrows.
 *
 * # Safety
 * `host` must be null or a live handle. `out_ready` must be null or writable.
 */
LxStatus lx_host_wubi86_ready(struct lx_host *host, uint32_t *out_ready);

/**
 * 切换简拼（settings UI Task 4）。`enabled` 只接受 `0` / `1`；其余值返回
 * [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`。
 *
 * 失败不改变 engine 开关、候选与展示层状态，也不改写 `FrameStore`；但与其他入口一致，
 * 借用终止（`clear_slice_borrow` / `clear_ai_borrow`）发生在参数校验之前且无条件执行，
 * 因此失败返回后此前取得的帧指针不再有效。
 *
 * 取帧约定与 [`lx_host_set_scheme`] 相同：成功后宿主必须在同一 handle 上连续调用
 * [`lx_host_current_frame`] 取回刚发布的帧，两次调用之间不得插入任何其它 `lx_host_*`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_jianpin(struct lx_host *host,
                             uint32_t enabled);

/**
 * 修改每页候选数（settings UI Task 6，2026-10-21）。`page_size` 有效范围 `1..=64`；
 * 超出范围或 `host` 为 null 返回 [`LxStatus::InvalidArgument`] 且不改状态。
 *
 * 成功时把重切窗口后的帧写入 `FrameStore`，取帧约定与 [`lx_host_set_scheme`] 相同。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_page_size(struct lx_host *host,
                               uint32_t page_size);

/**
 * 修改候选总数上限（settings UI Task 6）。有效范围 `1..=64`；其余值、null 句柄返回
 * [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`，取帧约定同
 * [`lx_host_set_scheme`]。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_max_candidates(struct lx_host *host,
                                    uint32_t max);

/**
 * 修改模糊音掩码（settings UI Task 6）。`mask` 只能包含 `LX_FUZZY_*` 定义的位；未定义位、
 * null 句柄返回 [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`，取帧约定同
 * [`lx_host_set_scheme`]。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_fuzzy_mask(struct lx_host *host,
                                uint32_t mask);

/**
 * 学习开关（settings UI Task 6）。`enabled` 只接受 `0` / `1`。
 *
 * 拼音系及空合成不改变帧。五笔合成中切换时重排并推进 generation，旧候选身份失效；
 * 如需重绘，紧接着读取 `lx_host_current_frame`。值不变仍为成功 no-op。null 句柄或非法值返回
 * [`LxStatus::InvalidArgument`] 且不改状态。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
 */
LxStatus lx_host_set_learning_enabled(struct lx_host *host,
                                      uint32_t enabled);

/**
 * 读当前运行时设置快照（settings UI Task 6）。只读、不推进 generation、不重发布帧。
 *
 * `out_settings` 必须非空，且 `size == sizeof(LxHostSettings)`（48）、
 * `version == LX_SETTINGS_VERSION`；否则返回 [`LxStatus::InvalidArgument`] 且不写入。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_settings` 指向可写缓冲区。
 */
LxStatus lx_host_settings(struct lx_host *host,
                          struct LxHostSettings *out_settings);

/**
 * 读学习统计快照（settings UI Task 6）。只读、无副作用、不落盘、不推进 generation。
 *
 * `out_statistics` 必须非空，且 `size == sizeof(LxLearningStatistics)`（48）、
 * `version == LX_LEARNING_STATISTICS_VERSION`；否则返回 [`LxStatus::InvalidArgument`]
 * 且不写入。计数字段饱和到 `u32::MAX`，不回绕。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_statistics` 指向可写缓冲区。
 */
LxStatus lx_host_learning_statistics(struct lx_host *host,
                                     struct LxLearningStatistics *out_statistics);

/**
 * 读基础词库信息（settings UI Task 6）。只读、无副作用、不推进 generation。
 *
 * `out_info.dict_path` 是**借用的 active source path**：legacy 模式为基础词库文件路径；成功
 * adoption catalog 后为当前 catalog root。仅在当前调用返回后、同一 handle 下一次任意调用开始前
 * 有效；宿主必须在此期间复制 `len` 字节。`out_info` 的 `size` / `version` 必须为
 * `sizeof(LxDictionaryInfo)`（40）/ `LX_DICTIONARY_INFO_VERSION`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_info` 指向可写缓冲区。
 */
LxStatus lx_host_dictionary_info(struct lx_host *host,
                                 struct LxDictionaryInfo *out_info);

/**
 * 读某个输入方案的静态元数据（settings UI Task 6 的多输入法支持）。只读、幂等。
 *
 * `code` 必须是 `0..=8`（与 `LxHostConfig.scheme` 同一冻结顺序）；否则返回
 * [`LxStatus::InvalidArgument`]。`out_info.protocol_key` 指向静态字节，存活期与进程一致，
 * 宿主可长期保存；`size` / `version` 必须为 `sizeof(LxSchemeInfo)`（32）/
 * `LX_SCHEME_INFO_VERSION`。
 *
 * 注意：本入口不依赖 `host`，但保留 `host` 参数以便与其它入口共享借用终止语义；`host`
 * 为 null 时返回 [`LxStatus::InvalidArgument`]。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_info` 指向可写缓冲区。
 */
LxStatus lx_host_scheme_info(struct lx_host *host,
                             uint32_t code,
                             struct LxSchemeInfo *out_info);

/**
 * 只读询问「这个键当前能否进入合成」（Track A host 入口，键路由的唯一判据）。
 *
 * Track A 自身不排队按键：宿主在把可打印字符交给 [`lx_host_process`] **之前**先调用本
 * 入口，只有 `*out == 1` 时才投递。典型场景是 `;`：它只在用到它的双拼方案里、且正落在
 * 一个未配对的首键之后时才属于输入法，否则宿主必须按普通中文标点处理。
 *
 * 语义固定：
 * * 返回 [`LxStatus::Ok`] 时 `*out` 为 `0` 或 `1`（`1` = 该键现在可进入合成）；
 * * `*out` 在**任何**返回值下都先被清零，失败后不残留旧值；
 * * `host` 或 `out` 为 null ⇒ [`LxStatus::InvalidArgument`]；
 * * **只读**：不推进 `generation`、不改合成 / 词图 / 候选 / 展示层，也不写 `FrameStore`；
 *   与其它入口一致，仍会无条件终止上一帧的 slice / AI 借用。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out` 指向可写的 `uint8_t`
 * （或 null）。
 */
LxStatus lx_host_can_accept_input_key(struct lx_host *host,
                                      uint8_t key,
                                      uint8_t *out);

/**
 * Clear durable personal expressions and recent expression memory, preserving
 * legacy user words, statistics outside this table, dictionaries and settings.
 * Active composition returns InvalidArgument; a learner error preserves state.
 *
 * # Safety
 * `host` must be live; `out_frame` must be writable (or null, which is rejected).
 */
LxStatus lx_host_clear_personal_expressions(struct lx_host *host, const struct LxFrame **out_frame);

/**
 * 清除学习统计与上下文（键盘 v2）：只清统计 / 末词 / 短期上下文，**保留用户词条**。
 *
 * 语义固定：
 * * 组合进行中 ⇒ [`LxStatus::InvalidArgument`]，且不改任何状态（不是“延迟执行”）；
 * * 成功 ⇒ 清掉最后上屏记忆、学习器的 counts / ngram 统计与 AI 的短期上下文 /
 *   待应用状态，用户词条（words）与 L1 / 学习开关配置保持不变；
 * * 成功时把新帧写入 `FrameStore` 并返回该帧（取帧约定与其它发帧入口一致：只在同一
 *   handle 的下一次调用前有效）；
 * * `*out_frame` 在**任何**返回值下都先被置为 null，失败后不残留旧指针；
 * * learner IO 失败 ⇒ 如实返回 [`LxStatus::Internal`]，不发布新帧；标记写入前失败
 *   保留可用记忆与候选身份，标记写入后失败则同步失效内部缓存，后续继续清理统计；
 * * `host` / `out_frame` 为 null ⇒ [`LxStatus::InvalidArgument`]。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_frame` 指向可写的
 * `*const LxFrame`（或 null）。
 */
LxStatus lx_host_clear_learning_statistics(struct lx_host *host,
                                           const struct LxFrame **out_frame);

/**
 * 只读当前帧（settings UI Task 6）：把 `FrameStore` 当前帧指针写入 `*out_frame`。
 *
 * 不推进 `generation`、不物化候选、不运行维护逻辑，也不改写已发布帧内容，因此
 * [`lx_host_set_scheme`] / [`lx_host_set_jianpin`] 成功后宿主可立即取回刚发布的帧并渲染。
 * 返回值仍遵守同一 handle 的借用契约：只在下一次同一 handle 调用前有效，跨调用必须
 * 复制字节（包括 `LxBytes` 指向的文本）。
 *
 * 调用方义务（与 setter 成对使用）：取 setter 刚发布的帧时，本入口必须紧接在
 * [`lx_host_set_scheme`] / [`lx_host_set_jianpin`] 之后、作为同一 handle 上连续的第二次
 * 调用；期间插入任何其它 `lx_host_*`（`process` / `maintain` / 另一个 setter 等）后，
 * 返回的就是插入调用之后的最新已发布帧。该违反不造成内存不安全，但 setter 结果会被
 * 静默替换。
 *
 * 与其他入口一致，开始时无条件终止上一帧的 slice / AI 借用（`clear_slice_borrow` /
 * `clear_ai_borrow`）；`host` / `out_frame` 为 null 时返回 [`LxStatus::InvalidArgument`]
 * 且不改写 `*out_frame`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_frame` 指向可写的
 * `*const LxFrame`。
 */
LxStatus lx_host_current_frame(struct lx_host *host,
                               const struct LxFrame **out_frame);

/**
 * Set UTC days since Unix epoch for learning; zero is valid.
 * An active composition keeps its previous learning date until it becomes idle.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`] and not yet destroyed.
 */
LxStatus lx_host_set_learning_day(struct lx_host *host, uint32_t day);

/**
 * Select an explicit statistics levels table without altering the dictionary ABI.
 * An empty path clears the table; an unreadable/invalid table is unavailable.
 *
 * # Safety
 * `host` must be null or a live, exclusively accessed handle. Nonempty `path`
 * must point to readable bytes for the duration of the call.
 */
LxStatus lx_host_set_statistics_levels_path(struct lx_host *host, struct LxBytes path);

/**
 * Set the local statistics day used for recording; zero pauses collection.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`] and not yet destroyed.
 */
LxStatus lx_host_set_statistics_day(struct lx_host *host, uint32_t day);

/**
 * Record an English candidate exposure for the supplied generation.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`]; `word` must
 * describe a valid UTF-8 byte slice for the duration of this call.
 */
LxStatus lx_host_record_english_exposure(struct lx_host *host,
                                         uint64_t generation,
                                         struct LxBytes word);

/**
 * Record text inserted by a direct host commit path.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`]; `text` must
 * describe a valid UTF-8 byte slice for the duration of this call.
 */
LxStatus lx_host_record_text_commit(struct lx_host *host, struct LxBytes text, uint32_t kind);

/**
 * Copy the current statistics snapshot into a caller-owned ABI structure.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`], and `out` must
 * point to writable storage for [`crate::abi::LxStatisticsSummary`].
 */
LxStatus lx_host_statistics(struct lx_host *host, struct LxStatisticsSummary *out);

/**
 * Read live statistics for an explicit date without changing the recording date.
 *
 * # Safety
 * `host` must be a valid, exclusively accessed host. `out` must point to writable
 * summary storage with initialized size/version; `sections_out` must point to
 * writable, non-overlapping storage for a `uint32_t`.
 */
LxStatus lx_host_statistics_at(struct lx_host *host,
                               uint32_t day,
                               struct LxStatisticsSummary *out,
                               uint32_t *sections_out);

/**
 * Read saved statistics without opening a host or creating files.
 *
 * # Safety
 * Nonempty byte slices must point to readable storage. `out` and
 * `sections_out` follow the same requirements as in `lx_host_statistics_at`.
 */
LxStatus lx_statistics_read_saved(struct LxBytes learn_dir,
                                  struct LxBytes levels_path,
                                  uint32_t day,
                                  struct LxStatisticsSummary *out,
                                  uint32_t *sections_out);

/**
 * 落盘学习层。panic containment（Task 2e）：受控 panic 返回 [`LxStatus::Internal`]。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未销毁；可为 null（返回参数错误）。
 */
LxStatus lx_host_persist(struct lx_host *host);

/**
 * 空闲维护，成功时把新帧指针写入 `*out_frame`。
 *
 * panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
 * [`LxStatus::Internal`]，且**不**改写 `*out_frame`。
 *
 * # Safety
 * `host` 由 [`lx_host_create`] 返回且未销毁；`out_frame` 指向可写的 `*const LxFrame`。
 */
LxStatus lx_host_maintain(struct lx_host *host,
                          uint64_t now_ms,
                          const struct LxFrame **out_frame);

/**
 * 释放宿主。`host` 为 null 时是 no-op；调用后该指针不得再使用。
 *
 * panic containment（Task 2e）：受控 panic 被 [`ffi_guard`] 在边界内食掉，退化为
 * no-op（句柄泄漏，但不 panic 穿过 C ABI）。
 *
 * # Safety
 * `host` 必须是 [`lx_host_create`] 返回的指针，且此前未被销毁。
 */
void lx_host_destroy(struct lx_host *host);

/**
 * Versioned deterministic utility command entry point.
 *
 * # Safety
 * `host` and `out_frame` are live writable pointers owned by the caller. When
 * `command_len > 0`, `command` points to `command_len` readable bytes for this call.
 */
LxStatus lx_host_utilities_v1(struct lx_host *host,
                              const uint8_t *command,
                              uint32_t command_len,
                              const struct LxUtilitiesFrameV1 **out_frame);

/**
 * Process a utility input command with deferred selection learning. Finish nonzero
 * tokens after verifying the document write. Use `lx_host_utilities_v1` for
 * formatting or other queries while the receipt is pending.
 * # Safety
 * Same as `lx_host_utilities_v1`, plus a disjoint writable token output.
 */
LxStatus lx_host_utilities_v1_deferred(struct lx_host *host,
                                       const uint8_t *command,
                                       uint32_t command_len,
                                       const struct LxUtilitiesFrameV1 **out_frame,
                                       uint64_t *out_token);

/**
 * Select a Wubi row only from its originating published frame.
 *
 * This entry never feeds the learner: it dispatches through the engine's raw
 * `Select` path, same as the legacy `LX_EV_SPACE` / `LX_EV_DIGIT` events, none of
 * which carry a privacy decision for the resolved candidate text. Use
 * `lx_host_select_wubi_checked_learnable` for a selection that may be learned.
 * # Safety
 * `host` must be a live handle and `out_frame` writable.
 */
LxStatus lx_host_select_wubi_checked(struct lx_host *host,
                                     uint64_t session_id,
                                     uint64_t generation,
                                     uint32_t index,
                                     const struct LxFrame **out_frame);

/**
 * Select a Wubi row only from its originating published frame, with an explicit
 * per-call learning override.
 *
 * `allow_learning == 0` commits the resolved candidate text without feeding the
 * learner for this single selection, regardless of the engine's global learning
 * switch (`lx_host_set_learning_enabled`): it never flips that switch and never
 * republishes a frame for it, so no other session/app observes a pause. Host
 * callers use this when the identity-bound candidate text at `index` (read from
 * the same originating frame used for staleness checking) matches the local
 * privacy policy's sensitive-content rules.
 *
 * Staleness / bounds checking is identical to `lx_host_select_wubi_checked`: a
 * session/generation mismatch or an out-of-range index is rejected rather than
 * silently reused.
 * # Safety
 * `host` must be a live handle and `out_frame` writable.
 */
LxStatus lx_host_select_wubi_checked_learnable(struct lx_host *host,
                                               uint64_t session_id,
                                               uint64_t generation,
                                               uint32_t index,
                                               uint32_t allow_learning,
                                               const struct LxFrame **out_frame);

/**
 * Apply validated runtime auxiliary settings and publish the resulting frame.
 *
 * # Safety
 * host is a live, exclusively used handle; config points to at least its size/version prefix,
 * and to the complete structure when size matches LxAuxiliaryConfig.
 */
LxStatus lx_host_set_auxiliary_config(struct lx_host *host, const struct LxAuxiliaryConfig *config);

/**
 * Preview a complete auxiliary table without changing any host state.
 *
 * # Safety
 * path bytes are readable for this call; out_stats points to writable LxAuxiliaryImportStats.
 */
LxStatus lx_auxiliary_inspect_table(struct LxBytes path,
                                    uint32_t rule,
                                    struct LxAuxiliaryImportStats *out_stats);

/**
 * Install a previously previewed table; a zero-length path unloads the optional table.
 * Parsing failure leaves the previously installed table and published frame unchanged.
 *
 * # Safety
 * host is live/exclusive; path is readable; out_stats points to writable stats.
 */
LxStatus lx_host_load_auxiliary_table(struct lx_host *host,
                                      struct LxBytes path,
                                      uint32_t rule,
                                      struct LxAuxiliaryImportStats *out_stats);

/**
 * Read only the metadata frozen with the expected published frame/window.
 * No candidate enumeration or buffer mutation occurs here.
 *
 * # Safety
 * host is live/exclusive; out_view points to writable LxAuxiliaryView. All returned bytes
 * are borrowed until the next mutable call on host and must be copied by the caller.
 */
LxStatus lx_host_auxiliary_view(struct lx_host *host,
                                uint64_t expected_generation,
                                struct LxAuxiliaryView *out_view);

/**
 * Read annotations for an owned candidate slice from the same frozen projection.
 *
 * # Safety
 * `host` must be live and exclusively accessed; `out_view` must be writable.
 * Copy all returned bytes before any mutable host call.
 */
LxStatus lx_host_auxiliary_slice(struct lx_host *host,
                                 uint64_t expected_generation,
                                 uint32_t start,
                                 uint32_t count,
                                 struct LxAuxiliaryView *out_view);

/**
 * Read the nonempty LX dictionary's entry count without opening its embedded language model.
 *
 * # Safety
 * `path.ptr` points to `path.len` readable bytes for this call.
 */
LxStatus lx_dictionary_entry_count(struct LxBytes path, uint32_t *out_count);

/**
 * Validate a nonempty dictionary/sidecar using the production parser.
 * This performs file I/O and must only run during installation or import.
 *
 * # Safety
 * `path.ptr` points to `path.len` readable bytes for this call.
 */
LxStatus lx_resource_validate_file(uint32_t kind, struct LxBytes path);

/**
 * Process a selection with action intent. Explicit is valid only for Select/Space.
 * # Safety
 * Same host, event and writable output pointer contract as `lx_host_process`.
 */
LxStatus lx_host_process_with_selection_intent(struct lx_host *host,
                                               const struct LxEvent *event,
                                               uint32_t intent,
                                               const struct LxFrame **out_frame);

/**
 * Set how many explicit picks make a candidate the stable first choice for the next
 * composition: 0 is off, 1..=4 are counts, anything else is InvalidArgument.
 * Does not publish a frame or advance generation.
 * # Safety
 * A non-null host must be a live serially owned keyboard handle from create.
 */
LxStatus lx_host_set_selection_threshold(struct lx_host *host, uint32_t threshold);

/**
 * Process one event with deferred learning. Use intent 0 for plain processing and
 * 1 only for explicit selection. A nonzero token requires one finish call after
 * verifying this write. A zero token needs no acknowledgement (e.g. a prefix
 * or a commit while learning is disabled).
 * Another successful deferred call supersedes an unanswered token. The old process APIs
 * keep their synchronous contract and cannot issue receipts.
 * # Safety
 * Same requirements as `lx_host_process`, with a separate writable token output.
 */
LxStatus lx_host_process_deferred(struct lx_host *host,
                                  const struct LxEvent *event,
                                  uint32_t intent,
                                  const struct LxFrame **out_frame,
                                  uint64_t *out_token);

/**
 * Select an identity-checked Wubi candidate, retaining the per-selection privacy gate.
 * # Safety
 * Same as `lx_host_select_wubi_checked_learnable`, plus a disjoint writable token.
 */
LxStatus lx_host_select_wubi_checked_deferred(struct lx_host *host,
                                              uint64_t session_id,
                                              uint64_t generation,
                                              uint32_t index,
                                              uint32_t allow_learning,
                                              const struct LxFrame **out_frame,
                                              uint64_t *out_token);

/**
 * Consume a nonzero deferred selection token on the issuing host and generation.
 * Use 1 only after independently verifying the current document write, otherwise
 * 0 (also for cancellation). Finish before observing expression output. No text
 * is inserted here. Stale or already consumed tokens return StaleResult.
 * # Safety
 * The host must be a live, serially owned keyboard handle.
 */
LxStatus lx_host_finish_selection(struct lx_host *host, uint64_t token, uint32_t accepted);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  /* LINGXI_TRACK_A_H */
