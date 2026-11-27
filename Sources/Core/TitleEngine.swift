import Foundation

/// A very small model kept loaded on the CPU to name chats. The main model fills the GPU, and Apple's
/// model cannot run beside it, so titles get their own few hundred megabytes of ordinary memory.
final class TitleEngine {
    private let engine = LlamaEngine()
    private var template: ChatTemplate?
    var isLoaded: Bool { engine.isLoaded && template != nil }

    func load(path: String) throws {
        try engine.load(modelPath: path, mmprojPath: nil, nCtx: 2048, nGpuLayers: 0, nBatch: 256)
        guard let h = engine.modelHandle, let t = ChatTemplate(model: h) else {
            engine.unload(); throw EngineError.loadFailed("the titling model has no usable chat template")
        }
        template = t
    }

    func unload() { template = nil; engine.unload() }

    private(set) var lastRaw = ""       // for the log, when an answer is rejected

    func title(question: String, reply: String) throws -> String? {
        guard let template else { throw EngineError.notLoaded }
        // A greeting has nothing to name; the caller asks again after a later exchange.
        if question.count < 15 && question.split(separator: " ").count < 3 { lastRaw = "too short to title"; return nil }
        // Worked examples as earlier turns: a model this small copies a pattern far better than it follows a rule.
        var msgs: [Message] = []
        for (q, r, t) in TitleEngine.examples {
            msgs.append(Message(role: .user, content: TitleEngine.request(question: q, reply: r)))
            msgs.append(Message(role: .assistant, content: t))
        }
        msgs.append(Message(role: .user, content: TitleEngine.request(question: question, reply: reply)))
        let a = try template.apply(system: TitleEngine.instructions, messages: msgs, tools: [], thinking: false)
        var out = ""
        var p = SamplingParams(); p.temperature = 0.2; p.maxTokens = 16
        _ = try engine.generate(prompt: a.prompt, images: [], addSpecial: true, stops: a.stops + ["\n"], params: p, onProgress: { _ in }, onPiece: { out += $0 })
        lastRaw = out
        // A model this small sometimes just repeats the conversation; that is not a title.
        guard let t = TitleEngine.clean(out), t.split(separator: " ").count <= 8,
              !t.contains(". "), !t.contains("?"), !t.contains("!"),          // a sentence, not a title
              !reply.lowercased().hasPrefix(t.lowercased()), !question.lowercased().hasPrefix(t.lowercased()) else { return nil }
        return t
    }

    static let instructions = "You write titles for chat conversations. Reply with the title only: 2 to 5 words, no quotation marks, no ending punctuation."

    static let examples = [
        ("how long do i boil an egg so the yolk is still runny", "For a runny yolk, boil a large egg for 6 minutes, then cool it in ice water.", "Soft-Boiled Egg Timing"),
        ("Can you explain what a mortgage escrow account is?", "An escrow account is held by your lender to pay property taxes and insurance on your behalf.", "Mortgage Escrow Accounts"),
        ("fix this: for i in range(10) print(i)", "You are missing a colon after the range call:\n```python\nfor i in range(10):\n    print(i)\n```", "Python Loop Syntax Fix"),
    ]

    static func request(question: String, reply: String) -> String {
        "User: \(question.prefix(400))\n\nAssistant: \(reply.prefix(400))\n\nTitle for this conversation, 2 to 5 words:"
    }

    /// First line, without quotes, markdown or a "Title:" label, capped at 48 characters.
    static func clean(_ raw: String) -> String? {
        var line = raw.split(separator: "\n").first.map(String.init) ?? ""
        let junk = CharacterSet(charactersIn: " \"'“”‘’*#.:")
        line = line.trimmingCharacters(in: junk)
        line = line.replacingOccurrences(of: "^title\\s*[:\\-–]\\s*", with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: junk)   // "Title: …", not "Title IX …"
        return line.isEmpty ? nil : String(line.prefix(48))
    }
}
