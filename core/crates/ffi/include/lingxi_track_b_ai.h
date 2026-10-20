/* lingxi_track_b_ai.h — 由 cbindgen 生成，请勿手写。 */

#ifndef LINGXI_TRACK_B_AI_H
#define LINGXI_TRACK_B_AI_H

/* 自动生成，请勿手改。运行 cbindgen 重新生成。 */

#include "lingxi_track_a.h"

/**
 * 本地身份戳，size 120 / align 8；不是 LE payload。
 */
typedef struct LxAiIdentity {
    uint64_t session_id;
    uint64_t generation;
    uint64_t request_id;
    uint64_t cohort_id;
    uint64_t client_token;
    uint64_t activation_token;
    uint64_t input_epoch;
    uint64_t composition_revision;
    uint64_t context_revision;
    uint64_t candidate_revision;
    uint64_t publication_revision;
    uint64_t anchor_revision;
    uint64_t frame_generation;
    uint64_t transaction_id;
    uint64_t apply_nonce;
} LxAiIdentity;

/**
 * 宿主事件，size 176 / align 8。
 */
typedef struct LxAiEvent {
    uint32_t size;
    uint32_t version;
    struct LxAiIdentity identity;
    uint32_t kind;
    uint32_t flags;
    uint64_t now_ms;
    LxBytes payload;
    uint64_t reserved0;
    uint64_t reserved1;
} LxAiEvent;

/**
 * 借用批次，size 152 / align 8；effects 为 native LxAiEffect 数组。
 */
typedef struct LxAiBatch {
    uint32_t size;
    uint32_t version;
    struct LxAiIdentity identity;
    uint32_t effect_count;
    uint32_t reserved0;
    LxBytes effects;
} LxAiBatch;

/**
 * 物理 Provider 返回，size 192 / align 8；proof 必须为空。
 */
typedef struct LxAiResult {
    uint32_t size;
    uint32_t version;
    struct LxAiIdentity identity;
    uint32_t status;
    uint32_t kind;
    uint64_t error_code;
    LxBytes payload;
    LxBytes proof;
    uint64_t reserved0;
    uint64_t reserved1;
} LxAiResult;

/**
 * 单个 effect，size 160 / align 8。
 */
typedef struct LxAiEffect {
    uint32_t size;
    uint32_t version;
    struct LxAiIdentity identity;
    uint32_t kind;
    uint32_t arg0;
    uint64_t arg1;
    LxBytes payload;
} LxAiEffect;

