// C bridge to llama.cpp's chat-template engine. See garth_chat.h for the contract.
#include "garth_chat.h"

#include "chat.h"
#include "common.h"
#include "sampling.h"
#include "llama.h"

#include <cstdlib>
#include <cstring>
#include <mutex>

#define GARTH_API __attribute__((visibility("default")))

struct garth_chat {
    std::mutex                mutex;
    const llama_vocab *       vocab = nullptr;
    common_chat_templates_ptr tmpls;
    common_chat_parser_params parser;   // from the most recent apply
    std::string                         grammar;        // the tool-call grammar of the most recent apply, if it is a lazy one
    std::vector<common_grammar_trigger> triggers;
    std::string               think_start;        // the reasoning tags of the most recent apply, and whether its prompt
    std::vector<std::string>  think_ends;         // ends inside an open reasoning block
    bool                      think_open = false;
};

static char * to_c(const common_json & j) {
    return strdup(j.dump_safe().c_str());   // dump_safe: a multi-byte character cut by streaming must not throw
}

static char * error_c(const std::string & what) {
    common_json j = common_json::object();
    j["error"]    = what;
    return to_c(j);
}

static common_json strings(const std::vector<std::string> & items) {
    common_json a = common_json::array();
    for (const auto & s : items) {
        a.push_back(s);
    }
    return a;
}

static std::string token_text(const llama_vocab * vocab, llama_token token) {
    return token == LLAMA_TOKEN_NULL ? "" : common_token_to_piece(vocab, token, true);
}

static bool ends_with_trimmed(std::string text, const std::string & tail) {
    while (!text.empty() && isspace((unsigned char) text.back())) {
        text.pop_back();
    }
    return !tail.empty() && text.size() >= tail.size() && text.compare(text.size() - tail.size(), tail.size(), tail) == 0;
}

static void put_msg(common_json & j, const common_chat_msg & msg) {
    common_json calls = common_json::array();
    for (const auto & tc : msg.tool_calls) {
        common_json call  = common_json::object();
        call["name"]      = tc.name;
        call["arguments"] = tc.arguments;
        call["id"]        = tc.id;
        calls.push_back(call);
    }
    j["content"]           = msg.content;
    j["reasoning_content"] = msg.reasoning_content;
    j["tool_calls"]        = calls;
}

// The grammar sampler behind a guard. Its accept step throws when a call starts in a way the grammar cannot follow
// (and aborts on an end-of-turn token it did not expect); an exception crossing into Swift would end the app.
// After a failure the guard steps aside and the rest of the reply is sampled freely, as it was without a grammar.
struct guarded_grammar {
    llama_sampler *     inner;
    const llama_vocab * vocab;
    bool                failed = false;
    // The grammar is kept away from the model's reasoning: a call tag merely mentioned there would switch it on.
    std::string              think_start;
    std::vector<std::string> think_ends;
    bool                     think_open = false;   // how the turn starts
    bool                     holding    = false;   // inside reasoning right now
    std::string              tail;                 // the latest output, to spot the tags across token boundaries
};

// Follows the reasoning tags. True when this token belongs to the reasoning (or closes it) and the grammar must not see it.
static bool guarded_hold(guarded_grammar * g, llama_token token) {
    if (g->think_start.empty() && !g->think_open) {
        return false;
    }
    char buf[256];
    int  n = llama_token_to_piece(g->vocab, token, buf, sizeof(buf), 0, true);
    if (n > 0) {
        g->tail.append(buf, n);
    }
    if (g->holding) {
        for (const auto & e : g->think_ends) {
            if (!e.empty() && g->tail.find(e) != std::string::npos) {
                g->holding = false;
                g->tail.clear();
                break;
            }
        }
        if (g->tail.size() > 256) {
            g->tail.erase(0, g->tail.size() - 128);
        }
        return true;
    }
    if (!g->think_start.empty() && g->tail.find(g->think_start) != std::string::npos) {
        g->holding = true;
        g->tail.clear();
        return true;
    }
    if (g->tail.size() > 256) {
        g->tail.erase(0, g->tail.size() - 128);
    }
    return false;
}

static const char * guarded_name(const llama_sampler *) {
    return "garth-grammar";
}

static void guarded_accept(llama_sampler * smpl, llama_token token) {
    auto * g = (guarded_grammar *) smpl->ctx;
    if (g->failed || llama_vocab_is_eog(g->vocab, token)) {
        return;   // the turn ends with that token whatever the grammar thinks of it
    }
    if (guarded_hold(g, token)) {
        return;
    }
    try {
        llama_sampler_accept(g->inner, token);
    } catch (...) {
        g->failed = true;
    }
}

