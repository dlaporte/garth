// Mac check of the garth_chat bridge against a real GGUF (only the vocabulary and metadata are loaded).
//   Runtime/build.sh test
//   vendor/garthchat/test_chat <model.gguf> [tool-call output to parse] [thinking output to parse]
// The defaults for the two outputs are the Qwen-style XML call and "...</think>..." split.
#include "garth_chat.h"
#include "llama.h"

#include <cstdio>
#include <string>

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

    show("apply: history with a tool call and its result", garth_chat_apply(chat, request(TOOL_TURN, TOOLS, true).c_str()));
    show("apply: chat_template_kwargs reasoning_effort=low",
         garth_chat_apply(chat, request(MESSAGES, "null", true, R"(,"chat_template_kwargs":{"reasoning_effort":"low"})").c_str()));

    show("apply: bad request", garth_chat_apply(chat, "{\"messages\":42}"));

    garth_chat_free(chat);
    llama_model_free(model);
    llama_backend_free();
    return 0;
}
