import Foundation
import SwiftUI

/// One open conversation: owns its messages, drives generation and the tool loop, saves after every turn.
@MainActor
final class ChatSession: ObservableObject, Identifiable {
    unowned let app: AppModel
    @Published var meta: ConversationMeta
    @Published var messages: [Message]
    @Published var generating = false
    @Published var phase = ""              // "Reading…", "Thinking…", tool names
    @Published var progress: Double?       // prompt reading progress
    @Published var streamingID: UUID?
    @Published var error: String?
    @Published var temporary = false       // not written to disk

    @Published private var windowStart = 0  // first message still inside the context window
    private var task: Task<Void, Never>?
    let engine = EngineService.shared

    nonisolated var id: UUID { conversationID }
    private nonisolated let conversationID: UUID

    init(app: AppModel, conversation: Conversation) {
        self.app = app
        meta = conversation.meta
        messages = conversation.messages
        conversationID = conversation.meta.id
    }

    var persona: Persona { app.persona(meta.personaID) }

    func save() {
        meta.updated = Date()
        if let last = messages.last(where: { !$0.content.isEmpty }) { meta.preview = String(last.content.prefix(120)) }
        guard !temporary else { return }
        app.store.saveConversation(Conversation(meta: meta, messages: messages))
        app.update(meta)
    }

    func stop() { engine.cancel() }

    // MARK: sending

    func send(_ text: String, attachments: [Attachment] = [], speak: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generating, !(trimmed.isEmpty && attachments.isEmpty) else { return }
        messages.append(Message(role: .user, content: trimmed, attachments: attachments))
        if meta.title == "New chat" {
            let base = trimmed.isEmpty ? (attachments.first?.name ?? "Image") : trimmed
            meta.title = String(base.split(separator: "\n").first?.prefix(48) ?? "Chat")
        }
        save()
        run(speak: speak)
    }

    func regenerate() {
        guard !generating, let i = messages.lastIndex(where: { $0.role == .user }) else { return }
        // If tools already ran this turn, keep their results and only redo the final answer,
        // so a reminder or event is not created twice.
        if let last = messages.last, last.role == .assistant, last.toolCalls.isEmpty,
           messages[(i + 1)...].contains(where: { $0.role == .tool }) {
            messages.removeLast()
        } else {
            messages.removeSubrange((i + 1)...)
        }
        run(speak: false)
    }

    func editLast(_ text: String) {
        guard !generating, let i = messages.lastIndex(where: { $0.role == .user }) else { return }
        messages.removeSubrange((i + 1)...)
        messages[i].content = text
        run(speak: false)
    }

    private func run(speak: Bool) {
        generating = true
        error = nil
        task = Task { [weak self] in
            guard let self else { return }
            let bg = UIApplication.shared.beginBackgroundTask { [weak self] in self?.stop() }
            await self.assistantLoop(speak: speak)
            self.generating = false; self.phase = ""; self.progress = nil; self.streamingID = nil
            self.save()
            UIApplication.shared.endBackgroundTask(bg)
        }
    }

    private func activeTools() -> [ToolSpec] {
        app.settings.toolsEnabled ? ToolRegistry.specs(app.settings.tools) : []
    }

    private func assistantLoop(speak: Bool) async {
        let settings = app.settings
        let think = settings.think
        let system = app.systemPrompt(for: persona)
        let tools = activeTools()
        speakStream = speak
        Speaker.shared.muted = false
        if speak { Speaker.shared.beginStream(settings: settings) }
        defer { if speak { speakStream = false; Speaker.shared.endStream() } }
        do {
            phase = "Loading model…"
            try await engine.ensureLoaded(context: settings.contextSize)
            for step in 0..<6 {
                if step > 0 { phase = "Loading model…"; try await engine.ensureLoaded(context: settings.contextSize) }   // a tool may have unloaded it
                let reply = Message(role: .assistant)
                spokenLen = 0
                messages.append(reply)
                let idx = messages.count - 1
                streamingID = reply.id
                let stats = try await generateInto(index: idx, system: system, tools: tools, think: think, params: settings.sampling)
                messages[idx].stats = stats
                engineLog(String(format: "turn: read %d new of %d tok in %.1fs | wrote %d tok at %.1f tok/s | stop=%@ | footprint %d MB | tools=%@",
                                 stats.newPromptTokens, stats.promptTokens, stats.promptSeconds, stats.tokens, stats.tokensPerSecond, stats.stop, footprintMB(),
                                 messages[idx].toolCalls.map(\.name).joined(separator: ",")))
                if !messages[idx].content.isEmpty { engineLog("reply: " + messages[idx].content.replacingOccurrences(of: "\n", with: "\\n").prefix(400)) }
                streamingID = nil
                let calls = messages[idx].toolCalls
                if calls.isEmpty || stats.stop == "cancelled" || step == 5 {
                    if messages[idx].content.isEmpty && calls.isEmpty && stats.stop == "length" {
                        messages[idx].content = "_(Stopped at the reply length limit before an answer. Raise \"Max reply length\" in Settings or use a lighter thinking mode.)_"
                    }
                    if stats.stop == "context" {
                        messages[idx].content += "\n\n_(The context window filled up here. Send another message to continue; older turns will be dropped.)_"
                    }
                    if speak {
                        if stats.stop != "cancelled" { speakNewSentences(messages[idx].content, final: true) }
                    } else if settings.autoSpeak { Speaker.shared.speak(messages[idx].content, settings: settings) }
                    break
                }
                save()
                for call in calls {
                    phase = ToolRegistry.label(call.name)
                    let result = await ToolRegistry.execute(call, app: app)
                    engineLog("tool \(call.name) -> " + result.text.replacingOccurrences(of: "\n", with: " | ").prefix(200))
                    var tm = Message(role: .tool, content: result.text, toolName: call.name)
                    tm.attachments = result.attachments
                    tm.imageIDs = result.imageIDs
                    messages.append(tm)
                }
                save()
            }
        } catch let e as EngineError {
            if case .cancelled = e {} else { fail("\(e)") }
        } catch { fail("\(error)") }
    }

