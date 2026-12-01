import Foundation
import llama

/// The model's own chat template, rendered and parsed by llama.cpp's template engine through the
/// `garth_chat` bridge (Runtime/garth_chat.h). This is what lets a new model work without app changes.
final class ChatTemplate: @unchecked Sendable {
    private let handle: OpaquePointer
    let supportsTools: Bool
    let supportsThinking: Bool
    let source: String

    struct Applied { var prompt: String; var stops: [String] }

    init?(model: OpaquePointer, override: String? = nil) {
        guard let h = garth_chat_init(model, override) else { return nil }
        handle = h
        let info = ChatTemplate.take(garth_chat_info(h))
        supportsTools = info["supports_tools"] as? Bool ?? false
        supportsThinking = info["supports_thinking"] as? Bool ?? false
        source = info["template"] as? String ?? ""
    }

    deinit { garth_chat_free(handle) }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> [String: Any] {
        guard let p else { return [:] }
        defer { garth_chat_string_free(p) }
        return (try? JSONSerialization.jsonObject(with: Data(bytes: p, count: strlen(p)))) as? [String: Any] ?? [:]
    }

    func apply(system: String, messages: [Message], tools: [ToolSpec], thinking: Bool) throws -> Applied {
        var req: [String: Any] = ["messages": ChatTemplate.openAI(system: system, messages: messages, toolHistory: supportsTools),
                                  "enable_thinking": thinking, "add_generation_prompt": true]
        if !tools.isEmpty {
            req["tools"] = tools.compactMap { try? JSONSerialization.jsonObject(with: Data($0.json.utf8)) }
        }
        let body = String(data: try JSONSerialization.data(withJSONObject: req), encoding: .utf8) ?? "{}"
        let out = ChatTemplate.take(garth_chat_apply(handle, body))
        if let e = out["error"] as? String { throw EngineError.failed("this model's chat template could not be applied (\(e))") }
        guard let prompt = out["prompt"] as? String else { throw EngineError.failed("this model's chat template returned nothing") }
        return Applied(prompt: prompt, stops: out["additional_stops"] as? [String] ?? [])
    }

    /// A sampler for the prompt just applied: free text until a tool call starts, then only a call in the template's
    /// format with the arguments its tool requires. Nil when the template has no such grammar. The caller owns it.
    func grammar() -> UnsafeMutablePointer<llama_sampler>? { garth_chat_grammar(handle) }

    /// Splits raw output (complete, or still streaming) into reasoning, answer and tool calls.
    func parse(_ raw: String, partial: Bool) -> PromptRenderer.Parsed {
        let out = ChatTemplate.take(garth_chat_parse(handle, raw, partial))
        var p = PromptRenderer.Parsed()
        // On a failed parse (output cut off mid-thought or mid-call) the bridge still returns what it could read.
        let failed = out["error"] != nil
        p.content = (out["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        p.reasoning = (out["reasoning_content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if failed {
            if p.content.isEmpty && p.reasoning.isEmpty { p.content = raw }
            return p                                        // never run calls from output that did not parse
        }
        p.thinkingOpen = partial && p.content.isEmpty && !p.reasoning.isEmpty
        for c in out["tool_calls"] as? [[String: Any]] ?? [] {
            guard let name = c["name"] as? String, !name.isEmpty else { continue }
            let json = c["arguments"] as? String ?? "{}"
            var args: [String: String] = [:]
            if let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] {
                for (k, v) in obj { args[k] = ChatTemplate.text(v) }
            } else { continue }                             // arguments still being written, or cut off: never run half a call
            p.toolCalls.append(ToolCall(name: name, arguments: args))
        }
        return p
    }

    static func text(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
        let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed])
        return d.flatMap { String(data: $0, encoding: .utf8) } ?? "\(v)"
    }

    /// The conversation in the OpenAI message shape that chat templates expect. Images become media markers.
    /// A template without tool support cannot render tool turns (from a chat started with another model), so they are left out.
    static func openAI(system: String, messages: [Message], toolHistory: Bool = true) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let sys = system.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { out.append(["role": "system", "content": sys]) }
        var callIDs: [String] = []          // ids of the calls made by the latest assistant turn, in order
        var turn = 0
        for m in messages {
            switch m.role {
            case .user:
                out.append(["role": "user", "content": PromptRenderer.userText(m)])
            case .assistant:
                if !toolHistory, m.content.isEmpty { continue }
                var d: [String: Any] = ["role": "assistant", "content": m.content]
                if !m.reasoning.isEmpty { d["reasoning_content"] = m.reasoning }
                turn += 1
                callIDs = m.toolCalls.indices.map { "call_\(turn)_\($0)" }
                if !m.toolCalls.isEmpty, toolHistory {
                    d["tool_calls"] = zip(callIDs, m.toolCalls).map { id, c -> [String: Any] in
                        let args = (try? JSONSerialization.data(withJSONObject: c.arguments, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                        return ["id": id, "type": "function", "function": ["name": c.name, "arguments": args] as [String: Any]]
                    }
                }
                out.append(d)
            case .tool:
                if !toolHistory { continue }
                var d: [String: Any] = ["role": "tool", "name": m.toolName ?? "", "content": m.content]
                let n = m.attachments.filter { $0.kind == .image }.count
                if n > 0 { d["content"] = String(repeating: PromptRenderer.mediaMarker, count: n) + m.content }
                if !callIDs.isEmpty { d["tool_call_id"] = callIDs.removeFirst() }
                out.append(d)
            }
        }
        return PromptRenderer.alternating(out)
    }
}
