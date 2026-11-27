import Foundation
#if canImport(FoundationModels)
import FoundationModels
import ImageIO
#endif

/// Apple's built-in models (on-device, and Private Cloud Compute on iOS 27) as a second engine.
/// The framework owns the tool loop and the prompt format; the app still owns the history, so
/// every call builds a fresh session from it.
enum AppleEngine {
    enum Which: Sendable { case onDevice, cloud }

    /// nil when usable; otherwise a short plain-language reason.
    static func unavailableReason(_ which: Which) -> String? {
        #if canImport(FoundationModels)
        switch which {
        case .onDevice:
            guard #available(iOS 26.0, macOS 26.0, *) else { return "Needs iOS 26." }
            guard case .unavailable(let why) = SystemLanguageModel.default.availability else { return nil }
            switch why {
            case .deviceNotEligible: return "This iPhone does not support Apple Intelligence."
            case .appleIntelligenceNotEnabled: return "Apple Intelligence is turned off in Settings."
            case .modelNotReady: return "The model is still downloading."
            @unknown default: return "Apple Intelligence is not available right now."
            }
        case .cloud:
            guard #available(iOS 27.0, macOS 27.0, *) else { return "Needs iOS 27." }
            guard cloudEntitled else { return "This build is not approved for Private Cloud Compute. Apple grants that access per developer account, on request." }
            guard case .unavailable(let why) = PrivateCloudComputeLanguageModel().availability else { return nil }
            switch why {
            case .deviceNotEligible: return "This iPhone does not support Apple Intelligence."
            case .systemNotReady: return "Apple Intelligence is not ready yet. Check that it is turned on in Settings."
            @unknown default: return "Private Cloud Compute is not available right now."
            }
        }
        #else
        return "Apple Intelligence is not available on this device."
        #endif
    }

    /// Without Apple's managed entitlement the framework stops the app (a fatal error, not a thrown one)
    /// on the first request, so look for it in the provisioning profile the build was signed with.
    private static let cloudEntitled: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let d = try? Data(contentsOf: url) else { return false }
        return d.range(of: Data("com.apple.developer.private-cloud-compute".utf8)) != nil
    }()

    /// Context window in tokens (0 if unknown).
    static func contextSize(_ which: Which) async -> Int {
        #if canImport(FoundationModels)
        switch which {
        case .onDevice:
            if #available(iOS 26.0, macOS 26.0, *) { return SystemLanguageModel.default.contextSize }
        case .cloud:
            if #available(iOS 27.0, macOS 27.0, *) { return (try? await PrivateCloudComputeLanguageModel().contextSize) ?? 0 }
        }
        #endif
        return 0
    }

    static func respond(_ which: Which, system: String, history: [Message], prompt: Message, images: [Data], tools: [ToolSpec],
                        params: SamplingParams,
                        runTool: @escaping @Sendable (ToolCall) async -> String,
                        onText: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        if let why = unavailableReason(which) { throw EngineError.loadFailed(why) }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return try await run(which, system: system, history: history, prompt: prompt, images: images, tools: tools,
                                 params: params, runTool: runTool, onText: onText)
        }
        #endif
        throw EngineError.loadFailed("Apple Intelligence is not available on this device.")
    }
}

#if canImport(FoundationModels)

/// What the stream and the tool callbacks share; tools are called off the streaming task.
private final class TurnState: @unchecked Sendable {
    private let lock = NSLock()
    private var full = "", base = "", shown: String?
    private var tail: Task<String, Never>?

    /// The framework keeps one growing answer across tool calls on some models and restarts it on
    /// others; either way the caller wants only the text since the last tool call.
    func visible(_ text: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        full = text
        let v = !base.isEmpty && text.hasPrefix(base) ? String(text.dropFirst(base.count)) : text
        if v == shown { return nil }
        shown = v
        return v
    }

    private func toolStarted() { lock.lock(); base = full; shown = nil; lock.unlock() }

    /// One tool at a time, in the order asked: the model may ask for several at once, and the
    /// caller starts a new message per call.
    func serially(_ op: @escaping @Sendable () async -> String) async -> String {
        let t = enqueue(op)
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }

