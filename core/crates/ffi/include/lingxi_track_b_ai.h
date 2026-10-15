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
