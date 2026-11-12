#ifndef HYMT_BRIDGE_H
#define HYMT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque handle to llama context
typedef struct hymt_context hymt_context_t;

// Error codes
typedef enum {
    HYMT_OK = 0,
    HYMT_ERROR_INVALID_ARGS = -1,
    HYMT_ERROR_MODEL_LOAD = -2,
    HYMT_ERROR_OUT_OF_MEMORY = -3,
    HYMT_ERROR_TOKENIZE = -4,
    HYMT_ERROR_DECODE = -5,
    HYMT_ERROR_CANCELLED = -6,
    HYMT_ERROR_UNKNOWN = -99
} hymt_error_t;

// Model loading parameters
typedef struct {
    const char* model_path;
    int n_ctx;           // context size (default: 4096)
    int n_threads;       // number of threads (default: 0 = auto)
    bool use_mmap;       // use mmap for loading (default: true)
    bool use_mlock;      // use mlock to keep model in RAM (default: false)
} hymt_load_params_t;

// Translation parameters
typedef struct {
    const char* source_text;
    const char* target_language;  // ISO 639-1 code: "en", "zh", etc.
    bool source_is_chinese;       // true if translating from Chinese
    uint64_t request_id;          // for cancellation tracking
    int max_tokens;               // max output tokens (default: 512)
    float temperature;            // sampling temperature (default: 0.3)
} hymt_translate_params_t;

// Cancellation callback - called periodically during translation
// Return true to cancel translation
typedef bool (*hymt_cancel_callback_t)(uint64_t request_id, void* user_data);

/**
 * Initialize and load HunyuanMT model
 * @param params Model loading parameters
 * @param ctx_out Output context handle
 * @return HYMT_OK on success, error code otherwise
 */
hymt_error_t hymt_load_model(
    const hymt_load_params_t* params,
    hymt_context_t** ctx_out
);

/**
 * Translate text using loaded model
 * @param ctx Context handle from hymt_load_model
 * @param params Translation parameters
 * @param cancel_cb Cancellation callback (can be NULL)
 * @param cancel_data User data passed to cancel_cb
 * @param output_buffer Output buffer for translated text
 * @param output_size Size of output buffer
 * @return HYMT_OK on success, error code otherwise
 */
hymt_error_t hymt_translate(
    hymt_context_t* ctx,
    const hymt_translate_params_t* params,
    hymt_cancel_callback_t cancel_cb,
    void* cancel_data,
    char* output_buffer,
    size_t output_size
);

/**
 * Unload model and free context
 * @param ctx Context handle to free
 */
void hymt_free_context(hymt_context_t* ctx);

/**
 * Get error message for error code
 * @param error Error code
 * @return Human-readable error message
 */
const char* hymt_error_string(hymt_error_t error);

/**
 * Get library version string
 * @return Version string
 */
const char* hymt_version(void);

#ifdef __cplusplus
}
#endif

#endif // HYMT_BRIDGE_H