    private func enqueue(_ op: @escaping @Sendable () async -> String) -> Task<String, Never> {
        lock.lock(); defer { lock.unlock() }
        let prev = tail
        let t = Task { [weak self] in
            _ = await prev?.value
            if Task.isCancelled { return "" }
            self?.toolStarted()
            return await op()
        }
        tail = t
        return t
    }
}

@available(iOS 26.0, macOS 26.0, *)
private struct AppleTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let state: TurnState
    let run: @Sendable (ToolCall) async -> String

    init(_ spec: ToolSpec, state: TurnState, run: @escaping @Sendable (ToolCall) async -> String) throws {
        name = spec.name; description = spec.description; self.state = state; self.run = run
        let props = spec.params.map { p -> DynamicGenerationSchema.Property in
            let s: DynamicGenerationSchema
            switch p.type {
            case "number": s = .init(type: Double.self)
            case "integer": s = .init(type: Int.self)
            case "boolean": s = .init(type: Bool.self)
            default: s = .init(type: String.self)
            }
            return .init(name: p.name, description: p.description, schema: s, isOptional: !p.required)
        }
        parameters = try GenerationSchema(root: DynamicGenerationSchema(name: spec.name, properties: props), dependencies: [])
    }

    func call(arguments: GeneratedContent) async throws -> String {
        var args: [String: String] = [:]
        if case .structure(let props, _) = arguments.kind {
            for (k, v) in props where v.kind != .null { args[k] = AppleEngine.text(v) }
        }
        let call = ToolCall(name: name, arguments: args)
        let out = await state.serially { await run(call) }
        try Task.checkCancellation()
        return out
    }
}

@available(iOS 26.0, macOS 26.0, *)
extension AppleEngine {
    fileprivate static func text(_ c: GeneratedContent) -> String {
        switch c.kind {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        case .string(let s): return s
        default: return c.jsonString
        }
    }

    /// Our stored arguments are all text; give numbers and booleans back their type so the
    /// replayed call matches the tool's schema.
    private static func content(_ call: ToolCall, _ specs: [ToolSpec]) -> GeneratedContent {
        let types = Dictionary((specs.first { $0.name == call.name }?.params ?? []).map { ($0.name, $0.type) }, uniquingKeysWith: { a, _ in a })
        var props: [String: GeneratedContent] = [:]
        for (k, v) in call.arguments {
            switch types[k] {
            case "number", "integer": props[k] = GeneratedContent(kind: Double(v).map { .number($0) } ?? .string(v))
            case "boolean": props[k] = GeneratedContent(kind: Bool(v).map { .bool($0) } ?? .string(v))
            default: props[k] = GeneratedContent(kind: .string(v))
            }
        }
        return GeneratedContent(kind: .structure(properties: props, orderedKeys: call.arguments.keys.sorted()))
    }

    private static func seg(_ s: String) -> Transcript.Segment { .text(.init(content: s)) }

    private static func transcript(system: String, history: [Message], tools: [AppleTool], specs: [ToolSpec]) -> Transcript {
        var entries: [Transcript.Entry] = [.instructions(.init(segments: system.isEmpty ? [] : [seg(system)],
                                                               toolDefinitions: tools.map { Transcript.ToolDefinition(tool: $0) }))]
        var i = 0
        while i < history.count {
            let m = history[i]; i += 1
            switch m.role {
            case .user:
                entries.append(.prompt(.init(segments: [seg(m.content)])))
            case .assistant:
                if !m.content.isEmpty { entries.append(.response(.init(assetIDs: [], segments: [seg(m.content)]))) }
                guard !m.toolCalls.isEmpty else { continue }
                // The app stores each result as the tool message following the call, in call order.
                let ids = m.toolCalls.map { _ in UUID().uuidString }
                entries.append(.toolCalls(.init(zip(ids, m.toolCalls).map { Transcript.ToolCall(id: $0, toolName: $1.name, arguments: content($1, specs)) })))
                for (id, call) in zip(ids, m.toolCalls) {
                    var out = "(no result)"
                    if i < history.count, history[i].role == .tool { out = history[i].content; i += 1 }
                    entries.append(.toolOutput(.init(id: id, toolName: call.name, segments: [seg(out)])))
                }
            case .tool:
                entries.append(.prompt(.init(segments: [seg("[Result of the \(m.toolName ?? "tool") tool]\n" + m.content)])))
            }
        }
        return Transcript(entries: entries)
    }

