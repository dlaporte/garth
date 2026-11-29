// Mac check of the garth_chat bridge against a real GGUF (only the vocabulary and metadata are loaded).
//   Runtime/build.sh test
//   vendor/garthchat/test_chat <model.gguf> [tool-call output to parse] [thinking output to parse]
// The defaults for the two outputs are the Qwen-style XML call and "...</think>..." split.
#include "garth_chat.h"
#include "llama.h"

#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

static const char * MESSAGES =
    R"([{"role":"system","content":"You are Garth."},{"role":"user","content":"Hi"},)"
    R"({"role":"assistant","content":"Hello!"},{"role":"user","content":"Remind me to water the bonsai."}])";

static const char * TOOLS =
    R"([{"type":"function","function":{"name":"create_reminder","description":"Create a reminder",)"
    R"("parameters":{"type":"object","properties":{"title":{"type":"string","description":"What to remember"}},)"
    R"("required":["title"]}}}])";

static const char * TOOL_TURN =
    R"([{"role":"user","content":"Remind me to water the bonsai."},)"
    R"({"role":"assistant","content":"","reasoning_content":"Use the reminder tool.","tool_calls":[{"id":"call_1","type":"function",)"
    R"("function":{"name":"create_reminder","arguments":"{\"title\":\"Water the bonsai\"}"}}]},)"
    R"({"role":"tool","tool_call_id":"call_1","content":"Reminder created."}])";

static std::string show(const char * label, char * json) {
    const std::string out = json ? json : "(null)";
    printf("--- %s\n%s\n", label, out.c_str());
    garth_chat_string_free(json);
    return out;
}

static void parse_both(garth_chat * chat, const std::string & text) {
    show("parse (complete)", garth_chat_parse(chat, text.c_str(), false));
    const std::string part = text.substr(0, text.size() * 2 / 3);
    show("parse (partial, first two thirds)", garth_chat_parse(chat, part.c_str(), true));
}

// Feeds text to the grammar sampler token by token, as generation would.
static void feed(llama_sampler * g, const llama_vocab * vocab, const std::string & text) {
    std::vector<llama_token> toks(text.size() + 8);
    const int n = llama_tokenize(vocab, text.c_str(), (int32_t) text.size(), toks.data(), (int32_t) toks.size(), false, true);
    for (int i = 0; i < n; i++) {
        llama_sampler_accept(g, toks[i]);
    }
}

// How many tokens the grammar currently rules out: 0 while it is not constraining.
static int ruled_out(llama_sampler * g, const llama_vocab * vocab) {
    const int n = llama_vocab_n_tokens(vocab);
    std::vector<llama_token_data> data(n);
    for (int i = 0; i < n; i++) {
        data[i] = { i, 0.0f, 0.0f };
    }
    llama_token_data_array arr = { data.data(), (size_t) n, -1, false };
    llama_sampler_apply(g, &arr);
    int out = 0;
    for (int i = 0; i < n; i++) {
        out += data[i].logit < -1e30f;
    }
    return out;
}

static void grammar_checks(garth_chat * chat, const llama_vocab * vocab, const std::string & call_open, const std::string & think_open, const std::string & think_close) {
    printf("--- grammar\n");
    llama_sampler * g = garth_chat_grammar(chat);
    if (!g) {
        printf("no lazy grammar for this template\n");
        return;
    }
    // 1. reasoning that mentions the call tag must not switch the grammar on
    const bool forced = garth_chat_grammar_state(g) & 2;
    if (!forced) {
        feed(g, vocab, think_open);
    }
    printf("standing aside during reasoning: %s%s\n", (garth_chat_grammar_state(g) & 2) ? "yes" : "NO", forced ? " (reasoning opened by the prompt)" : "");
    feed(g, vocab, "I could call a tool here: " + call_open + " but first, think.");
    printf("ruled out while reasoning: %d\n", ruled_out(g, vocab));
    feed(g, vocab, think_close);
    printf("back after reasoning: %s, ruled out before any call: %d\n", (garth_chat_grammar_state(g) & 2) ? "NO" : "yes", ruled_out(g, vocab));
    feed(g, vocab, "\n\n");
    feed(g, vocab, call_open);
    printf("ruled out once a call starts: %d\n", ruled_out(g, vocab));
    // 2. tokens the grammar cannot accept must not bring the process down
    feed(g, vocab, " ]]]] this is not a call }}}} <<<<");
    printf("after tokens the grammar rejects: still running, gave up = %s\n", (garth_chat_grammar_state(g) & 1) ? "yes" : "no");
    ruled_out(g, vocab);
    llama_sampler_free(g);
}

