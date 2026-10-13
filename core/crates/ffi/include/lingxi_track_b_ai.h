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
 * T3 占位入口，不处理事件、不暴露旧借用。
 * # Safety
 * 非 NULL 的 out_batch 必须有效、对齐、可写；host/event 本步不解引用。
 */
LxStatus lx_host_ai_process(lx_host *_host,
                            const struct LxAiEvent *_event,
                            const struct LxAiBatch **out_batch);

/**
 * T3 占位入口；now_ms 的真实推进属于 T4。
 * # Safety
 * 非 NULL 的 out_batch 必须有效、对齐、可写；host/result 本步不解引用。
 */
LxStatus lx_host_ai_deliver(lx_host *_host,
                            const struct LxAiResult *_result,
                            uint64_t _now_ms,
                            const struct LxAiBatch **out_batch);

/**
 * T3 占位入口，不返回成功的空快照。
 * # Safety
 * 非 NULL 的 out_batch 必须有效、对齐、可写；host 本步不解引用。
 */
LxStatus lx_host_ai_snapshot(lx_host *_host, const struct LxAiBatch **out_batch);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  /* LINGXI_TRACK_B_AI_H */