    private func fail(_ msg: String) {
        error = msg
        if let last = messages.last, last.role == .assistant, last.content.isEmpty, last.toolCalls.isEmpty { messages.removeLast() }
    }

    /// Generates into messages[index], shrinking the window and retrying if the context overflows.
    private func generateInto(index: Int, system: String, tools: [ToolSpec], think: ThinkMode, params: SamplingParams) async throws -> GenStats {
        let store = app.store
        let gid = UUID()
        messages[index].genID = gid
        let mid = messages[index].id
        while true {
            let window = Array(messages[windowStart..<index])
            let segments = PromptRenderer.render(system: system, tools: tools, think: think, messages: window) { store.imageData($0.id) }
            phase = "Reading…"; progress = 0
            let acc = RawAccumulator()
            appliedLen = 0
            do {
                let stats = try await engine.generate(segments: segments, genID: gid, params: params, onProgress: { p in
                    Task { @MainActor [weak self] in self?.progress = p < 1 ? p : nil }
                }, onPiece: { piece in
                    let raw = acc.append(piece)
                    Task { @MainActor [weak self] in self?.apply(raw: raw, to: mid, think: think) }
                })
                apply(raw: acc.value, to: mid, think: think)
                return stats
            } catch EngineError.contextOverflow {
                // Drop the oldest turns (about half), always keeping the latest user turn.
                let lastUser = messages[..<index].lastIndex { $0.role == .user } ?? windowStart
                guard windowStart < lastUser else {
                    throw EngineError.loadFailed("this message is too long for the \(app.settings.contextSize)-token context. Raise the context size in Settings or shorten it.")
                }
                var next = windowStart + max(1, (lastUser - windowStart + 1) / 2)
                while next < lastUser && messages[next].role != .user { next += 1 }
                windowStart = min(next, lastUser)
            }
        }
    }

    /// Length of the newest streamed text shown. Streamed updates hop to the main actor one task per piece and can
    /// arrive out of order; an older, shorter one must not replace newer text (that makes the reply flicker).
    private var appliedLen = 0
    /// Voice mode: speak the reply sentence by sentence while it is still being written.
    private var speakStream = false
    private var spokenLen = 0

    private func speakNewSentences(_ content: String, final: Bool) {
        guard content.count > spokenLen else { return }
        let tail = String(content.dropFirst(spokenLen))
        var end = tail.endIndex
        if !final {
            let re = try? NSRegularExpression(pattern: "[.!?:][\"')\\]*]*\\s|\n")
            guard let m = re?.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)).last, let r = Range(m.range, in: tail) else { return }
            end = r.upperBound
            // wait for a code block to close rather than reading half of it
            if content.prefix(spokenLen + tail.distance(from: tail.startIndex, to: end)).components(separatedBy: "```").count % 2 == 0 { return }
        }
        let chunk = String(tail[..<end])
        spokenLen += chunk.count
        Speaker.shared.enqueue(chunk)
    }

    private func apply(raw: String, to id: UUID, think: ThinkMode) {
        guard raw.utf8.count >= appliedLen, let i = messages.lastIndex(where: { $0.id == id }) else { return }
        appliedLen = raw.utf8.count
        let p = PromptRenderer.parse(raw: raw, thinking: think != .off)
        if ProcessInfo.processInfo.environment["GARTH_TRACE"] != nil {
            let old = messages[i].content, ob = MarkdownParser.parse(old).count, nb = MarkdownParser.parse(p.content).count
            let ol = old.components(separatedBy: "\n").count, nl = p.content.components(separatedBy: "\n").count
            if p.content.count < old.count || nb < ob || nl < ol || !p.content.hasPrefix(old) {
                engineLog("TRACE shrink chars \(old.count)->\(p.content.count) blocks \(ob)->\(nb) lines \(ol)->\(nl) tail=\(String(old.suffix(24)).debugDescription) -> \(String(p.content.suffix(24)).debugDescription)")
            }
        }
        messages[i].reasoning = p.reasoning
        messages[i].content = p.content
        messages[i].toolCalls = p.toolCalls
        if speakStream { speakNewSentences(p.content, final: false) }
        progress = nil
        phase = p.thinkingOpen ? "Thinking…" : (p.toolCalls.isEmpty ? "" : "Calling tool…")
    }

    var trimmedCount: Int { windowStart }

    // MARK: export

    func exportMarkdown() -> String {
        var s = "# \(meta.title)\n\n"
        for m in messages {
            switch m.role {
            case .user: s += "**You:** \(m.content)\n\n"
            case .assistant: if !m.content.isEmpty { s += "**Garth:** \(m.content)\n\n" }
            case .tool: break
            }
        }
        return s
    }
}

/// Collects streamed text off the main thread.
final class RawAccumulator: @unchecked Sendable {
    private var text = ""
    private let lock = NSLock()
    func append(_ s: String) -> String { lock.lock(); defer { lock.unlock() }; text += s; return text }
    var value: String { lock.lock(); defer { lock.unlock() }; return text }
}
