import Foundation

// Mac test harness for the engine and prompt renderer. Usage: harness <model.gguf> <mmproj|-> <test> [image]
let args = CommandLine.arguments
let engine = LlamaEngine()
let nctx = Int32(ProcessInfo.processInfo.environment["NCTX"] ?? "8192")!
engine.cacheDirectory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("garth-harness")
try engine.load(modelPath: args[1], mmprojPath: args[2] == "-" ? nil : args[2], nCtx: nctx, nBatch: Int32(ProcessInfo.processInfo.environment["NBATCH"] ?? "256")!, compactCache: ProcessInfo.processInfo.environment["KVQ4"] != nil)
print("loaded, ctx \(engine.nCtx)")

let demoTools = [
    ToolSpec(name: "calendar_events", description: "List the user's calendar events between two dates.",
             params: [ToolParam(name: "start", description: "Start date, YYYY-MM-DD"), ToolParam(name: "end", description: "End date, YYYY-MM-DD")]),
    ToolSpec(name: "create_reminder", description: "Create a reminder.",
             params: [ToolParam(name: "title", description: "What to be reminded of"), ToolParam(name: "due", description: "ISO 8601 date-time", required: false)]),
]

func run(_ msgs: inout [Message], system: String = "", tools: [ToolSpec] = [], think: ThinkMode = .off,
         images: [UUID: Data] = [:], maxTokens: Int = 300) throws {
    let segs = PromptRenderer.render(system: system, tools: tools, think: think, messages: msgs) { images[$0.id] }
    let gid = UUID()
    var raw = ""
    var p = SamplingParams(); p.maxTokens = maxTokens
    let st = try engine.generate(segments: segs, genID: gid, params: p, onProgress: { _ in }, onPiece: { raw += $0 })
    let parsed = PromptRenderer.parse(raw: raw, thinking: think != .off)
    var m = Message(role: .assistant, content: parsed.content, reasoning: parsed.reasoning, toolCalls: parsed.toolCalls)
    m.genID = gid
    msgs.append(m)
    print(String(format: "--- prompt: %d new of %d tok in %.2fs (%.0f tok/s) | gen: %d tok %.1f tok/s | stop=%@",
                 st.newPromptTokens, st.promptTokens, st.promptSeconds,
                 Double(st.newPromptTokens) / max(st.promptSeconds, 0.001), st.tokens, st.tokensPerSecond, st.stop.rawValue))
    if !parsed.reasoning.isEmpty { print("[thinking] \(parsed.reasoning.prefix(200))") }
    print("[answer] \(parsed.content)")
    for c in parsed.toolCalls { print("[tool_call] \(c.name) \(c.arguments)") }
    if parsed.toolCalls.isEmpty && raw.contains("<tool_call>") { print("[raw] \(raw)") }
}

/// One turn through the model's own chat template (the path every non-Bonsai model takes).
func runT(_ t: ChatTemplate, _ msgs: inout [Message], system: String = "", tools: [ToolSpec] = [], thinking: Bool = false, maxTokens: Int = 300) throws {
    let a = try t.apply(system: system, messages: msgs, tools: tools, thinking: thinking)
    let toks = engine.tokenize(a.prompt, addSpecial: true)
    var raw = ""
    var p = SamplingParams(); p.maxTokens = maxTokens; p.temperature = 0
    let st = try engine.generate(prompt: a.prompt, images: [], addSpecial: true, stops: a.stops, params: p, onProgress: { _ in }, onPiece: { raw += $0 })
    let parsed = t.parse(raw, partial: false)
    msgs.append(Message(role: .assistant, content: parsed.content, reasoning: parsed.reasoning, toolCalls: parsed.toolCalls))
    print(String(format: "--- prompt %d tok (first ids %@, doubled start: %@) | read %d new in %.2fs | gen %d tok %.1f tok/s | stop=%@",
                 toks.count, toks.prefix(3).map(String.init).joined(separator: ","), toks.count > 1 && toks[0] == toks[1] ? "YES" : "no",
                 st.newPromptTokens, st.promptSeconds, st.tokens, st.tokensPerSecond, st.stop.rawValue))
    if !parsed.reasoning.isEmpty { print("[thinking] \(parsed.reasoning.prefix(160))") }
    print("[answer] \(parsed.content)")
    for c in parsed.toolCalls { print("[tool_call] \(c.name) \(c.arguments)") }
    if parsed.content.isEmpty && parsed.toolCalls.isEmpty { print("[raw] \(raw)") }
}

