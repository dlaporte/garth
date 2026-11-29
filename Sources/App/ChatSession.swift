import Foundation
import SwiftUI

/// One open conversation: owns its messages, drives generation and the tool loop, saves after every turn.
@MainActor
final class ChatSession: ObservableObject, Identifiable {
    unowned let app: AppModel
    @Published var meta: ConversationMeta
    @Published var messages: [Message]
    @Published var generating = false
    @Published var phase = ""              // a musing while reading, "Thinking…", tool names
    @Published var progress: Double?       // prompt reading progress
    @Published var streamingID: UUID?
    @Published var error: String?
    @Published var temporary = false       // not written to disk

    @Published private var windowStart = 0  // first message still inside the context window
    /// What the messages before `windowStart` said, written by the model before they left its window. Empty when they were just dropped.
    @Published private(set) var summary = ""
    /// How full the window may get before the older half is summarised. There must still be room to write the summary.
    nonisolated static let summariseAt = 0.8
    private var cancel = CancelToken()      // this turn's stop request
    let engine = EngineService.shared

    nonisolated var id: UUID { conversationID }
    private nonisolated let conversationID: UUID

    init(app: AppModel, conversation: Conversation) {
        self.app = app
        meta = conversation.meta
        messages = conversation.messages
        conversationID = conversation.meta.id
        windowStart = min(max(0, conversation.windowStart ?? 0), max(0, conversation.messages.count - 1))
        summary = windowStart > 0 ? conversation.summary ?? "" : ""
    }

    var persona: Persona { app.persona(meta.personaID) }

    func save() {
        meta.updated = Date()
        if let last = messages.last(where: { !$0.content.isEmpty }) { meta.preview = String(last.content.prefix(120)) }
        saveQuietly()
    }

    /// Stops this chat's reply, wherever it is: loading, reading, writing or running a tool. Other chats are untouched.
    func stop() { cancel.cancel(); appleWork?.cancel() }

    // MARK: sending

    func send(_ text: String, attachments: [Attachment] = [], speak: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generating, !(trimmed.isEmpty && attachments.isEmpty) else { return }
        messages.append(Message(role: .user, content: trimmed, attachments: attachments))
        if meta.title == "New chat" {
            let base = trimmed.isEmpty ? (attachments.first?.name ?? "Image") : trimmed
            meta.title = String(base.split(separator: "\n").first?.prefix(48) ?? "Chat")
            meta.titleIsDraft = true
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
            discard(after: i)
        }
        run(speak: false)
    }

    func editLast(_ text: String) {
        guard !generating, let i = messages.lastIndex(where: { $0.role == .user }) else { return }
        discard(after: i)
        messages[i].content = text
        run(speak: false)
    }

    /// Drops everything after message `i`, with the images those messages produced.
    private func discard(after i: Int) {
        app.store.deleteImages(of: Array(messages[(i + 1)...]))
        messages.removeSubrange((i + 1)...)
        if windowStart > i { windowStart = 0; summary = "" }      // the chat was cut back to before the window: start it over
    }

