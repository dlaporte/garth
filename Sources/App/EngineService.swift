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

    /// The context actually used for a model: the user's choice, limited by what the model was trained for.
    func context(for m: ModelRef, wanted: Int) -> Int {
        var c = wanted
        if m.format != .bonsai, let own = m.context { c = own }
        if let t = m.trainedContext, t > 0 { c = min(c, max(2048, t)) }
        // other models keep a full-precision cache, so a large one may need a smaller window than the setting asks for
        if m.format != .bonsai, m.bytes > 0 { c = min(c, Device.fit(file: m.file ?? "", bytes: m.bytes, mmproj: m.mmprojBytes, trained: m.trainedContext, params: m.parameterCount).context) }
        return c
    }

    private var loadTask: Task<Void, Error>?

    /// Loads (or reloads at a different context size). Safe to call before every request;
    /// concurrent callers share one load. The load task clears itself before it completes,
    /// so anyone waiting on it resumes with `loadTask == nil`.
    func ensureLoaded(context wanted: Int) async throws {
        if EngineService.mock { return }
        if let t = loadTask { _ = try? await t.value }
        guard let m = library.active else { state = .missingModel; throw EngineError.loadFailed("no model is installed yet") }
        guard m.kind == .gguf else {            // Apple and server models need no local load; give the memory back
            if loadedModelID != nil { unload() }
            return
        }
        let context = self.context(for: m, wanted: wanted)
        if state == .ready && loadedContext == context && loadedModelID == m.id { return }
        if let t = loadTask { return try await t.value }
        guard let model = library.url(for: m), FileManager.default.fileExists(atPath: model.path) else {
            library.scan(); throw EngineError.loadFailed("the model file is no longer on this iPhone")
        }
        state = .loading
        let vision = library.mmprojURL(for: m)
        let cache = ChatStore.shared.cacheDir
        let override = library.profile(for: m)?.template
        let task = Task { @MainActor [engine, queue] in
            defer { self.loadTask = nil }
            do {
                let made: ChatTemplate? = try await withCheckedThrowingContinuation { (k: CheckedContinuation<ChatTemplate?, Error>) in
                    queue.async {
                        do {
                            engine.cacheDirectory = cache
                            engine.cacheTag = m.cacheTag + "-"
                            let t0 = Date()
                            // the simulator's emulated GPU computes garbage, so real-engine tests there run on the CPU (GARTH_GPU=0)
                            let gpu: Int32 = ProcessInfo.processInfo.environment["GARTH_GPU"] == "0" ? 0 : 99
                            try engine.load(modelPath: model.path, mmprojPath: vision?.path, nCtx: Int32(context), nGpuLayers: gpu, compactCache: m.format == .bonsai && context >= 16384)
                            engineLog(String(format: "model %@ loaded in %.1fs, ctx %d, footprint %d MB", m.id, Date().timeIntervalSince(t0), context, footprintMB()))
                            var t: ChatTemplate?
                            if m.format == .template {
                                guard let h = engine.modelHandle, let made = ChatTemplate(model: h, override: override) else {
                                    engine.unload(); throw EngineError.loadFailed("this model has no usable chat template")
                                }
                                t = made
                            }
                            k.resume(returning: t)
                        } catch { k.resume(throwing: error) }
                    }
                }
                self.template = made
                self.loadedContext = context
                self.loadedModelID = m.id
                self.state = .ready
                self.memoryMB = footprintMB()
                var rec = m
                rec.measuredMB = self.memoryMB
                rec.trainedContext = engine.trainedContext > 0 ? engine.trainedContext : m.trainedContext
                rec.architecture = engine.meta("general.architecture") ?? m.architecture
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
                  onProgress: @escaping @Sendable (Double) -> Void,
                  onPiece: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        guard let template else { throw EngineError.notLoaded }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer { busy = false; UIApplication.shared.isIdleTimerDisabled = false; memoryMB = footprintMB() }
        return try await withCheckedThrowingContinuation { k in
            queue.async { [engine] in
                do {
                    let a = try template.apply(system: system, messages: messages, tools: tools, thinking: thinking)
                    let s = try engine.generate(prompt: a.prompt, images: images, addSpecial: true, stops: a.stops + stops, params: params, onProgress: onProgress, onPiece: onPiece)
                    k.resume(returning: s)
                } catch {
                    if case EngineError.decodeFailed = error {
                        engine.unload()
                        Task { @MainActor in self.didUnload() }
                    }
                    k.resume(throwing: error)
                }
            }
        }
    }

    func generate(segments: [Segment], genID: UUID, params: SamplingParams,
                  onProgress: @escaping @Sendable (Double) -> Void,
                  onPiece: @escaping @Sendable (String) -> Void) async throws -> GenStats {
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer { busy = false; UIApplication.shared.isIdleTimerDisabled = false; memoryMB = footprintMB(); ChatStore.shared.pruneCache() }
        if EngineService.mock { return try await mockGenerate(segments: segments, onProgress: onProgress, onPiece: onPiece) }
        return try await withCheckedThrowingContinuation { k in
            queue.async { [engine] in
                do {
                    let s = try engine.generate(segments: segments, genID: genID, params: params, onProgress: onProgress, onPiece: onPiece)
                    k.resume(returning: s)
                } catch {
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
    func prewarm(context: Int, system: Segment?, force: Bool = false) {
        guard !EngineService.mock, !suspended, let m = library.active, m.kind == .gguf else { return }
        Task {
            guard (try? await ensureLoaded(context: context)) != nil, m.format == .bonsai, let system, !busy else { return }
            queue.async { [engine] in try? engine.warm(system, force: force) }
        }
    }

    /// True while something else needs the memory (Apple's image creator cannot run next to the model).
    private(set) var suspended = false

    /// Frees the model and returns once its memory is released. The next message loads it again.
    func suspend() async {
        guard !EngineService.mock else { return }
        suspended = true
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in queue.async { [engine] in engine.unload(); k.resume() } }
        didUnload()
    }

    private func didUnload() {
        state = library.active == nil ? .missingModel : .idle
        loadedContext = 0; loadedModelID = nil; template = nil
    }

    func resume() { suspended = false }

    func cancel() { engine.cancelFlag = true; mockCancelled = true }

    func unload() {
        guard !EngineService.mock else { return }
        queue.async { [engine] in engine.unload() }
        didUnload()
    }

    // MARK: mock (simulator / screenshots)

    private var mockCancelled = false
    private func mockGenerate(segments: [Segment], onProgress: @escaping (Double) -> Void, onPiece: @escaping (String) -> Void) async throws -> GenStats {
        mockCancelled = false
        // test hook: pretend the context holds only this many characters of conversation (the system prompt is not counted)
        if let cap = ProcessInfo.processInfo.environment["GARTH_MOCK_CTX"].flatMap({ Int($0) }),
           segments.filter({ !$0.isSystem }).reduce(0, { $0 + $1.text.count }) > cap { throw EngineError.contextOverflow(needed: cap + 1, size: cap) }
        let prompt = segments.dropLast().last?.text ?? ""
        let thinking = segments.last?.text.hasSuffix("<think>\n") == true
        var reply = thinking ? "The user wants a short demonstration. I'll show formatting.\n</think>\n\n" : ""
        if prompt.contains("remind") && !prompt.contains("<tool_response>") && segments.first?.text.contains("create_reminder") == true {
            reply += "<tool_call>\n<function=create_reminder>\n<parameter=title>\nWater the bonsai\n</parameter>\n</function>\n</tool_call>"
        } else if prompt.lowercased().contains("html") {
            reply += "Here is a tiny page:\n\n```html\n<!doctype html>\n<html><body style=\"font-family:-apple-system;padding:2rem\">\n<h1>Tip calculator</h1>\n<input id=\"b\" type=\"number\" value=\"40\"> <button onclick=\"o.textContent='Tip: $'+(b.value*0.2).toFixed(2)\">20%</button>\n<p id=\"o\"></p>\n</body></html>\n```\n\nTap **Preview** to try it."
        } else if prompt.lowercased().contains("long html") {
            reply += "Here is the page:\n\n```html\n<!doctype html>\n<html>\n<head>\n  <style>\n" + (1...30).map { "    .row\($0) { display: flex; gap: \($0)px; padding: 4px; }" }.joined(separator: "\n") + "\n  </style>\n</head>\n<body>\n" + (1...30).map { "  <div class=\"row\($0)\"><label>Field \($0)</label><input id=\"f\($0)\" type=\"number\" value=\"\($0)\"></div>" }.joined(separator: "\n") + "\n</body>\n</html>\n```\n\nTap **Preview** to try it."
        } else if prompt.lowercased().contains("essay") {
            reply += (1...24).map { "Paragraph \($0). A bonsai is shaped slowly, with **patient** pruning and wiring over many seasons, and a small model is shaped much the same way." }.joined(separator: "\n\n")
        } else {
            reply += "Here is a **ternary** weight in a nutshell:\n\n1. Every weight is `-1`, `0` or `+1`.\n2. That is about *1.58 bits* each.\n\n```swift\nlet trits: [Int8] = [-1, 0, 1]\nprint(trits.map { $0 * 2 })\n```\n\n| Packing | Bits |\n|---|---|\n| PTQ1_0 | 1.76 |\n| Q2_0 | 2.0 |\n\n> Running in the simulator with a mock engine."
        }
        for i in 1...5 { try await Task.sleep(nanoseconds: 40_000_000); onProgress(Double(i) / 5) }
        var n = 0
        var chunk = ""
        for ch in reply {
            if mockCancelled { break }
            chunk.append(ch)
            if chunk.count >= 4 { onPiece(chunk); chunk = ""; n += 1; try await Task.sleep(nanoseconds: 15_000_000) }
        }
        if !chunk.isEmpty { onPiece(chunk) }
        var s = GenStats(); s.tokens = n; s.seconds = Double(n) / 10.5; s.contextUsed = 420; s.contextSize = 8192; s.promptTokens = 400
        s.stop = mockCancelled ? "cancelled" : "eos"
        return s
    }
}
