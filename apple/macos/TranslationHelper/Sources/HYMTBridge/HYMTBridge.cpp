#include "HYMTBridge.h"
#include "llama.h"
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static std::atomic<uint64_t> epoch{0};
static llama_model *model = nullptr;
static llama_context *context = nullptr;
static std::string loaded_path;
static uint64_t active_epoch = 0;
static bool initialized = false;

extern "C" uint64_t hymt_cancel() { return ++epoch; }
extern "C" uint64_t hymt_epoch() { return epoch.load(); }
static bool aborted(void *) { return epoch.load() != active_epoch; }
static bool loading(float, void *) { return !aborted(nullptr); }
static void discard_log(enum ggml_log_level, const char *, void *) {}

extern "C" void hymt_unload() {
    if (context) llama_free(context);
    if (model) llama_model_free(model);
    context = nullptr;
    model = nullptr;
    loaded_path.clear();
}

extern "C" int hymt_load(const char *path, uint64_t expected) {
    active_epoch = expected;
    if (aborted(nullptr)) return 1;
    if (context && loaded_path == path) return 0;
    hymt_unload();
    if (!initialized) {
        llama_log_set(discard_log, nullptr);
        llama_backend_init();
        initialized = true;
    }
    auto mp = llama_model_default_params();
    mp.n_gpu_layers = 0;
    mp.progress_callback = loading;
    model = llama_model_load_from_file(path, mp);
    if (!model || aborted(nullptr)) { hymt_unload(); return 2; }
    char architecture[128] = {};
    llama_model_meta_val_str(model, "general.architecture", architecture, sizeof(architecture));
    if (std::strcmp(architecture, "hunyuan-dense") != 0) { hymt_unload(); return 3; }
    auto cp = llama_context_default_params();
    cp.n_ctx = 16384;
    cp.n_batch = 256;
    cp.n_ubatch = 256;
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    cp.abort_callback = aborted;
    context = llama_init_from_model(model, cp);
    if (!context) { hymt_unload(); return 4; }
    loaded_path = path;
    return 0;
}

extern "C" char *hymt_translate(const char *prompt, uint64_t expected) {
    active_epoch = expected;
    if (!context || aborted(nullptr)) return nullptr;
    llama_memory_clear(llama_get_memory(context), true);
    const auto vocab = llama_model_get_vocab(model);
    const auto length = static_cast<int32_t>(std::strlen(prompt));
    int32_t count = llama_tokenize(vocab, prompt, length, nullptr, 0, true, true);
    if (count >= 0 || count < -12000) return nullptr;
    const int32_t capacity = -count;
    std::vector<llama_token> tokens(capacity);
    count = llama_tokenize(vocab, prompt, length, tokens.data(), capacity, true, true);
    if (count <= 0) return nullptr;
    for (int32_t offset = 0; offset < count; offset += 256) {
        if (aborted(nullptr)) return nullptr;
        auto batch = llama_batch_get_one(tokens.data() + offset, std::min(256, count - offset));
        if (llama_decode(context, batch) != 0) return nullptr;
    }
    auto sampler = llama_sampler_init_greedy();
    std::string output;
    bool complete = false;
    for (int i = 0; i < 4096 && !aborted(nullptr); ++i) {
        auto token = llama_sampler_sample(sampler, context, -1);
        if (llama_vocab_is_eog(vocab, token)) { complete = true; break; }
        char buffer[1024];
        int n = llama_token_to_piece(vocab, token, buffer, sizeof(buffer), 0, false);
        if (n < 0 || output.size() + n > 65536) break;
        output.append(buffer, n);
        auto batch = llama_batch_get_one(&token, 1);
        if (llama_decode(context, batch) != 0) break;
    }
    llama_sampler_free(sampler);
    llama_memory_clear(llama_get_memory(context), true);
    if (!complete || output.empty() || aborted(nullptr)) return nullptr;
    return ::strdup(output.c_str());
}
extern "C" void hymt_release_text(char *text) { std::free(text); }
