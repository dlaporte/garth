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
    static let modelName = "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf"
    static let visionName = "Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf"
    static let base = "https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/"
    static let modelBytes: Int64 = 5_993_834_848
    static let visionBytes: Int64 = 629_000_000

    private static func find(_ test: (String) -> Bool) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: ChatStore.documents, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.pathExtension.lowercased() == "gguf" && test($0.lastPathComponent.lowercased()) }
    }
    static var model: URL? { find { !$0.contains("mmproj") } }
    static var vision: URL? { find { $0.contains("mmproj") } }

    static func size(_ url: URL?) -> Int64 {
        guard let url else { return 0 }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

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

    var visionAvailable: Bool { EngineService.mock || ModelFiles.vision != nil }

    init() { refreshFiles() }

    func refreshFiles() {
        if EngineService.mock { if state == .idle { state = .ready; loadedContext = 8192 }; return }
        if ModelFiles.model == nil { state = .missingModel }
        else if state == .missingModel { state = .idle }
    }

    private var loadTask: Task<Void, Error>?

    /// Loads (or reloads at a different context size). Safe to call before every request;
    /// concurrent callers share one load. The load task clears itself before it completes,
    /// so anyone waiting on it resumes with `loadTask == nil`.
    func ensureLoaded(context: Int) async throws {
        if EngineService.mock { return }
        if let t = loadTask { _ = try? await t.value }
        if state == .ready && loadedContext == context { return }
        if let t = loadTask { return try await t.value }
        guard let model = ModelFiles.model else { state = .missingModel; throw EngineError.loadFailed("the model file is not on this iPhone yet") }
        state = .loading
        let vision = ModelFiles.vision
        ModelFiles.excludeFromBackup(model); ModelFiles.excludeFromBackup(vision)
        let cache = ChatStore.shared.cacheDir
        let task = Task { @MainActor [engine, queue] in
            defer { self.loadTask = nil }
            do {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                    queue.async {
                        do {
                            engine.cacheDirectory = cache
                            let t0 = Date()
                            try engine.load(modelPath: model.path, mmprojPath: vision?.path, nCtx: Int32(context), compactCache: context >= 16384)
                            engineLog(String(format: "model loaded in %.1fs, ctx %d, footprint %d MB", Date().timeIntervalSince(t0), context, footprintMB()))
                            k.resume()
                        } catch { k.resume(throwing: error) }
                    }
                }
                self.loadedContext = context
                self.state = .ready
                self.memoryMB = footprintMB()
            } catch {
                self.state = .failed("\(error)")
                throw error
            }
        }
        loadTask = task
        try await task.value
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
                        Task { @MainActor in self.state = ModelFiles.model == nil ? .missingModel : .idle; self.loadedContext = 0 }
                    }
                    k.resume(throwing: error)
                }
            }
        }
    }

    /// Loads the model and pre-reads the system prompt in the background.
    func prewarm(context: Int, system: Segment?, force: Bool = false) {
        guard !EngineService.mock, !suspended, ModelFiles.model != nil else { return }
        Task {
            guard (try? await ensureLoaded(context: context)) != nil, let system, !busy else { return }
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
        state = ModelFiles.model == nil ? .missingModel : .idle
        loadedContext = 0
    }

    func resume() { suspended = false }

    func cancel() { engine.cancelFlag = true; mockCancelled = true }

    func unload() {
        guard !EngineService.mock else { return }
        queue.async { [engine] in engine.unload() }
        state = ModelFiles.model == nil ? .missingModel : .idle
        loadedContext = 0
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
