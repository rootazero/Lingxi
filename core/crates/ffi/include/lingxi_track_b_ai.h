/* lingxi_track_b_ai.h — 由 cbindgen 生成，请勿手写。 */

#ifndef LINGXI_TRACK_B_AI_H
#define LINGXI_TRACK_B_AI_H

/* 自动生成，请勿手改。运行 cbindgen 重新生成。 */

#include "lingxi_track_a.h"

#define LX_AI_INPUT_VERSION 1

#define LX_AI_INPUT_KEY_INPUT 1

#define LX_AI_INPUT_DELETE 2

#define LX_AI_L2_UNAVAILABLE 0

#define LX_AI_L2_DISPATCHED 1

#define LX_AI_L2_IN_FLIGHT 2

#define LX_AI_L2_DISPLAYED 3

/**
 * Version 1 public L2 input boundary. The host supplies the copied L1 frame context;
 * Core derives the TrackBC input identity from accepted state and stamps candidate revision.
 * Empty effects can mean accepted disabled/secure input. Only successful publication
 * spends the observed frame; refusal leaves it retryable. L1/Engine/TrackBC counters
 * are independent. This entry does not synthesize legacy-v1 request-only revisions;
 * a v1-configured wake alone does not guarantee a dispatchable RankRequest. Windows
 * dispatch uses the existing versioned config (event 21) and Engine registration path.
 */
typedef struct LxAiInput {
    uint32_t size;
    uint32_t version;
    uint32_t kind;
    uint32_t arg0;
    uint64_t session_id;
    uint64_t client_token;
    uint64_t activation_token;
    uint64_t input_epoch;
    uint64_t observed_frame_generation;
    uint64_t now_ms;
} LxAiInput;

/**
 * Local identity stamp, size 120 / align 8; not an LE payload.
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
 * Acknowledge the most recent canonical Engine output; no host text crosses this boundary.
 * # Safety
 * `host` must be null or a live keyboard handle, serialized with other calls.
 */