static std::string request(const std::string & messages, const char * tools, bool thinking, const char * extra = "") {
    return R"({"messages":)" + messages + R"(,"tools":)" + tools + R"(,"enable_thinking":)" + (thinking ? "true" : "false") +
           R"(,"add_generation_prompt":true)" + extra + "}";
}

int main(int argc, char ** argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <model.gguf> [tool-call output] [thinking output]\n", argv[0]);
        return 2;
    }
    const std::string tool_output = argc > 2 ? argv[2] :
        "<tool_call>\n<function=create_reminder>\n<parameter=title>\nWater the bonsai\n</parameter>\n</function>\n</tool_call>";
    const std::string think_output = argc > 3 ? argv[3] : "The user greets me, keep it short.\n</think>\n\nHello there.";

    llama_log_set([](enum ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    llama_model_params mp = llama_model_default_params();
    mp.vocab_only   = true;
    mp.n_gpu_layers = 0;
    llama_model * model = llama_model_load_from_file(argv[1], mp);
    if (!model) {
        fprintf(stderr, "could not load %s\n", argv[1]);
        return 1;
    }
    garth_chat * chat = garth_chat_init(model, nullptr);
    if (!chat) {
        fprintf(stderr, "garth_chat_init failed\n");
        return 1;
    }

    show("info", garth_chat_info(chat));

    show("apply: chat, thinking off", garth_chat_apply(chat, request(MESSAGES, "null", false).c_str()));

    show("apply: one tool, thinking off", garth_chat_apply(chat, request(MESSAGES, TOOLS, false).c_str()));
    parse_both(chat, tool_output);
    show("parse (cut-off tool call, as final output)",
         garth_chat_parse(chat, tool_output.substr(0, tool_output.size() * 2 / 3).c_str(), false));

    const std::string applied = show("apply: one tool, thinking on", garth_chat_apply(chat, request(MESSAGES, TOOLS, true).c_str()));
    // when the prompt does not already open the thinking block, the model writes the opening tag itself
    const bool        forced  = applied.find("\"thinking_forced_open\":true") != std::string::npos;
    const std::string open    = forced || argc > 3 ? "" : "<think>\n";
    parse_both(chat, open + think_output);
    show("parse (thinking, then tool call)",
         garth_chat_parse(chat, ((forced ? "" : "<think>\n") + ("Use the tool.\n</think>\n\n" + tool_output)).c_str(), false));

    {
        const auto first = [&](const std::string & key) {
            size_t at = applied.find(key);
            if (at == std::string::npos) return std::string();
            at += key.size();
            std::string out;
            for (size_t i = at; i < applied.size() && applied[i] != '"'; i++) {
                if (applied[i] == '\\' && i + 1 < applied.size()) { i++; out += applied[i] == 'n' ? '\n' : applied[i]; } else { out += applied[i]; }
            }
            return out;
        };
        const std::string start = first("\"thinking_start_tag\":\""), close = first("\"thinking_end_tags\":[\"");
        printf("--- reasoning tags reported: start '%s' end '%s'\n", start.c_str(), close.c_str());
        // what switches this template's grammar on, as the template itself reports it
        const size_t trig = applied.find("\"grammar_triggers\"");
        const std::string rest = trig == std::string::npos ? "" : applied.substr(trig);
        const size_t v = rest.find("\"value\":\"");
        std::string call;
        for (size_t i = v == std::string::npos ? rest.size() : v + 9; i < rest.size() && rest[i] != '"'; i++) {
            if (rest[i] == '\\' && i + 1 < rest.size()) { i++; call += rest[i] == 'n' ? '\n' : rest[i]; } else { call += rest[i]; }
        }
        printf("--- call trigger reported: '%s'\n", call.c_str());
        grammar_checks(chat, llama_model_get_vocab(model), call, start, close);
    }

    show("apply: history with a tool call and its result", garth_chat_apply(chat, request(TOOL_TURN, TOOLS, true).c_str()));
    show("apply: chat_template_kwargs reasoning_effort=low",
         garth_chat_apply(chat, request(MESSAGES, "null", true, R"(,"chat_template_kwargs":{"reasoning_effort":"low"})").c_str()));

    show("apply: bad request", garth_chat_apply(chat, "{\"messages\":42}"));

    garth_chat_free(chat);
    llama_model_free(model);
    llama_backend_free();
    return 0;
}
