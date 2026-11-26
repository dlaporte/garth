import Foundation

/// A chat server that speaks the OpenAI chat-completions protocol (llama-server, Ollama, LM Studio, vLLM and others).
/// Everything sent here leaves the phone, so it is only ever used for a model the user added by hand.
enum ServerEngine {
    /// "192.168.1.10:8080" -> "http://192.168.1.10:8080/v1"; an address that already has a path is kept as given.
    static func base(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        for tail in ["/chat/completions", "/models"] where s.hasSuffix(tail) { s.removeLast(tail.count) }
        guard var c = URLComponents(string: s), let scheme = c.scheme, ["http", "https"].contains(scheme), c.host?.isEmpty == false else { return nil }
        if c.path.isEmpty { c.path = "/v1" }
        return c.url
    }

    private static func request(_ base: URL, _ path: String, key: String?) -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path))
        r.timeoutInterval = 30
        if let k = key, !k.isEmpty { r.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        return r
    }

    private static func problem(_ status: Int, _ body: Data) -> EngineError {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? (obj?["error"] as? String) ?? (obj?["message"] as? String)
        switch status {
        case 401, 403: return .server("The server refused the request (\(status)). Check the API key.")
        case 404: return .server("The server has no chat endpoint at that address (404). The address usually ends in /v1.")
        default: return .server("The server answered with an error (\(status))" + (msg.map { ": " + $0.prefix(300) } ?? "."))
        }
    }

    private static func reach(_ error: Error) -> EngineError {
        if let e = error as? EngineError { return e }
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        let why = (error as? URLError).map { e -> String in
            switch e.code {
            case .timedOut: return "it did not answer in time"
            case .appTransportSecurityRequiresSecureConnection: return "plain http is only allowed for addresses on your own network; use https"
            case .notConnectedToInternet, .networkConnectionLost: return "the network connection dropped"
            default: return e.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
        } ?? "\(error)"
        return .server("Could not reach the server: \(why).")
    }

    /// Model names the server offers.
    static func models(base: URL, key: String?) async throws -> [String] {
        do {
            let (data, resp) = try await URLSession.shared.data(for: request(base, "models", key: key))
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw problem(status, data) }
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let list = (obj?["data"] as? [[String: Any]] ?? obj?["models"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String ?? $0["name"] as? String }
            return list
        } catch { throw reach(error) }
    }

    /// The conversation as the request body's messages. Text only: images stay on the phone.
    static func body(model: String, system: String, messages: [Message], tools: [ToolSpec], params: SamplingParams) -> [String: Any] {
        let msgs = ChatTemplate.openAI(system: system, messages: messages).map { m -> [String: Any] in
            var m = m
            if let c = m["content"] as? String { m["content"] = c.replacingOccurrences(of: PromptRenderer.mediaMarker, with: "") }
            m["reasoning_content"] = nil
            if m["role"] as? String == "tool" { m["name"] = nil }
            return m
        }
        var b: [String: Any] = ["model": model, "messages": msgs, "stream": true, "stream_options": ["include_usage": true],
                                "temperature": params.temperature, "top_p": params.topP, "max_tokens": params.maxTokens]
        if !tools.isEmpty {
            b["tools"] = tools.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.json.utf8))) as? [String: Any] }
        }
        return b
    }

    /// One reply, streamed. `onUpdate` receives everything written so far. A cancelled task returns what arrived, marked "cancelled".
    static func chat(base: URL, model: String, key: String?, system: String, messages: [Message], tools: [ToolSpec], params: SamplingParams,
                     onUpdate: @escaping @Sendable (PromptRenderer.Parsed) -> Void) async throws -> GenStats {
        var req = request(base, "chat/completions", key: key)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body(model: model, system: system, messages: messages, tools: tools, params: params))
        var stats = GenStats()
        var out = PromptRenderer.Parsed()
        var calls: [Int: (name: String, args: String)] = [:]
        let start = Date()
        var first: Date?
        var pieces = 0
        func finish() -> PromptRenderer.Parsed {
            var p = out
            p.content = p.content.trimmingCharacters(in: .whitespacesAndNewlines)
            p.reasoning = p.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            p.thinkingOpen = false
            for i in calls.keys.sorted() {
                guard let c = calls[i], !c.name.isEmpty,
                      let obj = (try? JSONSerialization.jsonObject(with: Data((c.args.isEmpty ? "{}" : c.args).utf8))) as? [String: Any] else { continue }   // never run half a call
                p.toolCalls.append(ToolCall(name: c.name, arguments: obj.mapValues { ChatTemplate.text($0) }))
            }
            return p
        }
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var data = Data()
                for try await b in bytes { data.append(b); if data.count > 4000 { break } }
                throw problem(status, data)
            }
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
                if let e = obj["error"] as? [String: Any] { throw EngineError.server("The server stopped with an error: \((e["message"] as? String ?? "unknown").prefix(300))") }
                if let u = obj["usage"] as? [String: Any] {
                    stats.promptTokens = u["prompt_tokens"] as? Int ?? stats.promptTokens
                    stats.tokens = u["completion_tokens"] as? Int ?? stats.tokens
                }
                guard let choice = (obj["choices"] as? [[String: Any]])?.first else { continue }
                if let f = choice["finish_reason"] as? String { stats.stop = f == "length" ? "length" : "eos" }
                guard let d = choice["delta"] as? [String: Any] else { continue }
                var changed = false
                if let t = d["reasoning_content"] as? String ?? d["reasoning"] as? String, !t.isEmpty { out.reasoning += t; changed = true }
                if let t = d["content"] as? String, !t.isEmpty { out.content += t; changed = true }
                for c in d["tool_calls"] as? [[String: Any]] ?? [] {
                    let i = c["index"] as? Int ?? calls.count
                    let f = c["function"] as? [String: Any]
                    var cur = calls[i] ?? ("", "")
                    if let n = f?["name"] as? String, !n.isEmpty { cur.name = n }
                    cur.args += f?["arguments"] as? String ?? ""
                    calls[i] = cur
                    changed = true
                }
                guard changed else { continue }
                if first == nil { first = Date() }
                pieces += 1
                var p = out
                p.content = p.content.trimmingCharacters(in: .whitespacesAndNewlines)
                p.reasoning = p.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                p.thinkingOpen = p.content.isEmpty && !p.reasoning.isEmpty && calls.isEmpty
                if !calls.isEmpty { p.toolCalls = finish().toolCalls }
                onUpdate(p)
            }
        } catch {
            let e = reach(error)
            guard case .cancelled = e else { throw e }
            stats.stop = "cancelled"
        }
        if stats.tokens == 0 { stats.tokens = pieces }          // no usage block: one piece is about one token
        stats.promptSeconds = (first ?? Date()).timeIntervalSince(start)
        stats.seconds = Date().timeIntervalSince(first ?? Date())
        if stats.seconds < 0.2 { stats.seconds = 0 }            // arrived in one burst: no meaningful speed
        stats.newPromptTokens = stats.promptTokens
        stats.contextUsed = stats.promptTokens + stats.tokens
        onUpdate(finish())
        return stats
    }
}
