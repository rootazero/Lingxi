/* Compile with: clang -fsyntax-only core/crates/ffi/tests/headers.c
 * Track B includes Track A and must not redefine its types. */
#include "../include/lingxi_track_b_ai.h"

static LxStatus (*process_intent)(lx_host *, const LxEvent *, uint32_t, const LxFrame **) =
    lx_host_process_with_selection_intent;
static LxStatus (*select_intent)(lx_host *, const struct LxAiEvent *, uint32_t, const LxFrame **) =
    lx_host_select_candidate_v2_with_intent;
static LxStatus (*threshold)(lx_host *, uint32_t) = lx_host_set_selection_threshold;
