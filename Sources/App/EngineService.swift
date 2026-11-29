import Foundation
import SwiftUI

func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1048576) : 0
}

enum ModelFiles {
    static func excludeFromBackup(_ url: URL?) {
        guard var url else { return }
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? url.setResourceValues(rv)
    }
}

/// Owns the model. All llama calls happen on one serial queue; UI state is published on the main actor.
@MainActor
final class EngineService: ObservableObject {
    static let shared = EngineService()

    enum State: Equatable { case missingModel, idle, loading, ready, failed(String) }
    @Published private(set) var state: State = .idle
    @Published private(set) var loadedContext = 0
    @Published private(set) var loadedModelID: String?
    /// The loaded model's own chat template (nil for the built-in Bonsai format).
    private(set) var template: ChatTemplate?
    @Published private(set) var memoryMB = 0
    @Published private(set) var busy = false

    nonisolated let engine = LlamaEngine()
    nonisolated let queue = DispatchQueue(label: "garth.engine", qos: .userInitiated)

    static let mock: Bool = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["GARTH_REAL"] == nil
        #else
        return ProcessInfo.processInfo.environment["GARTH_MOCK"] != nil
        #endif
    }()

    private var library: ModelLibrary { ModelLibrary.shared }
    var visionAvailable: Bool { library.active?.hasVision ?? false }

    /// What one more photo costs in memory beyond the vision file: its processing buffers. Photos are scaled to 896 pixels first.
    nonisolated static let photoBytes: Double = 150_000_000
    /// Above this share of either memory limit a photo is refused. iOS closes the app, without warning, when a limit is passed.
    nonisolated static let photoLimit = 0.95

    /// Why photos cannot be added right now, or nil when there is room. Worked out before the photo is taken in:
    /// the first photo also loads the model's vision file, which is the larger part of the cost.
    func photoBlocked(adding count: Int = 1) -> String? {
        guard !EngineService.mock, state == .ready, let m = library.active, m.kind == .gguf, m.id == loadedModelID else { return nil }
        let staged = ProcessInfo.processInfo.environment["GARTH_MOCK_MEM"].flatMap { Double($0) }.map { $0 / 100 }       // test hook
        let free = Double(os_proc_available_memory()), used = Double(footprintMB()) * 1_048_576
        guard staged != nil || (free > 0 && used > 0) else { return nil }
        let extra = (engine.visionLoaded ? 0 : Double(m.mmprojBytes) * 1.1) + Double(count) * EngineService.photoBytes
        let cap = Double(Device.budget.gpuBytes)
        let share = staged ?? max((used + extra) / (used + free), cap > 0 ? (Double(MemoryGauge.graphicsMB()) * 1_048_576 + extra) / cap : 0)
        guard share > EngineService.photoLimit else { return nil }
        engineLog(String(format: "photo refused: would reach %.0f%% of the memory limit", share * 100))
        let auto = automaticContext(for: m)
        return "There is not enough memory left for a photo: it would take Garth to about \(Int((share * 100).rounded()))% of what this iPhone allows, and iOS would close the app."
            + (loadedContext > auto ? " \(m.name) is using a \(loadedContext / 1024)K context window. Choose the recommended \(auto / 1024)K in its options, then try again." : " Try a smaller model.")
    }

    func refreshFiles() {
        if EngineService.mock { if state == .idle { state = .ready; loadedContext = 8192 }; return }
        if library.active == nil { state = .missingModel }
        else if state == .missingModel { state = .idle }
    }

    /// The user picked another model: free the old one now; the new one loads on the next message.
    func modelChanged() {
        if loadedModelID != nil, loadedModelID != library.activeID { unload() }
        refreshFiles()
    }

    /// Test hook: GARTH_NCTX forces a window.
    private static let forcedContext = ProcessInfo.processInfo.environment["GARTH_NCTX"].flatMap { Int($0) }

    /// The largest window that fits this iPhone's memory with this model, within what the model was trained for.
    func automaticContext(for m: ModelRef) -> Int {
        var c = Device.fit(file: m.file ?? "", bytes: m.bytes, mmproj: m.mmprojBytes, trained: m.trainedContext, params: m.parameterCount).context
        if let t = m.trainedContext, t > 0 { c = min(c, max(2048, t)) }
        return c
    }

    /// File headers already read, by file name and size. A model's file is read once and never again while it is loaded:
    /// opening the file of the model in memory a second time got the app closed by iOS (a window change mid-chat did that).
    private var headers: [String: GGUFInfo] = [:]
    func header(_ m: ModelRef) -> GGUFInfo? {
        guard let f = m.file else { return nil }
        let key = "\(f) \(m.bytes)"
        if let h = headers[key] { return h }
        let h = try? GGUFHeader.read(local: ModelLibrary.url(f))
        headers[key] = h
        return h
    }

    /// One window a model can be given: how much of this iPhone's memory it would take (the nearer of the two limits,
    /// with the vision file counted), and whether that comes from a real load here or only from the estimate.
    struct ContextChoice { var size: Int; var level: FitLevel; var share: Double; var measured: Bool
        var percent: String { "\(measured ? "" : "about ")\(Int((share * 100).rounded()))%" } }

    /// The windows this model can be given on this iPhone, smallest first. Everything up to the recommended window is
    /// offered. A larger one is offered only when the model was trained for it and it should fit: a window that cannot
    /// fit would get the app closed.
    ///
    /// Before a model has been loaded here the figure is the estimate from the file's own header. After a load, what it
    /// really took is known, and a window is judged from that: plus the vision file, which is only loaded with the first
    /// photo, plus the difference in cache, with a quarter added to any increase (the cache estimate ran low when checked).
    /// The app's own memory limit is checked as well as the graphics one; whichever is nearer counts.
    func contextChoices(for m: ModelRef) -> [ContextChoice] {
        let auto = automaticContext(for: m)
        let trained = m.trainedContext.flatMap { $0 > 0 ? $0 : nil } ?? .max
        let info = header(m), budget = Device.budget
        let estimate = { (c: Int) in FitEstimator.estimate(modelBytes: m.bytes, mmprojBytes: m.mmprojBytes, context: c, info: info, parameterCount: m.parameterCount,
                                                           budget: budget, compact: m.isBonsai ? nil : false) }
        let appLimit = Double(Int64(footprintMB()) << 20) + Double(os_proc_available_memory())       // 0 where iOS does not say
        let free = os_proc_available_memory() > 0
        return FitEstimator.contextSizes.compactMap { c in
            var share = Double(estimate(c).totalBytes) / Double(max(budget.gpuBytes, 1))
            var measured = false
            // the measured load nearest in size is the base
            if info != nil, let (at, base) = (m.loads ?? [:]).filter({ $0.value.count == 2 }).min(by: { abs($0.key - c) < abs($1.key - c) }) {
                // How far the cache estimate is off for this model: known once two sizes have been loaded. Until then a quarter is added to any increase.
                var scale = c > at ? 1.25 : 1.0
                if let (other, far) = (m.loads ?? [:]).filter({ $0.key != at && $0.value.count == 2 }).max(by: { abs($0.key - at) < abs($1.key - at) }) {
                    let guessed = Double(estimate(other).cacheBytes - estimate(at).cacheBytes) / 1_048_576
                    if abs(guessed) > 50 { scale = min(2, max(0.2, Double(far[0] - base[0]) / guessed)) * (c > max(at, other) ? 1.1 : 1) }
                }
                let change = Double(estimate(c).cacheBytes - estimate(at).cacheBytes) * scale
                let vision = Double(m.mmprojBytes) * 1.1
                share = (Double(base[0]) * 1_048_576 + vision + change) / Double(max(budget.gpuBytes, 1))
                if free { share = max(share, (Double(base[1]) * 1_048_576 + vision + change) / appLimit) }
                measured = true
            }
            let level: FitLevel = share <= FitEstimator.runsWellShare ? .runsWell : share <= FitEstimator.tightShare ? .tight : .wontFit
            if c <= auto { return ContextChoice(size: c, level: min(level, .tight), share: share, measured: measured) }
            return c <= trained && info != nil && level < .wontFit ? ContextChoice(size: c, level: level, share: share, measured: measured) : nil
        }
    }

    /// The window a model is loaded with: the one chosen in its options, or the recommended one. Never one that cannot fit.
    func context(for m: ModelRef) -> Int {
        if let f = EngineService.forcedContext { return f }
        let auto = automaticContext(for: m)
        guard let c = m.context else { return auto }
        return c <= auto || contextChoices(for: m).contains { $0.size == c } ? c : auto
    }

    /// Notes, while the app is on screen, that a model is loaded at a window above the recommended one (see ModelLibrary.sessionLive).
    func markLive() {
        guard UIApplication.shared.applicationState == .active, state == .ready, let m = library.active, m.kind == .gguf, m.id == loadedModelID,
              loadedContext > automaticContext(for: m) else { ModelLibrary.sessionLive(nil); return }
        ModelLibrary.sessionLive(m.id)
    }

    private var loadTask: Task<Void, Error>?

    /// Loads (or reloads at a different context size). Safe to call before every request;
    /// concurrent callers share one load. The load task clears itself before it completes,
    /// so anyone waiting on it resumes with `loadTask == nil`.
    func ensureLoaded() async throws {
        if EngineService.mock { return }
        if let t = loadTask { _ = try? await t.value }
        guard let m = library.active else { state = .missingModel; throw EngineError.loadFailed("no model is installed yet") }
        guard m.kind == .gguf else {            // Apple's model needs no local load; give the memory back
            if loadedModelID != nil { await release() }      // Apple's model must not start beside a loaded one
            return
        }
        let context = self.context(for: m)
        engineLog("context choices for \(m.id): " + contextChoices(for: m).map { "\($0.size / 1024)K \($0.percent)" }.joined(separator: ", ") + "; using \(context / 1024)K")
        if state == .ready && loadedContext == context && loadedModelID == m.id { return }
        if let t = loadTask { return try await t.value }
        guard let model = library.url(for: m), FileManager.default.fileExists(atPath: model.path) else {
            library.scan(); throw EngineError.loadFailed("the model file is no longer on this iPhone")
        }
        if let why = library.blocked(m) { state = .failed(why); throw EngineError.loadFailed(why) }
        // a model already in memory has shown that it fits; only its window is changing
        if loadedModelID != m.id, let why = Device.tooLarge(m) { state = .failed(why); throw EngineError.loadFailed(why) }
        state = .loading
        ModelLibrary.loadStarted(m.id)
        let vision = library.mmprojURL(for: m)
        let cache = ChatStore.shared.cacheDir
        let override = library.profile(for: m)?.template
        let task = Task { @MainActor [engine, queue] in
            defer { self.loadTask = nil; ModelLibrary.loadEnded() }
            do {
                // everything read from the engine is read on its queue
                let (made, trained, arch): (ChatTemplate?, Int, String?) = try await withCheckedThrowingContinuation { (k: CheckedContinuation<(ChatTemplate?, Int, String?), Error>) in
                    queue.async {
                        do {
                            engine.cacheDirectory = cache
                            engine.cacheTag = m.cacheTag + "-"
                            let t0 = Date()
                            // the simulator's emulated GPU computes garbage, so real-engine tests there run on the CPU (GARTH_GPU=0)
                            let gpu: Int32 = ProcessInfo.processInfo.environment["GARTH_GPU"] == "0" ? 0 : 99
                            try engine.load(modelPath: model.path, mmprojPath: vision?.path, nCtx: Int32(context), nGpuLayers: gpu, compactCache: m.isBonsai && context >= 16384)
                            engineLog(String(format: "model %@ loaded in %.1fs, ctx %d, footprint %d MB", m.id, Date().timeIntervalSince(t0), context, footprintMB()))
                            var t: ChatTemplate?
                            if m.format == .template {
                                guard let h = engine.modelHandle, let made = ChatTemplate(model: h, override: override) else {
                                    engine.unload(); throw EngineError.loadFailed("this model has no usable chat template")
                                }
                                t = made
                            }
                            k.resume(returning: (t, engine.trainedContext, engine.meta("general.architecture")))
                        } catch { k.resume(throwing: error) }
                    }
                }
                self.template = made
                self.loadedContext = context
                self.loadedModelID = m.id
                self.state = .ready
                self.memoryMB = footprintMB()
                // start from the record as it is now: it may have changed while the model loaded
                var rec = self.library.models.first { $0.id == m.id } ?? m
                rec.measuredMB = self.memoryMB
                let graphics = MemoryGauge.graphicsMB()
                if graphics > 0 { rec.loads = (rec.loads ?? [:]).merging([context: [graphics, self.memoryMB]]) { _, new in new } }
                rec.trainedContext = trained > 0 ? trained : m.trainedContext
                rec.architecture = arch ?? m.architecture
                rec.loadKilled = nil
                self.markLive()
                if let made {
                    let p = self.library.profile(for: m)
                    rec.supportsTools = p?.tools ?? made.supportsTools
                    rec.supportsThinking = p?.thinking ?? made.supportsThinking
                }
                self.library.update(rec)
            } catch {
                self.state = .failed("\(error)")
                throw error
            }
        }
        loadTask = task
        try await task.value
    }

    /// One turn for a model that uses its own chat template.
    func generate(system: String, messages: [Message], images: [Data], tools: [ToolSpec], thinking: Bool, stops: [String], params: SamplingParams,
                  cancel: CancelToken,
                  onProgress: @escaping @Sendable (Double) -> Void,
                  onPiece: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        guard let template else { throw EngineError.notLoaded }
        return try await onQueue { engine in
            let a = try template.apply(system: system, messages: messages, tools: tools, thinking: thinking)
            // The grammar sampler steps aside by itself while the model reasons, so a call tag mentioned there does not switch it on.
            let constrain = !tools.isEmpty
            return try engine.generate(prompt: a.prompt, images: images, addSpecial: true, stops: a.stops + stops, params: params, cancel: cancel,
                                       grammar: constrain ? { template.grammar() } : nil, onProgress: onProgress, onPiece: onPiece)
        }
    }

    /// One turn in Bonsai's own prompt format.
    func generate(segments: [Segment], genID: UUID, params: SamplingParams, cancel: CancelToken,
                  onProgress: @escaping @Sendable (Double) -> Void,
                  onPiece: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        if EngineService.mock {
            busy = true; defer { busy = false }
            return try await mockGenerate(segments: segments, cancel: cancel, onProgress: onProgress, onPiece: onPiece)
        }
        return try await onQueue { engine in
            try engine.generate(segments: segments, genID: genID, params: params, cancel: cancel, onProgress: onProgress, onPiece: onPiece)
        }
    }

    /// Runs one generation on the engine queue, keeping the screen awake while it lasts.
    private func onQueue(_ work: @escaping @Sendable (LlamaEngine) throws -> GenStats) async throws -> GenStats {
        busy = true
        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { busy = false; UIApplication.shared.isIdleTimerDisabled = idle; memoryMB = footprintMB(); ChatStore.shared.pruneCache() }
        return try await withCheckedThrowingContinuation { k in
            queue.async { [engine] in
                do { k.resume(returning: try work(engine)) } catch {
                    // A failed GPU pass leaves the backend unusable; drop the model so the next message reloads it.
                    if case EngineError.decodeFailed = error {
                        engine.unload()
                        Task { @MainActor in self.didUnload() }
                    }
                    k.resume(throwing: error)
                }
            }
        }
    }

    /// Loads the model and pre-reads the system prompt in the background.
    func prewarm(system: Segment?, force: Bool = false) {
        guard !EngineService.mock, !suspended, let m = library.active, m.kind == .gguf else { return }
        Task {
            // the active model may have changed while this one loaded
            guard (try? await ensureLoaded()) != nil, loadedModelID == m.id, m.isBonsai, let system, !busy else { return }
            let token = CancelToken(); warmToken = token
            queue.async { [engine] in try? engine.warm(system, force: force, cancel: token) }
        }
    }

    /// True while something else needs the memory (Apple's image creator cannot run next to the model).
    private(set) var suspended = false

    /// Frees the model and returns once its memory is released. The next message loads it again.
    func suspend() async {
        guard !EngineService.mock else { return }
        suspended = true
        await release()
    }

    /// Unloads and returns once the memory is actually free.
    private func release() async {
        guard !EngineService.mock else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in queue.async { [engine] in engine.unload(); k.resume() } }
        didUnload()
    }

    private func didUnload() {
        state = library.active == nil ? .missingModel : .idle
        loadedContext = 0; loadedModelID = nil; template = nil
    }

    func resume() { suspended = false }

    private var warmToken = CancelToken()
    /// Stops a system prompt being read ahead of time (the app is leaving the foreground).
    func cancelWarm() { warmToken.cancel() }

    func unload() {
        guard !EngineService.mock else { return }
        queue.async { [engine] in engine.unload() }
        didUnload()
    }

    // MARK: mock (simulator / screenshots)

    private func mockGenerate(segments: [Segment], cancel: CancelToken, onProgress: @escaping (Double) -> Void, onPiece: @escaping (String) -> Void) async throws -> GenStats {
        // test hook: pretend the context holds only this many characters of conversation (the system prompt is not counted)
        if let cap = ProcessInfo.processInfo.environment["GARTH_MOCK_CTX"].flatMap({ Int($0) }),
           segments.filter({ !$0.isSystem }).reduce(0, { $0 + $1.text.count }) > cap { throw EngineError.contextOverflow(needed: cap + 1, size: cap) }
        let prompt = segments.dropLast().last?.text ?? ""
        let thinking = segments.last?.text.hasSuffix("<think>\n") == true
        var reply = thinking ? "The user wants a short demonstration. I'll show formatting.\n</think>\n\n" : ""
        if prompt.contains("remind") && !prompt.contains("<tool_response>") && segments.first?.text.contains("create_reminder") == true {
            reply += "<tool_call>\n<function=create_reminder>\n<parameter=title>\nWater the bonsai\n</parameter>\n</function>\n</tool_call>"
        } else if prompt.lowercased().contains("long html") {
            reply += "Here is the page:\n\n```html\n<!doctype html>\n<html>\n<head>\n  <style>\n" + (1...30).map { "    .row\($0) { display: flex; gap: \($0)px; padding: 4px; }" }.joined(separator: "\n") + "\n  </style>\n</head>\n<body>\n" + (1...30).map { "  <div class=\"row\($0)\"><label>Field \($0)</label><input id=\"f\($0)\" type=\"number\" value=\"\($0)\"></div>" }.joined(separator: "\n") + "\n</body>\n</html>\n```\n\nTap **Preview** to try it."
        } else if prompt.lowercased().contains("html") {
            reply += "Here is a tiny page:\n\n```html\n<!doctype html>\n<html><body style=\"font-family:-apple-system;padding:2rem\">\n<h1>Tip calculator</h1>\n<input id=\"b\" type=\"number\" value=\"40\"> <button onclick=\"o.textContent='Tip: $'+(b.value*0.2).toFixed(2)\">20%</button>\n<p id=\"o\"></p>\n</body></html>\n```\n\nTap **Preview** to try it."
        } else if prompt.lowercased().contains("essay") {
            reply += (1...24).map { "Paragraph \($0). A bonsai is shaped slowly, with **patient** pruning and wiring over many seasons, and a small model is shaped much the same way." }.joined(separator: "\n\n")
        } else {
            reply += "Here is a **ternary** weight in a nutshell:\n\n1. Every weight is `-1`, `0` or `+1`.\n2. That is about *1.58 bits* each.\n\n```swift\nlet trits: [Int8] = [-1, 0, 1]\nprint(trits.map { $0 * 2 })\n```\n\n| Packing | Bits |\n|---|---|\n| PTQ1_0 | 1.76 |\n| Q2_0 | 2.0 |\n\n> Running in the simulator with a mock engine."
        }
        // test hook for screenshots: answer with this text (a reply the real model gave), after any thinking
        if let scripted = ProcessInfo.processInfo.environment["GARTH_MOCK_REPLY"], !reply.contains("<tool_call>") { reply = (thinking ? "The user asked a clear question; answer it directly.\n</think>\n\n" : "") + scripted }
        for i in 1...5 { try await Task.sleep(nanoseconds: 40_000_000); onProgress(Double(i) / 5) }
        var n = 0
        var chunk = ""
        for ch in reply {
            if cancel.isCancelled { break }
            chunk.append(ch)
            if chunk.count >= 4 { onPiece(chunk); chunk = ""; n += 1; try await Task.sleep(nanoseconds: 15_000_000) }
        }
        if !chunk.isEmpty { onPiece(chunk) }
        var s = GenStats(); s.tokens = n; s.seconds = Double(n) / 10.5; s.contextUsed = 420; s.contextSize = 8192; s.promptTokens = 400
        s.stop = cancel.isCancelled ? .cancelled : .eos
        return s
    }
}
