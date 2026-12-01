import Foundation

/// Renders conversations in the exact format of the Bonsai 2.5 (Qwen 3.5) chat template,
/// and parses the model's raw output back into reasoning, answer and tool calls.
enum PromptRenderer {
    static let mediaMarker = "<__media__>"

    static let toolPreamble = "# Tools\n\nYou have access to the following functions:\n\n<tools>"
    static let toolEpilogue = "\n</tools>\n\nIf you choose to call a function ONLY reply in the following format with NO suffix:\n\n<tool_call>\n<function=example_function_name>\n<parameter=example_parameter_1>\nvalue_1\n</parameter>\n<parameter=example_parameter_2>\nThis is the value for the second parameter\nthat can span\nmultiple lines\n</parameter>\n</function>\n</tool_call>\n\n<IMPORTANT>\nReminder:\n- Function calls MUST follow the specified format: an inner <function=...></function> block must be nested within <tool_call></tool_call> XML tags\n- Required parameters MUST be specified\n- You may provide optional reasoning for your function call in natural language BEFORE the function call, but NOT after\n- If there is no function call available, answer the question like normal with your current knowledge and do not tell the user about function calls\n</IMPORTANT>"

    static func reasoningInstructions(_ mode: ThinkMode) -> String {
        switch mode {
        case .high: return "Reasoning effort is set to xhigh. Please think carefully through the task, validate key assumptions, consider plausible alternatives, and prioritize correctness, consistency, and clarity in the final answer."
        case .low: return "Reasoning effort is set to low. Keep your thinking brief and focused, moving directly to the conclusion without unnecessary elaboration."
        default: return ""
        }
    }

    static func systemSegment(system: String, tools: [ToolSpec], think: ThinkMode) -> Segment? {
        let ri = reasoningInstructions(think)
        let sys = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = ""
        if !tools.isEmpty {
            s = "<|im_start|>system\n" + (ri.isEmpty ? "" : ri + "\n\n") + toolPreamble
            for t in tools { s += "\n" + t.json }
            s += toolEpilogue + (sys.isEmpty ? "" : "\n\n" + sys) + "<|im_end|>\n"
        } else if !sys.isEmpty || !ri.isEmpty {
            s = "<|im_start|>system\n" + [ri, sys].filter { !$0.isEmpty }.joined(separator: "\n\n") + "<|im_end|>\n"
        }
        return s.isEmpty ? nil : Segment(text: s, isSystem: true)
    }

    static func renderToolCalls(_ calls: [ToolCall], afterContent: Bool) -> String {
        var s = ""
        for (i, c) in calls.enumerated() {
            s += (i == 0 ? (afterContent ? "\n\n" : "") : "\n") + "<tool_call>\n<function=\(c.name)>\n"
            for k in c.arguments.keys.sorted() { s += "<parameter=\(k)>\n\(c.arguments[k] ?? "")\n</parameter>\n" }
            s += "</function>\n</tool_call>"
        }
        return s
    }

    /// Messages (in the OpenAI shape) made to alternate user and assistant. A stopped or failed reply leaves two user turns in a
    /// row, and a chat begun with another model can leave two replies in a row; strict templates (Gemma's) refuse both outright.
    /// Neighbours with the same role are joined, and anything before the first user turn is dropped. Tool calls and results are left alone.
    static func alternating(_ msgs: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var begun = false
        for m in msgs {
            let role = m["role"] as? String ?? ""
            if role == "system" { out.append(m); continue }
            if !begun { guard role == "user" else { continue }; begun = true }
            let plain = { (d: [String: Any]) in d["tool_calls"] == nil }
            if let last = out.last, last["role"] as? String == role, role == "user" || (role == "assistant" && plain(last) && plain(m)),
               let a = last["content"] as? String, let b = m["content"] as? String {
                out[out.count - 1]["content"] = a.isEmpty || b.isEmpty ? a + b : a + "\n\n" + b
            } else { out.append(m) }
        }
        return out
    }

