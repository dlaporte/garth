import Foundation

// Tests the server engine against Harness/stubserver.py (no model needed). Build:
//   F=vendor/build-apple/llama.xcframework/macos-arm64_x86_64
//   swiftc -O -parse-as-library -F $F -framework llama -Xlinker -rpath -Xlinker $PWD/$F -import-objc-header Runtime/garth_chat.h -L vendor/garthchat/macos -lgarthchat -lc++ Sources/Core/*.swift Harness/servertest.swift -o /tmp/servertest
// Usage: python3 Harness/stubserver.py 8177 &   then   servertest [http://127.0.0.1:8177]
final class Box: @unchecked Sendable { var last = PromptRenderer.Parsed(); var updates = 0 }

@main
enum ServerTest {
    static var failures = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
    }

    static func main() async {
        check("bare address gets http and /v1", ServerEngine.base("192.168.1.10:8080")?.absoluteString == "http://192.168.1.10:8080/v1")
        check("full endpoint is trimmed", ServerEngine.base("https://example.com/api/v1/chat/completions/")?.absoluteString == "https://example.com/api/v1")
        check("nonsense is rejected", ServerEngine.base("ftp://x") == nil && ServerEngine.base("  ") == nil)
        let base = ServerEngine.base(CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "127.0.0.1:8177")!
        let p = SamplingParams()
        do {
            let names = try await ServerEngine.models(base: base, key: "secret")
            check("lists models", names == ["stub-small", "stub-large"], "\(names)")
        } catch { check("lists models", false, "\(error)") }
        do { _ = try await ServerEngine.models(base: base, key: "wrong"); check("wrong key is refused", false) }
        catch { check("wrong key is refused", "\(error)".contains("API key"), "\(error)") }
        do { _ = try await ServerEngine.models(base: ServerEngine.base("127.0.0.1:9")!, key: nil); check("dead address reports clearly", false) }
        catch { check("dead address reports clearly", "\(error)".hasPrefix("Could not reach the server"), "\(error)") }

        let b = Box()
        do {
            let st = try await ServerEngine.chat(base: base, model: "stub-small", key: "secret", system: "You are Garth.",
                                                 messages: [Message(role: .user, content: "Hi")], tools: [], params: p) { b.last = $0; b.updates += 1 }
            check("streams a reply", b.last.content == "Hello from the stub. System: You are Garth." && b.updates >= 4, b.last.content)
            check("reads usage", st.promptTokens == 42 && st.tokens == 7 && st.stop == "eos", "\(st.promptTokens)/\(st.tokens) \(st.stop)")
        } catch { check("streams a reply", false, "\(error)") }

        let tools = ToolCatalog.specs(ToolToggles().reduced)
        var msgs = [Message(role: .user, content: "What is 18% of 2340?")]
        do {
            _ = try await ServerEngine.chat(base: base, model: "stub-small", key: "secret", system: "", messages: msgs, tools: tools, params: p) { b.last = $0 }
            let c = b.last.toolCalls.first
            check("tool call assembled from pieces", c?.name == "calculate" && c?.arguments["expression"] == "2340*0.18" && b.last.reasoning == "I should use the calculator.", "\(String(describing: c))")
            msgs.append(Message(role: .assistant, content: b.last.content, reasoning: b.last.reasoning, toolCalls: b.last.toolCalls))
            msgs.append(Message(role: .tool, content: "421.2", toolName: "calculate"))
            _ = try await ServerEngine.chat(base: base, model: "stub-small", key: "secret", system: "", messages: msgs, tools: tools, params: p) { b.last = $0 }
            check("tool result round trip", b.last.content == "18% of 2340 is 421.2." && b.last.toolCalls.isEmpty, b.last.content)
        } catch { check("tool round trip", false, "\(error)") }

        do { _ = try await ServerEngine.chat(base: base, model: "stub-broken", key: "secret", system: "", messages: msgs, tools: [], params: p) { _ in }; check("server error is shown", false) }
        catch { check("server error is shown", "\(error)".contains("context size"), "\(error)") }

        let work = Task { try await ServerEngine.chat(base: base, model: "stub-small", key: "secret", system: "", messages: [Message(role: .user, content: "slow please")], tools: [], params: p) { b.last = $0 } }
        try? await Task.sleep(nanoseconds: 600_000_000)
        work.cancel()
        let st = try? await work.value
        check("stop keeps what arrived", st?.stop == "cancelled" && b.last.content.hasPrefix("word0") && !b.last.content.contains("word150"), "\(st?.stop ?? "threw") \(b.last.content.prefix(30))")
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