switch args[3] {
case "tchat", "ttools":
    guard let h = engine.modelHandle, let t = ChatTemplate(model: h) else { fatalError("no chat template") }
    print("template: tools=\(t.supportsTools) thinking=\(t.supportsThinking) rewind=\(engine.canShift) trained ctx=\(engine.trainedContext) arch=\(engine.meta("general.architecture") ?? "?")")
    if args[3] == "tchat" {
        var msgs = [Message(role: .user, content: "My dog is named Biscuit. Reply with just OK.")]
        try runT(t, &msgs, system: "You are Garth, a concise assistant.")
        msgs.append(Message(role: .user, content: "What is my dog's name? One word."))
        try runT(t, &msgs, system: "You are Garth, a concise assistant.")          // should read only the new turn
        msgs.append(Message(role: .user, content: "Spell it backwards."))
        try runT(t, &msgs, system: "You are Garth, a concise assistant.", thinking: t.supportsThinking, maxTokens: 500)
    } else if let set = ProcessInfo.processInfo.environment["TOOLSET"] {       // the app's own list: full | reduced
        let tools = ToolCatalog.specs(set == "reduced" ? ToolToggles().reduced : ToolToggles())
        print("toolset \(set): \(tools.count) tools, prompt \(engine.tokenize((try? t.apply(system: "You are Garth.", messages: [Message(role: .user, content: "Hi")], tools: tools, thinking: false))?.prompt ?? "", addSpecial: true).count) tok")
        var msgs = [Message(role: .user, content: "What is 18% of 2340? Use the calculator.")]
        try runT(t, &msgs, system: "You are Garth. Today is Thursday, November 26, 2026.", tools: tools)
        if let c = msgs.last?.toolCalls.first { print("call: \(c.name) \(c.arguments)") } else { print("FAIL: no tool call") }
    } else {
        var msgs = [Message(role: .user, content: "Remind me to water the bonsai at 9am tomorrow.")]
        try runT(t, &msgs, system: "You are Garth. Today is Thursday, November 26, 2026.", tools: demoTools)
        if let c = msgs.last?.toolCalls.first {
            msgs.append(Message(role: .tool, content: "Reminder created: \(c.arguments["title"] ?? "?")", toolName: c.name))
            try runT(t, &msgs, system: "You are Garth. Today is Thursday, November 26, 2026.", tools: demoTools)
        } else { print("FAIL: no tool call") }
    }
case "warm":
    // a new chat opened after another conversation: the forced pre-read should leave only the user turn to read
    let sys = "You are Garth, a thoughtful assistant that runs entirely on this iPhone."
    let tools = ToolCatalog.specs(ToolToggles())
    var a = [Message(role: .user, content: "My dog is named Biscuit. Reply with just OK.")]
    try run(&a, system: sys, tools: tools, maxTokens: 20)
    let seg = PromptRenderer.systemSegment(system: sys, tools: tools, think: .off)!
    let t0 = Date(); try engine.warm(seg, force: true); print(String(format: "forced warm took %.1fs", Date().timeIntervalSince(t0)))
    let t1 = Date(); try engine.warm(seg, force: true); print(String(format: "second warm took %.3fs (should be ~0)", Date().timeIntervalSince(t1)))
    var b = [Message(role: .user, content: "What is my dog's name? If you don't know, say UNKNOWN.")]
    try run(&b, system: sys, tools: tools, maxTokens: 30)
case "trace":
    // streams an HTML reply and reports every step where the shown content would shrink or lose a line
    let segs = PromptRenderer.render(system: "", tools: [], think: .off, messages: [Message(role: .user, content: "Create an HTML calculator")]) { _ in nil }
    var raw = "", old = "", pieces: [String] = []
    var p = SamplingParams(); p.maxTokens = 260
    _ = try engine.generate(segments: segs, genID: UUID(), params: p, onProgress: { _ in }, onPiece: { piece in
        raw += piece; pieces.append(piece)
        let c = PromptRenderer.parse(raw: raw, thinking: false).content
        let ol = old.components(separatedBy: "\n").count, nl = c.components(separatedBy: "\n").count
        if !c.hasPrefix(old) || nl < ol { print("SHRINK lines \(ol)->\(nl) piece=\(piece.debugDescription) old=\(String(old.suffix(30)).debugDescription) new=\(String(c.suffix(30)).debugDescription)") }
        old = c
    })
    print("pieces:", pieces.prefix(120).map { $0.debugDescription }.joined(separator: " "))
case "chat":
    var msgs = [Message(role: .user, content: "My dog is named Biscuit. Reply with just OK.")]
    try run(&msgs)
    msgs.append(Message(role: .user, content: "What is my dog's name? One word."))
    try run(&msgs)                       // should decode only the new turn
    msgs.append(Message(role: .user, content: "Spell it backwards."))
    try run(&msgs, think: .low)          // think mode change keeps the prefix (no system text for .off/.medium)... low adds system -> full re-read
    print("rewind possible: \(engine.canRewind(to: 10))")
case "speed":
    let filler = (0..<160).map { "Line \($0): the quick brown fox jumps over the lazy dog near the riverbank." }.joined(separator: "\n")
    var msgs = [Message(role: .user, content: filler + "\n\nHow many lines are above? Answer with a number.")]
    try run(&msgs, maxTokens: 20)
case "tools":
    var msgs = [Message(role: .user, content: "Remind me to water the bonsai tomorrow at 9am. Today is 2026-11-25.")]
    try run(&msgs, system: "You are Garth, a helpful on-device assistant.", tools: demoTools)
    if let call = msgs.last?.toolCalls.first {
        msgs.append(Message(role: .tool, content: "{\"status\":\"created\",\"title\":\"\(call.arguments["title"] ?? "")\"}", toolName: call.name))
        try run(&msgs, system: "You are Garth, a helpful on-device assistant.", tools: demoTools)
    }
    msgs.append(Message(role: .user, content: "Thanks. What is 12 times 12?"))
    try run(&msgs, system: "You are Garth, a helpful on-device assistant.", tools: demoTools)
case "vision":
    let data = try Data(contentsOf: URL(fileURLWithPath: args[4]))
    let att = Attachment(kind: .image, name: "photo.jpg")
    var msgs = [Message(role: .user, content: "Describe this image in two sentences.", attachments: [att])]
    try run(&msgs, images: [att.id: data])
    msgs.append(Message(role: .user, content: "What colors stand out most?"))
    try run(&msgs, images: [att.id: data])
case "toolimage":
    let data = try Data(contentsOf: URL(fileURLWithPath: args[4]))
    let att = Attachment(kind: .image, name: "Photo 1")
    var toggles = ToolToggles(); toggles.web = false
    let tools = ToolCatalog.specs(toggles)
    var msgs = [Message(role: .user, content: "What's in my most recent photo?"),
                Message(role: .assistant, toolCalls: [ToolCall(name: "find_photos", arguments: ["count": "1"])]),
                Message(role: .tool, content: "\nPhoto 1: taken Wed 2026-11-25 09:14", toolName: "find_photos", attachments: [att])]
    try run(&msgs, system: "You are Garth.", tools: tools, images: [att.id: data])
case "apptools":
    let sys = "You are Garth, a thoughtful assistant that runs entirely on this iPhone. Be accurate, warm and concise. Use Markdown when it helps.\n\nToday is Wednesday, November 25, 2026. The user's time zone is America/New_York and locale is en_US."
    var toggles = ToolToggles(); toggles.web = ProcessInfo.processInfo.environment["WEB"] != nil
    let tools = ToolCatalog.specs(toggles)
    let sysSeg = PromptRenderer.systemSegment(system: sys, tools: tools, think: .off)!
    print("system prompt: \(engine.countTokens(sysSeg.text)) tokens, \(tools.count) tools")
    for q in ["What's on my calendar tomorrow?", "Draw a watercolor bonsai at sunrise", "What's in my most recent photo?", "What is 18% of 2,340?", "How many days until March 14?", "Turn off the porch lights", "How did I sleep this week?", "Set a 12 minute timer", "Play my Chill playlist", "How much battery do I have?", "What did we decide about the trip last week?", "Convert 5 miles to km", "Text 555-0100 that I am running late", "Run my Morning Routine shortcut",
              "What's Sam Rivera's phone number?", "Remember that I'm allergic to peanuts.", "Where am I right now?",
              "Add lunch with Priya on Friday at 12:30 at Cafe Luna.", "Explain ternary neural networks in one sentence.", "hi"] {
        print("\n>>> \(q)")
        var msgs = [Message(role: .user, content: q)]
        try run(&msgs, system: sys, tools: tools, maxTokens: 160)
    }
default: print("unknown test")
}
engine.unload()
