// garth_chat: a small C bridge to llama.cpp's chat-template engine (Jinja rendering, tool-call grammar,
// output parsing), which lives in llama.cpp's C++ `common` library and is not part of llama.xcframework.
// Built by Runtime/build.sh into vendor/garthchat/<platform>/libgarthchat.a; link with -lc++.
//
// Notes on the llama.cpp version this is built against (PrismML fork, tag prism-b12178-03ec600):
//  - Tokenize the returned prompt with add_special = true, parse_special = true. When the model's tokenizer
//    adds BOS itself, the engine removes a leading BOS from the rendered text so it is not doubled.
//  - "thinking_forced_open" is derived: this version has no such field. It is true when the generation prompt
//    (the assistant prefix that ends the prompt) ends with the thinking start tag. garth_chat_parse already
//    accounts for it: pass only the text the model generated, never the prompt.
//  - Additions to the original contract: garth_chat_info also returns "add_bos", "template_explicit" and every
//    capability flag of the template; garth_chat_apply also returns "generation_prompt", "thinking_start_tag",
//    "thinking_end_tags" and "format", and accepts optional "parallel_tool_calls" (bool), "tool_choice"
//    ("auto" | "required" | "none") and "chat_template_kwargs" (object of extra template variables, e.g.
//    {"reasoning_effort":"low"}); an {"error"} from a failed final parse also carries the best-effort
//    "content" / "reasoning_content" / "tool_calls".
//  - The model must outlive the handle. All calls on one handle are serialized by a mutex.
#ifndef GARTH_CHAT_H
#define GARTH_CHAT_H

#include <stdbool.h>

struct llama_model;
struct llama_sampler;
typedef struct garth_chat garth_chat;

#ifdef __cplusplus
extern "C" {
#endif

// template_override may be NULL (use the model's own tokenizer.chat_template). Returns NULL on failure.
garth_chat * garth_chat_init(const struct llama_model * model, const char * template_override);
void garth_chat_free(garth_chat * c);

// JSON: {"supports_tools":bool,"supports_thinking":bool,"template":"<source>","bos":"..","eos":"..","add_bos":bool,
//        "template_explicit":bool,"supports_tool_calls":bool,"supports_parallel_tool_calls":bool,
//        "supports_system_role":bool, ...}
char * garth_chat_info(garth_chat * c);

// request_json: {"messages":[OpenAI-style: role system/user/assistant/tool, content string, optional
//   reasoning_content, tool_calls:[{id,type:"function",function:{name,arguments(JSON string)}}], tool_call_id],
//   "tools":[OpenAI function tools] or null, "enable_thinking":bool, "add_generation_prompt":bool}
// returns JSON: {"prompt":str,"grammar":str,"grammar_lazy":bool,
//   "grammar_triggers":[{"type":int,"value":str,"token":int}],   type: 0 token, 1 word, 2 pattern, 3 full pattern
//   "preserved_tokens":[str],"additional_stops":[str],"thinking_forced_open":bool,
//   "generation_prompt":str,"thinking_start_tag":str,"thinking_end_tags":[str],"format":str} or {"error":str}
// The parsing state (format/parser/generation prompt from this apply) is remembered inside the handle for
// garth_chat_parse.
char * garth_chat_apply(garth_chat * c, const char * request_json);

// Parses model output generated after the most recent apply. is_partial=true while streaming.
// returns {"content":str,"reasoning_content":str,"tool_calls":[{"name":str,"arguments":str,"id":str}]}
// or {"error":str, ...}. Never throws; a failed partial parse returns all the text as content.
char * garth_chat_parse(garth_chat * c, const char * text, bool is_partial);

// A new sampler that holds the model to the tool-call grammar of the most recent garth_chat_apply once a call
// starts (llama.cpp's "lazy" grammar: free text until a trigger, then only a well-formed call with the arguments
// its tool requires). NULL when that apply had no such grammar. The caller owns it (a sampler chain it is added
// to frees it).
struct llama_sampler * garth_chat_grammar(garth_chat * c);

/* For tests: bit 0 set when the grammar gave up after an engine error, bit 1 set while it is standing aside for reasoning. */
int garth_chat_grammar_state(const struct llama_sampler * smpl);

void garth_chat_string_free(char * s);

#ifdef __cplusplus
}
#endif

#endif