static void guarded_apply(llama_sampler * smpl, llama_token_data_array * cur_p) {
    auto * g = (guarded_grammar *) smpl->ctx;
    if (g->failed || g->holding) {
        return;
    }
    try {
        llama_sampler_apply(g->inner, cur_p);
    } catch (...) {
        g->failed = true;
    }
}

static void guarded_reset(llama_sampler * smpl) {
    auto * g = (guarded_grammar *) smpl->ctx;
    try {
        llama_sampler_reset(g->inner);
        g->failed  = false;
        g->holding = g->think_open;
        g->tail.clear();
    } catch (...) {
        g->failed = true;
    }
}

static void guarded_free(llama_sampler * smpl) {
    auto * g = (guarded_grammar *) smpl->ctx;
    llama_sampler_free(g->inner);
    delete g;
}

static llama_sampler_i guarded_iface = [] {
    llama_sampler_i i = {};
    i.name   = guarded_name;
    i.accept = guarded_accept;
    i.apply  = guarded_apply;
    i.reset  = guarded_reset;
    i.free   = guarded_free;
    return i;
}();

extern "C" {

GARTH_API garth_chat * garth_chat_init(const struct llama_model * model, const char * template_override) {
    if (!model) {
        return nullptr;
    }
    try {
        auto c   = std::make_unique<garth_chat>();
        c->vocab = llama_model_get_vocab(model);
        c->tmpls = common_chat_templates_init(model, template_override ? template_override : "");
        return c->tmpls ? c.release() : nullptr;
    } catch (...) {
        return nullptr;
    }
}

GARTH_API void garth_chat_free(garth_chat * c) {
    delete c;
}

GARTH_API char * garth_chat_info(garth_chat * c) {
    if (!c) {
        return error_c("no handle");
    }
    std::lock_guard<std::mutex> lock(c->mutex);
    try {
        common_json j = common_json::object();
        for (const auto & [name, value] : common_chat_templates_get_caps(c->tmpls.get())) {
            j[name] = value;   // supports_tools, supports_tool_calls, supports_parallel_tool_calls, supports_system_role, ...
        }
        bool thinking = false;
        try {
            thinking = common_chat_templates_support_enable_thinking(c->tmpls.get());
        } catch (...) {
        }
        j["supports_thinking"] = thinking;
        j["template"]          = common_chat_templates_source(c->tmpls.get());
        j["template_explicit"] = common_chat_templates_was_explicit(c->tmpls.get());
        j["bos"]               = token_text(c->vocab, llama_vocab_bos(c->vocab));
        j["eos"]               = token_text(c->vocab, llama_vocab_eos(c->vocab));
        j["add_bos"]           = llama_vocab_get_add_bos(c->vocab);
        return to_c(j);
    } catch (const std::exception & e) {
        return error_c(e.what());
    } catch (...) {
        return error_c("unknown error");
    }
}

GARTH_API char * garth_chat_apply(garth_chat * c, const char * request_json) {
    if (!c || !request_json) {
        return error_c("no handle or request");
    }
    std::lock_guard<std::mutex> lock(c->mutex);
    try {
        const common_json req  = common_json::parse(request_json);
        auto              caps = common_chat_templates_get_caps(c->tmpls.get());

        // same choices as llama-server's chat completions endpoint
        common_chat_templates_inputs in;
        in.messages = common_chat_msgs_parse_oaicompat(req.at("messages"));
        if (req.contains("tools") && req.at("tools").is_array() && !req.at("tools").empty()) {
            in.tools = common_chat_tools_parse_oaicompat(req.at("tools"));
        }
        in.tool_choice           = common_chat_tool_choice_parse_oaicompat(req.value("tool_choice", "auto"));
        in.parallel_tool_calls   = req.value("parallel_tool_calls", caps["supports_parallel_tool_calls"]);
        in.enable_thinking       = req.value("enable_thinking", true);
        in.add_generation_prompt = req.value("add_generation_prompt", true);
        in.reasoning_format      = COMMON_REASONING_FORMAT_DEEPSEEK;   // reasoning goes to reasoning_content
        if (req.contains("chat_template_kwargs") && req.at("chat_template_kwargs").is_object()) {
            for (const auto & [key, value] : req.at("chat_template_kwargs").items()) {
                in.chat_template_kwargs[key] = value.dump();   // e.g. {"reasoning_effort":"low"}
            }
        }

        common_chat_params applied = common_chat_templates_apply(c->tmpls.get(), in);

        // single-token trigger words become token triggers, as the server's sampler setup does
        common_params_sampling resolved;
        resolved.grammar_lazy = applied.grammar_lazy;
        common_sampling_add_preserved_tokens(resolved, c->vocab, applied.preserved_tokens);
        common_sampling_add_grammar_triggers(resolved, c->vocab, applied.grammar_triggers);

        common_json triggers = common_json::array();
        for (const auto & t : resolved.grammar_triggers) {
            common_json trigger = common_json::object();
            trigger["type"]     = (int) t.type;
            trigger["value"]    = t.value;
            trigger["token"]    = (int) t.token;
            triggers.push_back(trigger);
        }

        common_json j = common_json::object();
        j["prompt"]               = applied.prompt.str();
        j["grammar"]              = applied.grammar;
        j["grammar_lazy"]         = applied.grammar_lazy;
        j["grammar_triggers"]     = triggers;
        j["preserved_tokens"]     = strings(applied.preserved_tokens);
        j["additional_stops"]     = strings(applied.additional_stops);
        j["thinking_forced_open"] = ends_with_trimmed(applied.generation_prompt, applied.thinking_start_tag);
        j["generation_prompt"]    = applied.generation_prompt;
        j["thinking_start_tag"]   = applied.thinking_start_tag;
        j["thinking_end_tags"]    = strings(applied.thinking_end_tags);
        j["format"]               = common_chat_format_name(applied.format);

        c->grammar  = applied.grammar_lazy ? applied.grammar : "";
        c->triggers = resolved.grammar_triggers;
        c->think_start = applied.thinking_start_tag;
        c->think_ends  = applied.thinking_end_tags;
        c->think_open  = ends_with_trimmed(applied.generation_prompt, applied.thinking_start_tag);

        // remember how to parse what the model generates next (the converting constructor leaves the parser out)
        c->parser        = common_chat_parser_params(applied);
        c->parser.parser = std::move(applied.parser);
        return to_c(j);
    } catch (const std::exception & e) {
        return error_c(e.what());
    } catch (...) {
        return error_c("unknown error");
    }
}

GARTH_API char * garth_chat_parse(garth_chat * c, const char * text, bool is_partial) {
    if (!c || !text) {
        return error_c("no handle or text");
    }
    std::lock_guard<std::mutex> lock(c->mutex);
    common_json j = common_json::object();
    try {
        try {
            put_msg(j, common_chat_parse(common_chat_input(text), is_partial, c->parser));
        } catch (const std::exception & e) {
            common_chat_msg best;
            best.content = text;
            if (!is_partial) {
                // the finished output does not fit the format: report it, with what a lenient parse still finds
                j["error"] = e.what();
                try {
                    best = common_chat_parse(common_chat_input(text), true, c->parser);
                } catch (...) {
                }
            }
            put_msg(j, best);
        }
        return to_c(j);
    } catch (...) {
        return error_c("unknown error");
    }
}

GARTH_API struct llama_sampler * garth_chat_grammar(garth_chat * c) {
    if (!c) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(c->mutex);
    try {
        if (c->grammar.empty() || c->triggers.empty() || c->grammar.compare(0, 11, "%llguidance") == 0) {
            return nullptr;
        }
        // the same trigger mapping as common_sampler_init
        std::vector<std::string> patterns;
        std::vector<llama_token> tokens;
        for (const auto & t : c->triggers) {
            switch (t.type) {
                case COMMON_GRAMMAR_TRIGGER_TYPE_WORD:
                    patterns.push_back(regex_escape(t.value));
                    break;
                case COMMON_GRAMMAR_TRIGGER_TYPE_PATTERN:
                    patterns.push_back(t.value);
                    break;
                case COMMON_GRAMMAR_TRIGGER_TYPE_PATTERN_FULL:
                    patterns.push_back(t.value.empty() ? "^$"
                        : (t.value.front() != '^' ? "^" : "") + t.value + (t.value.back() != '$' ? "$" : ""));
                    break;
                case COMMON_GRAMMAR_TRIGGER_TYPE_TOKEN:
                    tokens.push_back(t.token);
                    break;
                default:
                    return nullptr;
            }
        }
        std::vector<const char *> patterns_c;
        for (const auto & p : patterns) {
            patterns_c.push_back(p.c_str());
        }
        llama_sampler * inner = llama_sampler_init_grammar_lazy_patterns(c->vocab, c->grammar.c_str(), "root", patterns_c.data(),
                                                                         patterns_c.size(), tokens.data(), tokens.size());
        if (!inner) {
            return nullptr;
        }
        auto * g = new guarded_grammar{ inner, c->vocab };
        g->think_start = c->think_start;
        g->think_ends  = c->think_ends;
        g->think_open  = g->holding = c->think_open;
        return llama_sampler_init(&guarded_iface, g);
    } catch (...) {
        return nullptr;
    }
}

GARTH_API int garth_chat_grammar_state(const struct llama_sampler * smpl) {
    if (!smpl || smpl->iface != &guarded_iface) {
        return 0;
    }
    const auto * g = (const guarded_grammar *) smpl->ctx;
    return (g->failed ? 1 : 0) | (g->holding ? 2 : 0);
}

GARTH_API void garth_chat_string_free(char * s) {
    free(s);
}

}