#ifdef __cplusplus
extern "C" {
#endif // __cplusplus

/**
 * `lx_host_ai_process`：处理一条 Track B/C 事件，发布一个 borrowed batch。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`event` 是合法
 * `LxAiEvent`；`out_batch` 指向可写的 `*const LxAiBatch`。
 */
LxStatus lx_host_ai_process(lx_host *host,
                            const struct LxAiEvent *event,
                            const struct LxAiBatch **out_batch);

/**
 * `lx_host_select_candidate_v2`：按本地 trusted mapping 解析 L2 展示目标并走真实 Engine 选择。
 * # Safety
 * `host`、`event` 和 `out_frame` 遵守同其他 ABI 入口的句柄、借用和可写指针契约。
 */
LxStatus lx_host_select_candidate_v2(lx_host *host,
                                     const struct LxAiEvent *event,
                                     LxFrame *out_frame);

/**
 * `lx_host_select_l2_candidate`：选择一枚已发布 L2 token 并上屏（普通候选提交，
 * 不要求 L3 原子替换回执）。`expected_generation` 陈旧、与 mixed_v2/已安装展示排序
 * 互斥、或 overlay 不持有该 token（未知/过期/已消费）→ `STALE_RESULT`，且不提交、
 * 不学习、不改变状态。成功时 `*out` 为 host 借用帧，`commit` 即实际上屏字节。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out` 指向可写
 * `*const LxFrame`。
 */
LxStatus lx_host_select_l2_candidate(lx_host *host,
                                     uint64_t token_id,
                                     uint64_t expected_generation,
                                     const struct LxFrame **out);

/** 读取 promoted L2 视图（本地策略放行才存在）。`*out_token_id==0` 表示无 L2 token
 *（promotion 移动既有 L1 候选）；`*out_l1_index==UINT32_MAX` 表示非既有 L1 候选。
 *  generation 陈旧返回 STALE_RESULT 并把出参写成哨兵值。 */
LxStatus lx_host_promoted_l2(lx_host *host, uint64_t expected_generation,
                             uint64_t *out_token_id, uint32_t *out_l1_index);

/** 上报 UI 首行候选条数（纯展示度量，用于 L2 首行去重与 promotion 定位）。
 *  generation 陈旧 → STALE_RESULT；count==0 或超过当前 L1 可见候选总数 →
 *  INVALID_ARGUMENT。成功不改变 generation、不重排候选、不触碰组合状态；
 *  旧的 L2 overlay/token/decision 会因度量过期被安全丢弃（不取消在途请求）。 */
LxStatus lx_host_set_first_row_count(lx_host *host, uint64_t expected_generation,
                                     uint32_t first_row_count);


/**
 * `lx_host_display_pinyin`：取当前 generation 的展示拼音（remaining keys 标准拼音，
 * UTF-8、无空格），owned 借用缓冲，`LxPreedit` 与既有结构体布局不变。
 * `expected_generation` 陈旧 → `STALE_RESULT` 且不返回旧文本；空串时 `len=0`、
 * `ptr=NULL` 并返回 `OK`。`out->ptr` 有效期至下一次同 host 调用。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_display_pinyin(lx_host *host,
                                uint64_t expected_generation,
                                LxBytes *out);

/**
 * `lx_host_l2_promotion_readiness`：读取 L2 promotion 执行链的 readiness（冻结 wire，
 * `[u32 schema=3][u32 kind=29]` + `u32 flags, u32 rejection, u32 dimension, u32 reserved,
 * u64 frame_generation, u64 display_revision, u64 stable_id, u32 target_kind, u32 target_flags,
 * u64 target_ref`，共 48 字节起）。`rejection != 0` 的 pending **不可**应用；
 * `rejection` 是 `PromotionRejection::code()`，`dimension` 是 `RiskDimension::code()`。
 * `target_kind`：0=无、1=L1(base_index)、2=L2Token(token_id)。只读：不改候选、不改
 * generation、不授予执行权。失败时 `out` 保持空。`out->ptr` 有效期至下一次同 host 调用。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_l2_promotion_readiness(lx_host *host,
                                       uint64_t expected_generation,
                                       LxBytes *out);

/**
 * `lx_host_apply_l2_promotion`：应用一个已授予的 promotion，安装统一展示投影表并发布
 * 投影后的帧。**每输入最多一次**；apply 不推进 input generation，因此同一 generation 的
 * 旧 payload 由 `display_revision` + `stable_id` 拒绝。`expected_generation` /
 * `display_revision` / `stable_id` 任一不匹配、或导航已冻结、或超时、或与 legacy
 * mixed_v2/已安装排序冲突 → `STALE_RESULT` 且零副作用（不安装、不消费、不发布）。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out_frame` 指向可写
 * `*const LxFrame`（失败时写 NULL）。
 */
LxStatus lx_host_apply_l2_promotion(lx_host *host,
                                   uint64_t expected_generation,
                                   uint64_t display_revision,
                                   uint64_t stable_id,
                                   const struct LxFrame **out_frame);

/**
 * `lx_host_l2_promotion_snapshot`：读取已安装投影的 owned snapshot（冻结 wire，
 * `[u32 schema=3][u32 kind=30]`），含完整槽位映射、`display_revision`、`promoted_stable_id`
 * 与完整原始 L2 stamp 身份头；只读，不授予执行权。无投影 → `STALE_RESULT`。
 * `out->ptr` 有效期至下一次同 host 调用。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_l2_promotion_snapshot(lx_host *host,
                                      uint64_t expected_generation,
                                      LxBytes *out);

/**
 * `lx_host_select_l2_promotion_target`：按 `(display_revision, stable_id)` 选择投影槽位
 * 并上屏。首槽可能是 L1 既有候选（正常 Select，学习层照常）或已注册 L2 token（一次性
 * 提交、不学习）。`display_revision`/`stable_id` 陈旧、或 projection 已清、或与 legacy
 * 排序冲突 → `STALE_RESULT` 且零副作用。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out_frame` 指向可写
 * `*const LxFrame`（失败时写 NULL）。
 */
LxStatus lx_host_select_l2_promotion_target(lx_host *host,
                                            uint64_t expected_generation,
                                            uint64_t display_revision,
                                            uint64_t stable_id,
                                            const struct LxFrame **out_frame);

/**
 * `lx_host_ai_deliver`：收一条物理 Provider 返回，发布一个 borrowed batch。
 * # Safety
 * 同上；`now_ms` 由宿主单调时钟注入（spec：时间由宿主注入）。
 */
LxStatus lx_host_ai_deliver(lx_host *host,
                            const struct LxAiResult *result,
                            uint64_t now_ms,
                            const struct LxAiBatch **out_batch);

/**
 * `lx_host_ai_snapshot`：入口先使上一次 borrowed batch 失效，因此恒返回 effect 为空、
 * 仅携带最近一次 process/deliver identity 的 batch header；effect 只经
 * `lx_host_ai_process` / `lx_host_ai_deliver` 的返回 batch 交付。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out_batch` 指向可写
 * `*const LxAiBatch`。
 */
LxStatus lx_host_ai_snapshot(lx_host *host,
                             const struct LxAiBatch **out_batch);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  /* LINGXI_TRACK_B_AI_H */
