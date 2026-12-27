// Cortex on-device inference bridge.
//
// A thin, flat C ABI over llama.cpp so the Dart layer can drive local
// generation through dart:ffi without mirroring any C++ structs.
//
// Concurrency contract: exactly one model/context may be live at a time and
// every entry point is called from the single Flutter UI isolate. The Dart
// wrapper serialises calls, so no locking is done here.

#include <jni.h>
#include <android/log.h>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "llama.h"

#define CORTEX_LOG_TAG "CortexLlama"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, CORTEX_LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, CORTEX_LOG_TAG, __VA_ARGS__)

#define CORTEX_EXPORT extern "C" __attribute__((visibility("default")))

namespace {

/// Rolling error buffer returned by cortex_last_error().
char g_last_error[1024] = {0};

/// Set once llama_backend_init has run; the backend registry is process-global.
bool g_backend_ready = false;

llama_model* g_model = nullptr;
llama_context* g_ctx = nullptr;
const llama_vocab* g_vocab = nullptr;

/// Tokens already fed into the current context, used to report progress and
/// to keep the caller inside the context window.
int32_t g_n_past = 0;

void set_error(const char* message) {
    if (message == nullptr) {
        g_last_error[0] = '\0';
        return;
    }
    strncpy(g_last_error, message, sizeof(g_last_error) - 1);
    g_last_error[sizeof(g_last_error) - 1] = '\0';
}

void set_error(const std::string& message) { set_error(message.c_str()); }

/// Decodes `n_tokens` in n_batch-sized chunks.
/// Returns 0 on success or llama_decode's negative code on failure.
int32_t decode_tokens(llama_context* ctx, const llama_token* tokens, int32_t n_tokens, int32_t n_batch) {
    if (n_tokens <= 0) return 0;
    for (int32_t offset = 0; offset < n_tokens; offset += n_batch) {
        const int32_t chunk = (n_tokens - offset) < n_batch ? (n_tokens - offset) : n_batch;
        llama_batch batch = llama_batch_get_one(const_cast<llama_token*>(tokens + offset), chunk);
        const int32_t rc = llama_decode(ctx, batch);
        if (rc != 0) return rc;
    }
    return 0;
}

}  // namespace

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

/// Initialises the GGML/llama backend. Idempotent.
CORTEX_EXPORT int32_t cortex_init(void) {
    if (g_backend_ready) return 0;
    llama_backend_init();
    g_backend_ready = true;
    set_error(nullptr);
    LOGI("cortex_init: backend ready");
    return 0;
}

/// Releases the backend registry (does not unload a model).
CORTEX_EXPORT void cortex_shutdown(void) {
    if (!g_backend_ready) return;
    llama_backend_free();
    g_backend_ready = false;
}

// ---------------------------------------------------------------------------
// Model / context
// ---------------------------------------------------------------------------

/// Forward declaration: cortex_load_model resets any live model before loading,
/// but the definition sits further down this file.
CORTEX_EXPORT void cortex_unload_model(void);

/// Loads a GGUF model and creates an inference context.
///
/// Returns 0 on success, or a negative code:
///   -1 model file missing or unreadable
///   -2 llama_model_load_from_file failed (corrupt download / unsupported arch)
///   -3 context allocation failed (usually out of RAM)
CORTEX_EXPORT int32_t cortex_load_model(const char* path, int32_t n_ctx, int32_t n_threads, int32_t n_gpu_layers) {
    cortex_unload_model();
    set_error(nullptr);

    if (path == nullptr || path[0] == '\0') {
        set_error("Model path is empty.");
        return -1;
    }

    // Fail fast with a precise message instead of a generic llama.cpp failure
    // for a file the app already knows is absent.
    FILE* probe = fopen(path, "rb");
    if (probe == nullptr) {
        set_error(std::string("Model file not found: ") + path);
        return -1;
    }
    fclose(probe);

    if (!g_backend_ready) cortex_init();

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = n_gpu_layers;
    mparams.vocab_only = false;
    // mmap keeps the GGUF demand-paged instead of copying the whole file into
    // RAM; mlock is deliberately left off because pinning a multi-GB model
    // would fight the OS low-memory killer on a phone.
    mparams.load_mode = LLAMA_LOAD_MODE_MMAP;

    g_model = llama_model_load_from_file(path, mparams);
    if (g_model == nullptr) {
        set_error(std::string("Failed to load GGUF model (unsupported architecture, "
                              "truncated download, or not enough memory): ") + path);
        return -2;
    }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = n_ctx > 0 ? static_cast<uint32_t>(n_ctx) : 0;
    // 512-token batches keep peak memory modest on phones while still giving
    // reasonable prompt-prefill throughput.
    cparams.n_batch = 512;
    cparams.n_threads = n_threads > 0 ? n_threads : 4;
    cparams.n_threads_batch = cparams.n_threads;

    g_ctx = llama_init_from_model(g_model, cparams);
    if (g_ctx == nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
        set_error("Not enough memory to create the inference context. Close other "
                  "apps or choose a smaller model.");
        return -3;
    }

    g_vocab = llama_model_get_vocab(g_model);
    g_n_past = 0;
    LOGI("cortex_load_model: loaded n_ctx=%d threads=%d", n_ctx, n_threads);
    return 0;
}