    private static func cgImage(_ data: Data) -> (CGImage, CGImagePropertyOrientation?)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        return (img, (props?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:)))
    }

    fileprivate static func run(_ which: Which, system: String, history: [Message], prompt: Message, images: [Data], tools: [ToolSpec],
                                params: SamplingParams,
                                runTool: @escaping @Sendable (ToolCall) async -> String,
                                onText: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        let state = TurnState()
        let ctx = await contextSize(which)
        let device = which == .onDevice ? SystemLanguageModel.default : nil
        var kept: [AppleTool] = []
        do { kept = try tools.map { try AppleTool($0, state: state, run: runTool) } }
        catch { throw EngineError.loadFailed("a tool has a definition Apple's model cannot use (\(error.localizedDescription))") }

        // Only the on-device model can count tokens (iOS 26.4); otherwise go by the JSON size,
        // which measured about two characters per token for tool definitions.
        func count(_ n: Int) async -> Int {
            if #available(iOS 26.4, macOS 26.4, *), let device, let c = try? await device.tokenCount(for: Array(kept.prefix(n)) as [any Tool]) { return c }
            return tools.prefix(n).reduce(0) { $0 + $1.json.count } / 2
        }
        var toolTokens = kept.isEmpty ? 0 : await count(kept.count)
        // The on-device window is small: tools may take half of it, the rest is for the conversation.
        if ctx > 0, toolTokens > ctx / 2 {
            var lo = 0, hi = kept.count - 1   // each count is a round trip to the model, so bisect
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if await count(mid) <= ctx / 2 { lo = mid } else { hi = mid - 1 }
            }
            kept.removeLast(kept.count - lo)
            toolTokens = lo == 0 ? 0 : await count(lo)
            engineLog("apple: \(tools.count - lo) tools dropped to fit half of the \(ctx)-token context: " + tools.dropFirst(lo).map(\.name).joined(separator: ", "))
        }
        engineLog("apple: \(which) context \(ctx), \(kept.count) tools ≈ \(toolTokens) tokens, instructions ≈ \(system.count / 4)")

        let t = transcript(system: system, history: history, tools: kept, specs: tools)
        let session: LanguageModelSession
        var ask = Prompt(prompt.content)
        if let device {
            session = LanguageModelSession(model: device, tools: kept, transcript: t)
        } else if #available(iOS 27.0, macOS 27.0, *) {
            session = LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: kept, transcript: t)
        } else {
            throw EngineError.loadFailed("Needs iOS 27.")
        }
        if #available(iOS 27.0, macOS 27.0, *), !images.isEmpty {
            let sees = device?.capabilities.contains(.vision) ?? PrivateCloudComputeLanguageModel().capabilities.contains(.vision)
            let imgs = sees ? images.compactMap(cgImage) : []
            if !imgs.isEmpty {
                ask = Prompt {
                    prompt.content
                    for (img, o) in imgs { FoundationModels.Attachment<ImageAttachmentContent>(img, orientation: o) }
                }
            }
        }
        let options = GenerationOptions(temperature: Double(params.temperature), maximumResponseTokens: params.maxTokens > 0 ? params.maxTokens : nil)

        var stats = GenStats()
        stats.contextSize = ctx
        let start = Date()
        var first: Date?, chars = 0, last = ""
        do {
            try Task.checkCancellation()
            for try await snap in session.streamResponse(to: ask, options: options) {
                try Task.checkCancellation()
                if #available(iOS 27.0, macOS 27.0, *) {
                    // Per model request, so the last one is what the context holds now.
                    stats.promptTokens = snap.usage.input.totalTokenCount
                    stats.newPromptTokens = max(0, snap.usage.input.totalTokenCount - snap.usage.input.cachedTokenCount)
                    stats.contextUsed = snap.usage.totalTokenCount
                    stats.stop = params.maxTokens > 0 && snap.usage.output.totalTokenCount >= params.maxTokens ? "length" : "eos"
                }
                guard let v = state.visible(snap.content) else { continue }
                if !v.hasPrefix(last) { chars += last.count }   // a new answer after a tool call
                if first == nil, !v.isEmpty { first = Date() }
                last = v
                onText(v)
            }
            try Task.checkCancellation()
        } catch {
            throw failure(error, contextSize: ctx)
        }
        chars += last.count
        stats.seconds = Date().timeIntervalSince(start)
        stats.promptSeconds = (first ?? Date()).timeIntervalSince(start)
        stats.tokens = chars / 4
        if #available(iOS 27.0, macOS 27.0, *) {
            if session.usage.output.totalTokenCount > 0 { stats.tokens = session.usage.output.totalTokenCount }
        } else if #available(iOS 26.4, macOS 26.4, *), let device, let used = try? await device.tokenCount(for: session.transcript) {
            stats.contextUsed = used
        }
        return stats
    }

    private static func failure(_ error: Error, contextSize: Int) -> EngineError {
        if error is CancellationError || Task.isCancelled { return .cancelled }
        if let e = error as? EngineError { return e }
        if let e = error as? LanguageModelSession.ToolCallError { return failure(e.underlyingError, contextSize: contextSize) }
        if #available(iOS 27.0, macOS 27.0, *) {
            if let e = error as? LanguageModelError {
                switch e {
                case .contextSizeExceeded(let c): return .contextOverflow(needed: c.tokenCount, size: c.contextSize)
                case .rateLimited(let r): return .loadFailed("Apple's model is busy." + retry(r.resetDate))
                case .guardrailViolation: return .loadFailed("Apple's safety filter blocked this request.")
                case .refusal: return .loadFailed("Apple's model declined to answer this.")
                case .unsupportedLanguageOrLocale: return .loadFailed("Apple's model does not support this language.")
                case .unsupportedCapability: return .loadFailed("Apple's model cannot handle part of this request (images or tools).")
                case .timeout: return .loadFailed("Apple's model took too long to answer. Try again.")
                default: return .loadFailed(e.localizedDescription)
                }
            }
            if let e = error as? PrivateCloudComputeLanguageModel.Error {
                switch e {
                case .networkFailure: return .loadFailed("Could not reach Apple's Private Cloud Compute. Check your connection.")
                case .quotaLimitReached(let q): return .loadFailed("You have reached the Private Cloud Compute usage limit." + retry(q.resetDate))
                case .serviceUnavailable: return .loadFailed("Private Cloud Compute is unavailable right now. Try again later.")
                @unknown default: return .loadFailed(e.localizedDescription)
                }
            }
            if error is SystemLanguageModel.Error { return .loadFailed("The model is still downloading.") }
            if let e = error as? LanguageModelSession.Error, e == .concurrentRequests { return .loadFailed("Apple's model is still answering the previous message.") }
        }
        // An iOS 26 system reports the same failures through the older error type.
        if let e = error as? LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: return .contextOverflow(needed: contextSize + 1, size: contextSize)
            case .assetsUnavailable: return .loadFailed("The model is still downloading.")
            case .guardrailViolation: return .loadFailed("Apple's safety filter blocked this request.")
            case .refusal: return .loadFailed("Apple's model declined to answer this.")
            case .rateLimited: return .loadFailed("Apple's model is busy. Try again in a moment.")
            case .unsupportedLanguageOrLocale: return .loadFailed("Apple's model does not support this language.")
            case .concurrentRequests: return .loadFailed("Apple's model is still answering the previous message.")
            default: return .loadFailed(e.localizedDescription)
            }
        }
        engineLog("apple: unmapped error \(error)")
        return .loadFailed("Apple's model could not answer (\((error as NSError).domain.split(separator: ".").last ?? "error") \((error as NSError).code)).")
    }

    private static func retry(_ date: Date?) -> String {
        guard let date else { return " Try again in a moment." }
        return " Try again after \(date.formatted(date: .omitted, time: .shortened))."
    }
}

#endif
