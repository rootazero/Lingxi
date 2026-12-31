/* Compile with: clang -fsyntax-only core/crates/ffi/tests/headers.c
 * Track B includes Track A and must not redefine its types. */
#include "../include/lingxi_track_b_ai.h"

#if LX_AI_INPUT_VERSION != 1 || LX_AI_INPUT_KEY_INPUT != 1 || LX_AI_INPUT_DELETE != 2
#error "Missing or changed public input constants"
#endif

typedef char input_size_is_64[(sizeof(struct LxAiInput) == 64) ? 1 : -1];
static LxStatus (*process_input)(lx_host *, const struct LxAiInput *, const struct LxAiBatch **) =
    lx_host_ai_process_input;

static LxStatus (*process_intent)(lx_host *, const LxEvent *, uint32_t, const LxFrame **) =
    lx_host_process_with_selection_intent;
static LxStatus (*select_intent)(lx_host *, const struct LxAiEvent *, uint32_t, const LxFrame **) =
    lx_host_select_candidate_v2_with_intent;
static LxStatus (*threshold)(lx_host *, uint32_t) = lx_host_set_selection_threshold;
static LxStatus (*create_distribution)(const LxHostConfig *, const LxHostDistributionV1 *,
                                       lx_host **) = lx_host_create_v1;
static LxStatus (*reload_distribution)(lx_host *, const LxHostDistributionV1 *) = lx_host_reload_v1;
static LxStatus (*process_deferred)(lx_host *, const LxEvent *, uint32_t, const LxFrame **,
                                    uint64_t *) = lx_host_process_deferred;
static LxStatus (*utilities_deferred)(lx_host *, const uint8_t *, uint32_t,
                                      const struct LxUtilitiesFrameV1 **,
                                      uint64_t *) = lx_host_utilities_v1_deferred;
static LxStatus (*finish_selection)(lx_host *, uint64_t, uint32_t) = lx_host_finish_selection;
static LxStatus (*select_deferred)(lx_host *, const struct LxAiEvent *, uint32_t,
                                   const LxFrame **, uint64_t *) = lx_host_select_candidate_v2_deferred;
static LxStatus (*supplement_deferred)(lx_host *, uint64_t, uint64_t, uint32_t,
                                       const LxFrame **, uint64_t *) = lx_host_select_l2_candidate_deferred;
static LxStatus (*projection_deferred)(lx_host *, uint64_t, uint64_t, uint64_t, uint32_t,
                                      const LxFrame **, uint64_t *) = lx_host_select_l2_promotion_target_deferred;
static LxStatus (*wubi_deferred)(lx_host *, uint64_t, uint64_t, uint32_t, uint32_t,
                                 const LxFrame **, uint64_t *) = lx_host_select_wubi_checked_deferred;