/// Frees the context and model. Safe to call when nothing is loaded.
CORTEX_EXPORT void cortex_unload_model(void) {
    if (g_ctx != nullptr) {
        llama_free(g_ctx);
        g_ctx = nullptr;
    }
    if (g_model != nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    g_vocab = nullptr;
    g_n_past = 0;
}

/// 1 when a model is loaded and ready.
CORTEX_EXPORT int32_t cortex_is_loaded(void) {
    return (g_model != nullptr && g_ctx != nullptr && g_vocab != nullptr) ? 1 : 0;
}

/// The model's trained context size, or 0 when nothing is loaded.
CORTEX_EXPORT int32_t cortex_model_n_ctx_train(void) {
    return g_model == nullptr ? 0 : llama_model_n_ctx_train(g_model);
}

/// The context window allocated for this session.
CORTEX_EXPORT int32_t cortex_context_n_ctx(void) {
    return g_ctx == nullptr ? 0 : static_cast<int32_t>(llama_n_ctx(g_ctx));
}

/// Vocabulary size, or 0 when nothing is loaded.
CORTEX_EXPORT int32_t cortex_vocab_size(void) {
    return g_vocab == nullptr ? 0 : llama_vocab_n_tokens(g_vocab);
}

/// Converts one sampled token into its UTF-8 byte piece.
///
/// The Dart FFI layer deliberately sees only this flat bridge function; it
/// never receives a llama_vocab pointer or any llama.cpp C++ object. The
/// bundled libcortex_llama.so must therefore export this symbol.
CORTEX_EXPORT int32_t cortex_token_to_piece(int32_t token, unsigned char* out_buf, int32_t buf_len) {
    if (g_vocab == nullptr || out_buf == nullptr || buf_len <= 0) return -1;
    return llama_token_to_piece(
        g_vocab,
        static_cast<llama_token>(token),
        reinterpret_cast<char*>(out_buf),
        buf_len,
        /*lstrip=*/0,
        /*special=*/false);
}

// ---------------------------------------------------------------------------
// Chat template
// ---------------------------------------------------------------------------

/// Wraps a system + user turn in the model's own chat template.
///
/// Uses llama_chat_apply_template when the GGUF carries a template, otherwise
/// falls back to ChatML — which every family in the catalogue understands.
/// Returns the byte count written (always < buf_len).
CORTEX_EXPORT int32_t cortex_format_chat(const char* system_prompt, const char* user_message, char* out_buf, int32_t buf_len) {
    if (out_buf == nullptr || buf_len <= 0) return -1;
    out_buf[0] = '\0';

    const std::string system_text = system_prompt != nullptr ? system_prompt : "";
    const std::string user_text = user_message != nullptr ? user_message : "";

    if (g_model != nullptr) {
        const char* tmpl = llama_model_chat_template(g_model, nullptr);
        if (tmpl != nullptr) {
            std::vector<llama_chat_message> messages;
            if (!system_text.empty()) messages.push_back({"system", system_text.c_str()});
            messages.push_back({"user", user_text.c_str()});

            const int32_t written = llama_chat_apply_template(
                tmpl, messages.data(), messages.size(), /*add_ass=*/true, out_buf, buf_len);
            if (written > 0 && written < buf_len) return written;
        }
    }

    std::string built;
    if (!system_text.empty()) {
        built += "<|im_start|>system\n" + system_text + "<|im_end|>\n";
    }
    built += "<|im_start|>user\n" + user_text + "<|im_end|>\n<|im_start|>assistant\n";

    const int32_t cap = buf_len - 1;
    const int32_t copy_len =
        static_cast<int32_t>(built.size()) < cap ? static_cast<int32_t>(built.size()) : cap;
    memcpy(out_buf, built.data(), static_cast<size_t>(copy_len));
    out_buf[copy_len] = '\0';
    return copy_len;
}

// ---------------------------------------------------------------------------
// Generation
// ---------------------------------------------------------------------------

/// Clears the KV cache so a new conversation starts from an empty context.
CORTEX_EXPORT void cortex_reset_context(void) {
    if (g_ctx == nullptr) return;
    llama_memory_clear(llama_get_memory(g_ctx), /*data=*/true);
    g_n_past = 0;
}

/// Tokenises and evaluates a prompt, keeping the tail inside the context window.
/// Returns the number of tokens evaluated, or a negative code on failure.
CORTEX_EXPORT int32_t cortex_ingest_prompt(const char* prompt) {
    if (g_ctx == nullptr || g_vocab == nullptr || prompt == nullptr) return -1;

    const int32_t text_len = static_cast<int32_t>(strlen(prompt));

    // A NULL buffer makes llama_tokenize report the required capacity.
    int32_t n_needed = llama_tokenize(g_vocab, prompt, text_len, nullptr, 0,
                                      /*add_special=*/true, /*parse_special=*/true);
    if (n_needed < 0) n_needed = -n_needed;
    if (n_needed <= 0) return -2;

    std::vector<llama_token> tokens(static_cast<size_t>(n_needed));
    int32_t n_tokens = llama_tokenize(g_vocab, prompt, text_len, tokens.data(), n_needed,
                                      /*add_special=*/true, /*parse_special=*/true);
    if (n_tokens < 0) n_tokens = -n_tokens;
    if (n_tokens <= 0) return -3;
    tokens.resize(static_cast<size_t>(n_tokens));

    // Keep 64 slots free for the reply; without this a long prompt overflows
    // and llama_decode fails with "could not find a KV slot".
    const int32_t n_ctx = static_cast<int32_t>(llama_n_ctx(g_ctx));
    const int32_t budget = n_ctx > 128 ? n_ctx - 64 : n_ctx;

    if (n_tokens > budget) {
        const int32_t drop = n_tokens - budget;
        tokens.erase(tokens.begin(), tokens.begin() + drop);
        const llama_token bos = llama_vocab_bos(g_vocab);
        if (bos != LLAMA_TOKEN_NULL) tokens.insert(tokens.begin(), bos);
        n_tokens = static_cast<int32_t>(tokens.size());
    }

    llama_memory_clear(llama_get_memory(g_ctx), /*data=*/true);

    const int32_t rc = decode_tokens(g_ctx, tokens.data(), n_tokens, /*n_batch=*/512);
    if (rc != 0) {
        LOGE("cortex_ingest_prompt: llama_decode failed rc=%d", rc);
        // llama_decode warnings are positive; Dart reads >= 0 as success.
        return rc < 0 ? rc : -4;
    }

    g_n_past = n_tokens;
    return n_tokens;
}

/// Samples one token from the logits of the last decode.
/// temperature <= 0 selects greedy decoding.
CORTEX_EXPORT int32_t cortex_sample_next(float temperature, int32_t top_k, float top_p, int32_t seed) {
    if (g_ctx == nullptr) return -1;

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sparams.no_perf = true;
    llama_sampler* chain = llama_sampler_chain_init(sparams);
    if (chain == nullptr) return -2;

    if (temperature <= 0.0f) {
        llama_sampler_chain_add(chain, llama_sampler_init_greedy());
    } else {
        if (top_k > 0) llama_sampler_chain_add(chain, llama_sampler_init_top_k(top_k));
        if (top_p > 0.0f && top_p < 1.0f) {
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(top_p, 1));
        }
        llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature));
        const uint32_t s = seed >= 0 ? static_cast<uint32_t>(seed) : LLAMA_DEFAULT_SEED;
        llama_sampler_chain_add(chain, llama_sampler_init_dist(s));
    }

    const llama_token id = llama_sampler_sample(chain, g_ctx, -1);
    llama_sampler_accept(chain, id);
    llama_sampler_free(chain);
    return static_cast<int32_t>(id);
}