LxStatus lx_host_observe_expression_output(lx_host *host,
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
LxStatus lx_host_clear_expression_memory(lx_host *host);

/**
 * `lx_host_ai_process_input`: admit one copied L1 KeyInput/Delete mutation.
 * Core derives the TrackBC generation and candidate revision, then publishes the
 * same borrowed batch as `lx_host_ai_process`.
 * # Safety
 * `host` is a live handle; `input` is readable for this call; `out_batch` is writable.
 */
LxStatus lx_host_ai_process_input(lx_host *host,
                                  const struct LxAiInput *input,
                                  const struct LxAiBatch **out_batch);

/**
 * Echo the current debounce RankWake identity, with monotonic time in ms.
 * On Ok, read LX_AI_L2_* from out_action and consume the usual borrowed batch.
 * A provider refusal echoes the issued request identity in Reset(ProviderFailure).
 * # Safety
 * The live handle is exclusively owned. Identity is a readable copy, and the
 * two non-overlapping output pointers are writable for this call.
 */
LxStatus lx_host_ai_manual_l2(lx_host *host,
                              const struct LxAiIdentity *identity,
                              uint64_t now_ms,
                              uint32_t *out_action,
                              const struct LxAiBatch **out_batch);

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
 * Select a trusted V2 target with action intent and return the host-owned borrowed frame.
 * # Safety
 * The live host, readable event/payload and writable output follow the normal host ABI contract.
 */
LxStatus lx_host_select_candidate_v2_with_intent(lx_host *host,
                                                 const struct LxAiEvent *event,
                                                 uint32_t intent,
                                                 const LxFrame **out_frame);

/** Finish the nonzero write token once with lx_host_finish_selection. */
LxStatus lx_host_select_candidate_v2_deferred(lx_host *host,
                                              const struct LxAiEvent *event,
                                              uint32_t intent,
                                              const LxFrame **out_frame,
                                              uint64_t *out_token);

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
LxStatus lx_host_select_l2_candidate(lx_host *host,
                                     uint64_t token_id,
                                     uint64_t expected_generation,
                                     const LxFrame **out);

/**
 * Select a published L2 token with explicit action intent, using the unchanged identity gates.
 * # Safety
 * The caller supplies a live serially owned host and a writable frame-pointer output.
 */
LxStatus lx_host_select_l2_candidate_with_intent(lx_host *host,
                                                 uint64_t token_id,
                                                 uint64_t expected_generation,
                                                 uint32_t intent,
                                                 const LxFrame **out);

/** Finish the nonzero write token once with lx_host_finish_selection. */
LxStatus lx_host_select_l2_candidate_deferred(lx_host *host,
                                              uint64_t token_id,
                                              uint64_t expected_generation,
                                              uint32_t intent,
                                              const LxFrame **out,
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
LxStatus lx_host_promoted_l2(lx_host *host,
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
LxStatus lx_host_set_first_row_count(lx_host *host,
                                     uint64_t expected_generation,
                                     uint32_t first_row_count);

/**
 * `lx_host_display_pinyin`：取当前 generation 的展示拼音（remaining keys 的标准
 * 拼音，UTF-8、无空格）。owned 借用缓冲，`LxPreedit` 与所有既有结构体布局不变。
 *
 * `expected_generation` 陈旧 → `STALE_RESULT` 且不返回旧文本；空串返回 `len=0`、
 * `ptr=null` 的 `Ok`。`out->ptr` 有效期与既有借用规范一致（下一次同 host 调用前）。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_display_pinyin(lx_host *host,
                                uint64_t expected_generation,
                                LxBytes *out);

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
LxStatus lx_host_l2_promotion_readiness(lx_host *host, uint64_t expected_generation, LxBytes *out);

/**
 * 应用一个已授予的 promotion：安装统一投影表并发布投影后的帧。
 *
 * 每输入**最多一次**；apply 不推进 input generation，因此同一 generation 的旧
 * payload 由 `display_revision` + `stable_id` 拒绝。任何校验失败 → `STALE_RESULT`
 * 且零副作用（不安装、不消费、不发布）。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
 */
LxStatus lx_host_apply_l2_promotion(lx_host *host,
                                    uint64_t expected_generation,
                                    uint64_t display_revision,
                                    uint64_t stable_id,
                                    const LxFrame **out_frame);

/**
 * 读取已安装投影的 owned snapshot（冻结 wire，kind = 30）：完整槽位映射 +
 * `display_revision` + 完整原 L2 stamp 身份。只读，不授予执行权。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
 */
LxStatus lx_host_l2_promotion_snapshot(lx_host *host, uint64_t expected_generation, LxBytes *out);

/**
 * 按 `(display_revision, stable_id)` 选择投影槽位并上屏。
 *
 * 与 `lx_host_select_l2_candidate` 的区别：这里选择的是**统一投影表**里的槽位，
 * 首槽可能是 L1 既有候选（正常 Select，学习层照常）或已注册的 L2 token（一次性
 * 提交、不学习）。只读 snapshot 不授予执行权：所有校验在本次调用内重跑。
 * # Safety
 * `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
 */
LxStatus lx_host_select_l2_promotion_target(lx_host *host,
                                            uint64_t expected_generation,
                                            uint64_t display_revision,
                                            uint64_t stable_id,
                                            const LxFrame **out_frame);

/**
 * Select a projection slot with action intent; display identity and token gates are unchanged.
 * # Safety
 * The caller supplies a live serially owned host and a writable frame-pointer output.
 */
LxStatus lx_host_select_l2_promotion_target_with_intent(lx_host *host,
                                                        uint64_t expected_generation,
                                                        uint64_t display_revision,
                                                        uint64_t stable_id,
                                                        uint32_t intent,
                                                        const LxFrame **out_frame);

/** Finish the nonzero write token once with lx_host_finish_selection. */
LxStatus lx_host_select_l2_promotion_target_deferred(lx_host *host,
                                                     uint64_t expected_generation,
                                                     uint64_t display_revision,
                                                     uint64_t stable_id,
                                                     uint32_t intent,
                                                     const LxFrame **out_frame,
                                                     uint64_t *out_token);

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
LxStatus lx_host_create_with_domain(const LxHostConfig *config,
                                    LxBytes domain_path,
                                    lx_host **out_host);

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
LxStatus lx_host_reload_catalog(lx_host *host, LxBytes catalog_root);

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
LxStatus lx_host_can_accept_input_key(lx_host *host,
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
LxStatus lx_host_clear_personal_expressions(lx_host *host, const LxFrame **out_frame);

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
LxStatus lx_host_clear_learning_statistics(lx_host *host,
                                           const LxFrame **out_frame);

/**
 * Set the local statistics day key used by subsequent recording operations.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`] and not yet destroyed.
 */
LxStatus lx_host_set_statistics_day(lx_host *host, uint32_t day);

/**
 * Record an English candidate exposure for the supplied generation.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`]; `word` must
 * describe a valid UTF-8 byte slice for the duration of this call.
 */
LxStatus lx_host_record_english_exposure(lx_host *host, uint64_t generation, LxBytes word);

/**
 * Record text inserted by a direct host commit path.
 *
 * # Safety
 * `host` must be a live pointer returned by [`lx_host_create`]; `text` must
 * describe a valid UTF-8 byte slice for the duration of this call.
 */
LxStatus lx_host_record_text_commit(lx_host *host, LxBytes text, uint32_t kind);

/**
 * Apply validated runtime auxiliary settings and publish the resulting frame.
 *
 * # Safety
 * host is a live, exclusively used handle; config points to at least its size/version prefix,
 * and to the complete structure when size matches LxAuxiliaryConfig.
 */
LxStatus lx_host_set_auxiliary_config(lx_host *host, const LxAuxiliaryConfig *config);

/**
 * Preview a complete auxiliary table without changing any host state.
 *
 * # Safety
 * path bytes are readable for this call; out_stats points to writable LxAuxiliaryImportStats.
 */
LxStatus lx_auxiliary_inspect_table(LxBytes path, uint32_t rule, LxAuxiliaryImportStats *out_stats);

/**
 * Install a previously previewed table; a zero-length path unloads the optional table.
 * Parsing failure leaves the previously installed table and published frame unchanged.
 *
 * # Safety
 * host is live/exclusive; path is readable; out_stats points to writable stats.
 */
LxStatus lx_host_load_auxiliary_table(lx_host *host,
                                      LxBytes path,
                                      uint32_t rule,
                                      LxAuxiliaryImportStats *out_stats);

/**
 * Read only the metadata frozen with the expected published frame/window.
 * No candidate enumeration or buffer mutation occurs here.
 *
 * # Safety
 * host is live/exclusive; out_view points to writable LxAuxiliaryView. All returned bytes
 * are borrowed until the next mutable call on host and must be copied by the caller.
 */
LxStatus lx_host_auxiliary_view(lx_host *host,
                                uint64_t expected_generation,
                                LxAuxiliaryView *out_view);

/**
 * Read annotations for an owned candidate slice from the same frozen projection.
 *
 * # Safety
 * `host` must be live and exclusively accessed; `out_view` must be writable.
 * Copy all returned bytes before any mutable host call.
 */
LxStatus lx_host_auxiliary_slice(lx_host *host,
                                 uint64_t expected_generation,
                                 uint32_t start,
                                 uint32_t count,
                                 LxAuxiliaryView *out_view);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  /* LINGXI_TRACK_B_AI_H */