    private func run(speak: Bool) {
        generating = true
        error = nil
        cancel = CancelToken()
        Task { [weak self] in
            guard let self else { return }
            // Ends itself if iOS calls time, so the app is not killed for holding it.
            var bg = UIBackgroundTaskIdentifier.invalid
            let end = { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid } }
            bg = UIApplication.shared.beginBackgroundTask { [weak self] in self?.stop(); end() }
            // test hook: the most graphics memory held at any moment of the turn (a photo's processing can peak above where it ends)
            let peak = ProcessInfo.processInfo.environment["GARTH_TRACE"] == nil ? nil : Task { () -> Int in
                var top = 0
                while !Task.isCancelled { top = max(top, MemoryGauge.graphicsMB()); try? await Task.sleep(for: .milliseconds(150)) }
                return top
            }
            await self.assistantLoop(speak: speak)
            if let peak { peak.cancel(); let top = await peak.value; engineLog("memory peak: graphics \(top) MB; now " + MemoryGauge.describe()) }
            // a stopped or failed turn leaves no empty reply behind
            if let last = self.messages.last, last.role == .assistant, last.content.isEmpty, last.toolCalls.isEmpty { self.messages.removeLast() }
            self.generating = false; self.phase = ""; self.progress = nil; self.streamingID = nil
            self.save()
            end()
            await self.retitle()
        }
    }

    /// Replaces the first-words title with a short one from the titling model. Without that model the
    /// first words stay. A title the user typed is never touched.
    @discardableResult
    func retitle() async -> Bool {
        // The latest exchange, not the first: a chat that opens with "Hi" has nothing to name until later.
        guard meta.titleIsDraft == true, !temporary, Titler.shared.ready,
              let q = messages.last(where: { $0.role == .user && !$0.content.isEmpty })?.content,
              let a = messages.last(where: { $0.role == .assistant && !$0.content.isEmpty })?.content else { return false }
        let title = await Titler.shared.title(question: q, reply: a)
        guard meta.titleIsDraft == true, !temporary else { return false }
        guard let title else {
            if messages.count >= 12 { meta.titleIsDraft = nil; saveQuietly() }   // the first words will do
            return false
        }
        meta.title = title
        meta.titleIsDraft = nil
        saveQuietly()
        return true
    }

    /// Writes the chat without counting it as used just now.
    func saveQuietly() {
        guard !temporary else { return }
        app.store.saveConversation(Conversation(meta: meta, messages: messages, windowStart: windowStart > 0 ? windowStart : nil, summary: summary.isEmpty ? nil : summary))
        app.update(meta)
    }

    private func assistantLoop(speak: Bool) async {
        let settings = app.settings
        guard let model = app.library.active else { fail("No model is installed yet. Add one from Models."); return }
        let think = model.supportsThinking ? settings.think : .off
        let system = app.systemPrompt(for: persona)
        let tools = app.tools(for: model)
        let summarises = model.kind == .gguf && settings.autoCompact
        let sampling = app.library.sampling(for: model, maxTokens: settings.maxTokens)
        meta.modelName = model.name; meta.modelID = model.id
        speakStream = speak
        Speaker.shared.muted = false
        if speak { Speaker.shared.beginStream(settings: settings) }
        defer { if speak { speakStream = false; Speaker.shared.endStream() }; engineLog("turn finished") }
        do {
            phase = "Loading model…"
            try await engine.ensureLoaded()
            if cancel.isCancelled { return }
            if model.kind == .apple {
                try await appleTurn(model, system: system, tools: tools, params: sampling, speak: speak)
                return
            }
            for step in 0..<6 {
                if step > 0 {       // a tool may have unloaded the model
                    phase = "Loading model…"; try await engine.ensureLoaded()
                    if cancel.isCancelled { return }
                }
                let reply = Message(role: .assistant)
                spokenLen = 0
                messages.append(reply)
                let idx = messages.count - 1
                streamingID = reply.id
                let stats = try await generateInto(index: idx, system: system, tools: tools, think: think, params: sampling)
                if stats.tokensPerSecond > 0, stats.tokens >= 24 { var m = app.library.active ?? model; m.measuredTPS = stats.tokensPerSecond; app.library.update(m) }
                messages[idx].stats = stats
                engineLog(MemoryGauge.describe())
                engineLog(String(format: "turn: read %d new of %d tok in %.1fs | wrote %d tok at %.1f tok/s | stop=%@ | footprint %d MB | tools=%@",
                                 stats.newPromptTokens, stats.promptTokens, stats.promptSeconds, stats.tokens, stats.tokensPerSecond, stats.stop.rawValue, footprintMB(),
                                 messages[idx].toolCalls.map(\.name).joined(separator: ",")))
                if !messages[idx].content.isEmpty { engineLog("reply: " + messages[idx].content.replacingOccurrences(of: "\n", with: "\\n").prefix(400)) }
                streamingID = nil
                let calls = messages[idx].toolCalls
                // Calls that will not be run are dropped: a call with no result would confuse every later turn.
                // A reply cut off by the length or context limit may hold half a call, which must never run.
                let cut = stats.stop == .cancelled || stats.stop == .length || stats.stop == .context
                if !calls.isEmpty, cut || step == 5 {
                    messages[idx].toolCalls = []
                    if step == 5 { messages[idx].content += (messages[idx].content.isEmpty ? "" : "\n\n") + "_(Stopped after several tool steps without a final answer. Ask again to continue.)_" }
                }
                if calls.isEmpty || cut || step == 5 {
                    if messages[idx].content.isEmpty && stats.stop == .length {
                        messages[idx].content = "_(Stopped at the reply length limit before an answer. Raise \"Max reply length\" in Settings or use a lighter thinking mode.)_"
                    }
                    if stats.stop == .context {
                        messages[idx].content += "\n\n_(The context window filled up here. Send another message to continue; older messages will leave the window.)_"
                    }
                    if speak {
                        if stats.stop != .cancelled { speakNewSentences(messages[idx].content, final: true) }
                    } else if settings.autoSpeak, stats.stop != .cancelled { Speaker.shared.speak(messages[idx].content, settings: settings) }
                    if summarises, !cut, stats.contextSize > 0, Double(stats.contextUsed) / Double(stats.contextSize) >= ChatSession.summariseAt {
                        save()
                        await summariseOlder(system: system, tools: tools, params: sampling)
                    }
                    break
                }
                save()
                for call in calls {
                    // every call gets a result, so the transcript stays well formed even when stopped part-way
                    messages.append(cancel.isCancelled ? Message(role: .tool, content: "Not run: the user stopped the reply.", toolName: call.name) : await runTool(call))
                }
                save()
                if cancel.isCancelled { return }
            }
        } catch let e as EngineError {
            if case .cancelled = e {} else { fail("\(e)") }
        } catch { fail("\(error)") }
    }

    // MARK: Apple's models
    // Apple's framework runs the whole turn itself, including tool calls, so this mirrors the loop above from its callbacks.

    private var appleWork: Task<(stats: GenStats, text: String), Error>?
    private var appleCurrent: UUID?

    private func appleTurn(_ model: ModelRef, system: String, tools: [ToolSpec], params: SamplingParams, speak: Bool) async throws {
        guard let ui = messages.lastIndex(where: { $0.role == .user }) else { return }
        let store = app.store
        let flat: (Message) -> Message = { m in       // documents travel as text; images separately
            var c = m; var t = m
            t.attachments = m.attachments.filter { $0.kind == .document }
            c.content = m.role == .user ? PromptRenderer.userText(t) : m.content
            return c
        }
        while true {
            // Tool results already gathered this turn (regenerate) are reused rather than run again.
            let kept = Array(messages[(ui + 1)...])
            var history = messages[windowStart..<ui].map(flat)
            var prompt = flat(messages[ui])
            if !kept.isEmpty { history += [prompt] + kept; prompt = Message(role: .user, content: "Answer my last message using the tool results above.") }
            let images = messages[ui].attachments.filter { $0.kind == .image }.compactMap { store.imageData($0.id) }
            let reply = Message(role: .assistant)
            messages.append(reply)
            appleCurrent = reply.id; streamingID = reply.id; spokenLen = 0
            phase = "Thinking…"; progress = nil
            let epoch = EpochBox()
            let work = Task { [weak self] in
                try await AppleEngine.respond(system: system, history: history, prompt: prompt, images: images, tools: tools, params: params,
                    runTool: { call in
                        epoch.bump()
                        return await self?.appleTool(call) ?? "Error: the chat was closed."
                    }, onText: { text in
                        let e = epoch.value
                        Task { @MainActor [weak self] in
                            guard let self, e == epoch.value, let id = self.appleCurrent, let i = self.messages.lastIndex(where: { $0.id == id }) else { return }
                            self.messages[i].content = text
                            self.phase = ""
                            if self.speakStream { self.speakNewSentences(text, final: false) }
                        }
                    })
            }
            appleWork = work
            do {
                let (stats, text) = try await work.value
                appleWork = nil
                epoch.bump()                                    // late streamed text must not overwrite the final answer
                if let id = appleCurrent, let i = messages.lastIndex(where: { $0.id == id }) {
                    if !text.isEmpty { messages[i].content = text }     // the last streamed update may still be in flight
                    messages[i].stats = stats
                    engineLog("apple reply: " + messages[i].content.replacingOccurrences(of: "\n", with: "\\n").prefix(300))
                    if speak { speakNewSentences(messages[i].content, final: true) }
                    else if app.settings.autoSpeak { Speaker.shared.speak(messages[i].content, settings: app.settings) }
                }
                streamingID = nil
                return
            } catch EngineError.contextOverflow {
                appleWork = nil
                // Only the unfinished reply goes; tools that already ran keep their results, so nothing runs twice.
                if let last = messages.last, last.role == .assistant, last.toolCalls.isEmpty { messages.removeLast() }
                guard windowStart < ui else { throw EngineError.failed("this message is too long for \(model.name). Shorten it or use another model.") }
                var next = windowStart + max(1, (ui - windowStart + 1) / 2)
                while next < ui && messages[next].role != .user { next += 1 }
                windowStart = min(next, ui)
            } catch {
                appleWork = nil
                streamingID = nil
                throw error
            }
        }
    }

    private func appleTool(_ call: ToolCall) async -> String {
        if let id = appleCurrent, let i = messages.lastIndex(where: { $0.id == id }) { messages[i].toolCalls.append(call) }
        let tm = await runTool(call)
        messages.append(tm)
        let next = Message(role: .assistant)
        messages.append(next)
        appleCurrent = next.id; streamingID = next.id; spokenLen = 0
        phase = "Thinking…"
        save()
        return tm.content
    }

    /// Runs one tool call and returns its result as a transcript message.
    private func runTool(_ call: ToolCall) async -> Message {
        phase = ToolRegistry.label(call.name)
        let result = await ToolRegistry.execute(call, app: app, chat: id)
        engineLog("tool \(call.name) \(call.arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.prefix(80))" }.joined(separator: ", ")) -> " + result.text.replacingOccurrences(of: "\n", with: " | ").prefix(200))
        var tm = Message(role: .tool, content: result.text, toolName: call.name)
        tm.attachments = result.attachments
        tm.imageIDs = result.imageIDs
        tm.failed = result.failed
        return tm
    }

    /// Before the window fills: has the model write down what the conversation has covered, then lets the older half
    /// leave the window. The conversation is still in the model's memory at this point, so the only wait is the writing.
    /// The saved chat keeps every message. If this fails or is stopped, nothing changes and the older messages are
    /// simply dropped when the window does fill.
    private func summariseOlder(system: String, tools: [ToolSpec], params: SamplingParams) async {
        // The note covers everything so far, so only the latest exchanges stay beside it: the last two, or just the last
        // when two would still be most of the window. What stays has to be read again, and reading is the slow part.
        let users = messages.indices.filter { $0 >= windowStart && messages[$0].role == .user }
        guard let lastUser = users.last, windowStart < lastUser else { return }
        let size = { (from: Int) in self.messages[from...].reduce(0) { $0 + $1.content.count } }
        let all = max(1, size(windowStart))
        var next = users.count >= 2 ? users[users.count - 2] : lastUser
        if size(next) * 2 > all { next = lastUser }
        guard next > windowStart, size(next) * 2 <= all else { engineLog("summary skipped: the latest exchange alone is most of the window"); return }
        phase = "Compacting earlier messages…"; progress = nil
        let ask = Message(role: .user, content: "Before we go on, write a note for your own later reference, in under 120 words. First line: anything I asked you to remember, word for word. Then: each topic we covered and any decision or number that matters, one short line each, from the first to the latest. Include anything from an earlier summary at the start of our conversation. Do not use any tools. Write only the note.")
        let window = withSummary(Array(messages[windowStart...])) + [ask]
        var short = params; short.maxTokens = min(params.maxTokens, 260)
        let store = app.store
        let acc = RawAccumulator()
        let onPiece: @Sendable (String) -> Void = { _ = acc.append($0) }
        let t0 = Date()
        do {
            let template = EngineService.mock ? nil : engine.template
            let stats: GenStats
            if let template {
                var images: [Data] = []
                let vision = engine.visionAvailable
                let msgs = window.map { m -> Message in
                    var m = m
                    m.attachments = m.attachments.filter { a in
                        guard a.kind == .image else { return true }
                        guard vision, m.role != .tool || template.supportsTools, let d = store.imageData(a.id) else { return false }
                        images.append(d); return true
                    }
                    return m
                }
                stats = try await engine.generate(system: system, messages: msgs, images: images, tools: tools, thinking: false,
                                                  stops: app.library.active.flatMap { app.library.profile(for: $0)?.stops } ?? [], params: short, cancel: cancel, onProgress: { _ in }, onPiece: onPiece)
            } else {
                let segments = PromptRenderer.render(system: system, tools: tools, think: .off, messages: window) { store.imageData($0.id) }
                stats = try await engine.generate(segments: segments, genID: UUID(), params: short, cancel: cancel, onProgress: { _ in }, onPiece: onPiece)
            }
            let p = parser?(acc.value, false) ?? PromptRenderer.parse(raw: acc.value, thinking: false, partial: false)
            let text = p.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cancel.isCancelled, stats.stop == .eos || stats.stop == .stop, p.toolCalls.isEmpty, text.count >= 40 else {
                engineLog("summary not used (stop=\(stats.stop.rawValue), \(text.count) chars)"); return
            }
            summary = text
            windowStart = next
            engineLog(String(format: "summary: %d messages left the window, %d chars written in %.1fs: %@", next, text.count, Date().timeIntervalSince(t0), String(text.replacingOccurrences(of: "\n", with: " ").prefix(900))))
            saveQuietly()
        } catch { engineLog("summary failed: \(error)") }
    }

    /// The window as the model is shown it: the summary of what came before rides at the head of the first message.
    /// It is kept out of the instructions on purpose, so those stay in the model's memory (and in their saved copy,
    /// which is what makes a chat start fast) when the summary changes.
    private func withSummary(_ window: [Message]) -> [Message] {
        guard !summary.isEmpty, let i = window.firstIndex(where: { $0.role == .user }) else { return window }
        var w = window
        w[i].content = "(Earlier in this conversation, summarised by you. You can no longer see those messages.)\n\(summary)\n(End of summary.)\n\n" + w[i].content
        return w
    }

    private func fail(_ msg: String) { error = msg; engineLog("failed: " + msg) }

    /// Generates into messages[index], shrinking the window and retrying if the context overflows.
    private func generateInto(index: Int, system: String, tools: [ToolSpec], think: ThinkMode, params: SamplingParams) async throws -> GenStats {
        let store = app.store
        let gid = UUID()
        messages[index].genID = gid
        let mid = messages[index].id
        // A model with its own chat template is rendered and parsed by the runtime; Bonsai keeps its tuned format.
        let template = EngineService.mock ? nil : engine.template
        parser = template.map { t in { raw, partial in t.parse(raw, partial: partial) } }
        let vision = engine.visionAvailable
        while true {
            let window = withSummary(Array(messages[windowStart..<index]))
            let musing = Musing.random()        // shown while the model reads the conversation, before it writes
            phase = musing; progress = 0
            // A long read with little conversation to read can only be the model's instructions: say so, since it looks like a stall.
            // a photo also takes a while to take in, and then the wait is the photo, not the instructions
            let looking = window.last(where: { $0.role == .user })?.attachments.contains { $0.kind == .image } ?? false
            if looking || window.reduce(0, { $0 + $1.content.count }) < 2000 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    if let self, self.generating, self.phase == musing, self.messages.indices.contains(index), self.messages[index].id == mid {
                        self.phase = looking ? "Looking at the photo…" : "Reading instructions…"
                    }
                }
            }
            let acc = RawAccumulator()
            appliedLen = 0
            let onProgress: @Sendable (Double) -> Void = { p in Task { @MainActor [weak self] in self?.progress = p < 1 ? p : nil } }
            let onPiece: @Sendable (String) -> Void = { piece in
                let raw = acc.append(piece)
                Task { @MainActor [weak self] in self?.apply(raw: raw, to: mid, think: think) }
            }
            do {
                let stats: GenStats
                if template != nil {
                    var images: [Data] = []
                    let toolTurns = template?.supportsTools ?? false
                    let msgs = window.map { m -> Message in
                        var m = m
                        m.attachments = m.attachments.filter { a in
                            guard a.kind == .image else { return true }
                            // a template without tool turns drops them, so their images must not be sent either
                            guard vision, m.role != .tool || toolTurns, let d = store.imageData(a.id) else { return false }
                            images.append(d); return true
                        }
                        return m
                    }
                    stats = try await engine.generate(system: system, messages: msgs, images: images, tools: tools, thinking: think != .off,
                                                      stops: app.library.active.flatMap { app.library.profile(for: $0)?.stops } ?? [], params: params, cancel: cancel, onProgress: onProgress, onPiece: onPiece)
                } else {
                    let segments = PromptRenderer.render(system: system, tools: tools, think: think, messages: window) { store.imageData($0.id) }
                    stats = try await engine.generate(segments: segments, genID: gid, params: params, cancel: cancel, onProgress: onProgress, onPiece: onPiece)
                }
                apply(raw: acc.value, to: mid, think: think, final: true)
                return stats
            } catch EngineError.contextOverflow {
                // Drop the oldest turns (about half), always keeping the latest user turn.
                let lastUser = messages[..<index].lastIndex { $0.role == .user } ?? windowStart
                guard windowStart < lastUser else {
                    throw EngineError.failed("this message is too long for the \(engine.loadedContext)-token context window. Shorten it, or choose a larger window in this model's options if one is offered.")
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
    /// Set for models that use their own chat template: splits raw output into thinking, answer and tool calls.
    private var parser: ((String, Bool) -> PromptRenderer.Parsed)?
    /// Voice mode: speak the reply sentence by sentence while it is still being written.
    private var speakStream = false
    private var spokenLen = 0

    private static let sentenceEnd = try! NSRegularExpression(pattern: "[.!?:][\"')\\]*]*\\s|\n")

    private func speakNewSentences(_ content: String, final: Bool) {
        guard content.count > spokenLen else { return }
        let tail = String(content.dropFirst(spokenLen))
        var end = tail.endIndex
        if !final {
            guard let m = ChatSession.sentenceEnd.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)).last, let r = Range(m.range, in: tail) else { return }
            end = r.upperBound
            // wait for a code block to close rather than reading half of it
            if content.prefix(spokenLen + tail.distance(from: tail.startIndex, to: end)).components(separatedBy: "```").count % 2 == 0 { return }
        }
        let chunk = String(tail[..<end])
        spokenLen += chunk.count
        Speaker.shared.enqueue(chunk)
    }

    private func apply(raw: String, to id: UUID, think: ThinkMode, final: Bool = false) {
        guard raw.utf8.count >= appliedLen, let i = messages.lastIndex(where: { $0.id == id }) else { return }
        appliedLen = final ? .max : raw.utf8.count       // nothing streamed may replace the finished text
        let p = parser?(raw, !final) ?? PromptRenderer.parse(raw: raw, thinking: think != .off, partial: !final)
        if ProcessInfo.processInfo.environment["GARTH_TRACE"] != nil {
            if final { engineLog("raw: " + raw.replacingOccurrences(of: "\n", with: "\\n").prefix(600)) }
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
    var summarised: Bool { windowStart > 0 && !summary.isEmpty }
}

/// Counts tool calls within one Apple turn, so text streamed before a call is not written after it.
final class EpochBox: @unchecked Sendable {
    private var n = 0
    private let lock = NSLock()
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// Collects streamed text off the main thread.
final class RawAccumulator: @unchecked Sendable {
    private var text = ""
    private let lock = NSLock()
    func append(_ s: String) -> String { lock.lock(); defer { lock.unlock() }; text += s; return text }
    var value: String { lock.lock(); defer { lock.unlock() }; return text }
}

/// What the status line says while the model reads before it writes: a different word each time, some of them plain
/// ways of saying "thinking", some playful, some made up.
enum Musing {
    static let words = [
        // thinking, more or less
        "Pondering", "Mulling", "Considering", "Reflecting", "Contemplating", "Deliberating", "Musing", "Ruminating", "Reasoning", "Weighing",
        "Puzzling", "Cogitating", "Chewing it over", "Turning it over", "Working it out", "Figuring", "Studying", "Surveying", "Digesting", "Gathering thoughts",
        // playful
        "Noodling", "Percolating", "Marinating", "Simmering", "Brewing", "Stewing", "Tinkering", "Rummaging", "Untangling", "Connecting dots",
        "Consulting the leaves", "Herding thoughts", "Dusting off neurons", "Squinting at it", "Stroking chin", "Pacing thoughtfully", "Sharpening pencils", "Reticulating splines", "Counting on fingers", "Warming up",
        "Pruning branches", "Watering ideas", "Raking the gravel", "Composting", "Putting down roots", "Photosynthesising",
        // invented
        "Garthing", "Thinkulating", "Ponderizing", "Cogitizing", "Mullifying", "Brainwrangling", "Noodlifying", "Thoughtsmithing", "Wonderating", "Ideafying",
        "Bonsaiing", "Cerebrating", "Synapsing", "Percolizing", "Ruminizing", "Whirring", "Hmmming", "Deducifying",
    ]
    static func random() -> String { (words.randomElement() ?? "Thinking") + "…" }
}
