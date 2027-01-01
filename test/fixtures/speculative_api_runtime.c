#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

// Synthetic export sets test binding behavior; they are not a runtime-version handshake.
// The test passes Dart's generated size. These large structs use indirect
// passing/return on the supported host ABIs; none of their fields is read.
typedef struct { uint64_t words[CONTEXT_PARAMS_SIZE / 8]; } context_params;
typedef struct {
    int32_t n_tokens;
    int32_t *token;
    float *embd;
    int32_t *pos;
    int32_t *n_seq_id;
    int32_t **seq_id;
    int8_t *logits;
} batch;
static int calls[13];

typedef struct { int32_t token; float bias; } logit_bias;
typedef struct {
    const char *type_names;
    uint32_t type_mask;
} speculative_params_prefix;
static logit_bias recorded_bias[3];
static int32_t recorded_count;
static bool recorded_ignore_eos;

EXPORT int32_t fixture_bias_count(void) { return recorded_count; }
EXPORT bool fixture_ignore_eos(void) { return recorded_ignore_eos; }
EXPORT int32_t fixture_bias_token(int32_t index) { return recorded_bias[index].token; }
EXPORT float fixture_bias_value(int32_t index) { return recorded_bias[index].bias; }
EXPORT const char *llama_dart_build_identity(void) {
    return "llamadart-native-build/1;llama.cpp=f1abd29bce8675f9c57a8d970e8a520b37f87b2a;";
}
static void require_null(void *pointer) { if (pointer) abort(); }
static void require_named_strategy(const speculative_params_prefix *params) {
    if (params && (params->type_mask != 0 || !params->type_names ||
                   strcmp(params->type_names, "ngram-simple") != 0)) abort();
}
EXPORT int fixture_context_params_size(void) { return sizeof(context_params); }
EXPORT int fixture_batch_size(void) { return sizeof(batch); }
EXPORT int fixture_call_count(int index) { return calls[index]; }
EXPORT context_params llama_context_default_params(void) {
    context_params result = {0};
    return result;
}
EXPORT void *llama_dart_speculative_init(void *model, void *draft, void *context,
                                        context_params params, void *config) {
    require_null(model); require_null(draft); require_null(context);
    require_named_strategy(config);
    calls[config ? 10 : 0]++;
    return NULL;
}
#ifdef EXPORT_INIT_EXT
EXPORT void *llama_dart_speculative_init_ext(void *model, void *draft, void *context,
                                            context_params params, void *config,
                                            const logit_bias *biases, int32_t count,
                                            bool ignore_eos) {
    require_null(model); require_null(draft); require_null(context);
    require_named_strategy(config);
    if (!config) {
        if (biases || count != 0 || ignore_eos) abort();
        calls[11]++;
        return NULL;
    }
    if (count < 0 || count > 3 || (count > 0 && !biases)) abort();
    calls[12]++;
    recorded_count = count;
    recorded_ignore_eos = ignore_eos;
    for (int32_t i = 0; i < count; i++) recorded_bias[i] = biases[i];
    return NULL;
}
#endif
EXPORT void llama_dart_speculative_free(void *session) { require_null(session); calls[1]++; }
EXPORT void *llama_dart_speculative_get_draft_context(void *session) {
    require_null(session); calls[2]++; return NULL;
}
EXPORT bool llama_dart_speculative_begin(void *session, int32_t seq, void *prompt, int32_t count) {
    require_null(session); require_null(prompt); calls[3]++; return false;
}
#ifndef OMIT_PROCESS_BATCH
EXPORT bool llama_dart_speculative_process_batch(void *session, batch value) {
    require_null(session); calls[4]++; return false;
}
#endif
EXPORT int32_t llama_dart_speculative_draft(void *session, int32_t seq, int32_t past,
                                          int32_t last, void *prompt, int32_t count,
                                          int32_t maximum, void *output, int32_t capacity) {
    require_null(session); require_null(prompt); require_null(output); calls[5]++; return -1;
}
EXPORT void llama_dart_speculative_accept(void *session, int32_t seq, uint16_t count) {
    require_null(session); calls[6]++;
}
EXPORT int32_t llama_dart_sampler_sample_and_accept_n(void *sampler, void *context,
                                                     void *draft, int32_t draft_count,
                                                     void *indices, int32_t index_count,
                                                     void *output, int32_t capacity) {
    require_null(sampler); require_null(context); require_null(draft);
    require_null(indices); require_null(output); calls[7]++; return -1;
}
#ifdef RETAIN_LEGACY_QUERIES
EXPORT bool llama_dart_speculative_need_embd(void *session) { require_null(session); calls[8]++; return false; }
#endif
EXPORT bool llama_dart_speculative_need_embd_nextn(void *session) { require_null(session); calls[9]++; return false; }
