// Stand-ins for three functions that llama.cpp's common/common.cpp references but the chat engine never calls.
// common.cpp is needed for its string and tokenizer helpers; these three are used only by its model-loading
// path (common_init_from_params) and live in fit.cpp and speculative.cpp, which would pull in the n-gram
// caches, the speculative decoders and more. They abort if anything ever reaches them.
#include "common.h"
#include "fit.h"
#include "speculative.h"

#include <cstdlib>

common_params_fit_status common_fit_params(const char *, llama_model_params *, llama_context_params *, float *,
                                           llama_model_tensor_buft_override *, size_t *, uint32_t,
                                           const common_fit_extra_model *, ggml_log_level) {
    abort();
}

void common_memory_breakdown_print(const llama_context *) {
    abort();
}

common_params common_base_params_to_speculative(const common_params &) {
    abort();
}