    static func userText(_ m: Message) -> String {
        var s = ""
        for a in m.attachments where a.kind == .image { _ = a; s += mediaMarker }
        for a in m.attachments where a.kind == .document {
            s += "\n[Attached document: \(a.name)]\n\(a.text ?? "")\n[End of document]\n\n"
        }
        return (s + m.content).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One segment per turn, so the engine can reuse whatever prefix is already in memory.
    static func render(system: String, tools: [ToolSpec], think: ThinkMode, messages: [Message],
                       imageData: (Attachment) -> Data?) -> [Segment] {
        var out: [Segment] = []
        if let s = systemSegment(system: system, tools: tools, think: think) { out.append(s) }
        var i = 0
        while i < messages.count {
            let m = messages[i]
            switch m.role {
            case .user:
                var imgs: [Data] = []
                var mm = m
                mm.attachments = m.attachments.filter { a in
                    guard a.kind == .image else { return true }
                    if let d = imageData(a) { imgs.append(d); return true }
                    return false
                }
                out.append(Segment(text: "<|im_start|>user\n" + userText(mm) + "<|im_end|>\n", images: imgs))
            case .assistant:
                let c = m.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let r = m.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                let t = "<|im_start|>assistant\n<think>\n" + r + "\n</think>\n\n" + c
                    + renderToolCalls(m.toolCalls, afterContent: !c.isEmpty) + "<|im_end|>\n"
                out.append(Segment(text: t, genID: m.genID))
            case .tool:
                var t = "<|im_start|>user"
                var imgs: [Data] = []
                while i < messages.count, messages[i].role == .tool {
                    var markers = ""
                    for a in messages[i].attachments where a.kind == .image {
                        if let d = imageData(a) { imgs.append(d); markers += mediaMarker }
                    }
                    t += "\n<tool_response>\n" + markers + messages[i].content + "\n</tool_response>"
                    i += 1
                }
                i -= 1
                out.append(Segment(text: t + "<|im_end|>\n", images: imgs))
            }
            i += 1
        }
        let gen = "<|im_start|>assistant\n" + (think == .off ? "<think>\n\n</think>\n\n" : "<think>\n")
        out.append(Segment(text: gen))
        return out
    }

    struct Parsed { var reasoning = ""; var content = ""; var toolCalls: [ToolCall] = []; var thinkingOpen = false }

    /// Parses raw model output. While it is still streaming (`partial`), a call that has not been closed yet
    /// is reported so the UI can show it; in finished output only closed calls count, so half a call never runs.
    static func parse(raw: String, thinking: Bool, partial: Bool = false) -> Parsed {
        var p = Parsed()
        var rest = raw
        if thinking {
            if let r = raw.range(of: "</think>") {
                p.reasoning = String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                rest = String(raw[r.upperBound...])
            } else {
                p.reasoning = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                p.thinkingOpen = true
                return p
            }
        }
        if let tc = rest.range(of: "<tool_call>") {
            let body = String(rest[tc.lowerBound...])
            rest = String(rest[..<tc.lowerBound])
            p.toolCalls = parseToolCalls(body, partial: partial)
        } else if let partial = partialTagStart(rest, tag: "<tool_call>") {
            rest = String(rest[..<partial])
        }
        p.content = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return p
    }

    /// If `s` ends with a proper prefix of `tag`, returns where that prefix starts (hides it while streaming).
    static func partialTagStart(_ s: String, tag: String) -> String.Index? {
        for n in stride(from: min(tag.count - 1, s.count), to: 0, by: -1) where s.hasSuffix(String(tag.prefix(n))) {
            return s.index(s.endIndex, offsetBy: -n)
        }
        return nil
    }

    private static let functionOpen = try! NSRegularExpression(pattern: "<function=([^>\\s]+)>(.*?)(?:</function>|\\z)", options: [.dotMatchesLineSeparators])
    private static let functionClosed = try! NSRegularExpression(pattern: "<function=([^>\\s]+)>(.*?)</function>", options: [.dotMatchesLineSeparators])
    private static let parameter = try! NSRegularExpression(pattern: "<parameter=([^>\\s]+)>\\n?(.*?)\\n?</parameter>", options: [.dotMatchesLineSeparators])

    static func parseToolCalls(_ s: String, partial: Bool = false) -> [ToolCall] {
        var calls: [ToolCall] = []
        let fre = partial ? functionOpen : functionClosed, pre = parameter
        let ns = s as NSString
        for m in fre.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 2)) as NSString
            var args: [String: String] = [:]
            for pm in pre.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                args[body.substring(with: pm.range(at: 1))] = body.substring(with: pm.range(at: 2))
            }
            calls.append(ToolCall(name: name, arguments: args))
        }
        return calls
    }
}