/// Feeds a sampled token back so the next decode extends the sequence.
/// Non-zero means llama_decode refused (usually the context window is full).
CORTEX_EXPORT int32_t cortex_accept_token(int32_t token) {
    if (g_ctx == nullptr) return -1;
    llama_token tok = static_cast<llama_token>(token);
    llama_batch batch = llama_batch_get_one(&tok, 1);
    const int32_t rc = llama_decode(g_ctx, batch);
    if (rc != 0) {
        LOGE("cortex_accept_token: llama_decode failed rc=%d", rc);
        return rc;
    }
    g_n_past += 1;
    return 0;
}

/// 1 when the token ends generation (EOS or any other EOG token).
CORTEX_EXPORT int32_t cortex_is_eog(int32_t token) {
    if (g_vocab == nullptr) return 0;
    return llama_vocab_is_eog(g_vocab, static_cast<llama_token>(token)) ? 1 : 0;
}

/// Total tokens currently held in the context, including the prompt.
CORTEX_EXPORT int32_t cortex_n_past(void) { return g_n_past; }

// ---------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------

/// The most recent error message. Owned by this library.
CORTEX_EXPORT const char* cortex_last_error(void) { return g_last_error; }

/// llama.cpp / backend description, shown in the Model Library footer.
CORTEX_EXPORT const char* cortex_backend_info(void) {
    static std::string info = "llama.cpp CPU backend (arm64-v8a, NEON)";
    return info.c_str();
}
