import Foundation
import Metal
import llama

enum EngineError: Error, CustomStringConvertible {
    case notLoaded, loadFailed(String), decodeFailed(Int32), cancelled
    /// Anything else that stopped a request; the text is the whole message.
    case failed(String)
    case contextOverflow(needed: Int, size: Int)
    case vision(String)
    var description: String {
        switch self {
        case .notLoaded: return "The model is not loaded."
        case .loadFailed(let m): return "Could not load the model: \(m)"
        case .failed(let m): return m.prefix(1).uppercased() + m.dropFirst()
        case .decodeFailed(let rc): return "The model ran out of GPU memory or hit an error while processing (code \(rc)). It will reload on your next message; if this repeats, choose a smaller context window in Settings."
        case .cancelled: return "Stopped."
        case .contextOverflow(let n, let s): return "The conversation (\(n) tokens) no longer fits in the \(s)-token context."
        case .vision(let m): return "Image input failed: \(m)"
        }
    }
}

/// Diagnostic lines for the console. They can quote chat text, so a release build stays silent unless asked (GARTH_VERBOSE).
func engineLog(_ s: @autoclosure () -> String) {
    guard engineLogEnabled else { return }
    print("GARTH " + s()); fflush(stdout)
}
private let engineLogEnabled: Bool = {
    #if DEBUG
    return true
    #else
    return ProcessInfo.processInfo.environment["GARTH_VERBOSE"] != nil
    #endif
}()

/// Thin, single-threaded wrapper over PrismML's llama.cpp build. Call from one serial queue.
///
/// Bonsai 2.5 has recurrent-state layers, so its memory cannot be rewound to an arbitrary
/// point. The engine therefore only ever appends: when a request extends what is already in
/// memory it decodes just the new turns, otherwise it clears and re-reads everything.
/// A stop request for one piece of engine work. The requester keeps it, so a stop asked for while the work
/// is still waiting in the queue is not forgotten, and stopping one request leaves the others alone.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

final class LlamaEngine {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var mctx: OpaquePointer?
    /// The vision file is loaded with the first photo, not with the model. Read from other threads only as a hint.
    var visionLoaded: Bool { mctx != nil }
    private var batch = llama_batch()
    private var batchCapacity: Int32 = 0

    private(set) var nCtx: Int32 = 0
    private var nPast: Int32 = 0             // next position
    private var nCells: Int32 = 0            // memory cells in use (differs from nPast after images)
    private var committed: [String] = []     // keys of segments fully in memory
    private var pendingGen: UUID?            // generation sitting after `committed` (assistant turn not yet closed)
    private var memoryDirty = false
    private var mmprojPath: String?
    private var compact = false
    /// Mixed into snapshot file names so one model's saved state is never restored into another.
    var cacheTag = ""
    // whole-prompt path: one entry per memory cell (image cells carry a negative id), with each entry's position
    private var evalToks: [llama_token] = []
    private var evalPos: [Int32] = []

    /// The current request's stop signal, checked between batches and tokens.
    private var cancel = CancelToken()
    private var cancelFlag: Bool { cancel.isCancelled }
    var isLoaded: Bool { ctx != nil }

    private static let backend: Void = {
        llama_log_set({ level, text, _ in
            // keep the console readable: warnings and errors only
            if let text, level.rawValue >= 3 || ProcessInfo.processInfo.environment["GARTH_VERBOSE"] == "1" { fputs(text, stdout) }
        }, nil)
        llama_backend_init()
    }()

    func load(modelPath: String, mmprojPath: String?, nCtx: Int32, nGpuLayers: Int32 = 99, nBatch: Int32 = 32, compactCache: Bool = false) throws {
        _ = LlamaEngine.backend
        let replacing = model != nil
        if replacing { engineLog("load: freeing the model in memory first") }
        unload()
        if replacing { engineLog("load: freed"); LlamaEngine.waitForRelease() }
        var mp = llama_model_default_params()
        mp.n_gpu_layers = nGpuLayers
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        mp.load_mtp = false
        guard let m = llama_model_load_from_file(modelPath, mp) else { throw EngineError.loadFailed("the file may be incomplete or damaged, or not a model Garth can read. If it keeps failing, delete it in Models and download it again") }
        model = m
        vocab = llama_model_get_vocab(m)
        engineLog("load: weights in, creating a \(nCtx)-token context")
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(nCtx)
        cp.n_batch = UInt32(nBatch)
        cp.n_ubatch = UInt32(nBatch)
        if compactCache { cp.type_k = GGML_TYPE_Q4_0; cp.type_v = GGML_TYPE_Q4_0 }   // 4-bit attention cache: ~3.5x smaller
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m); model = nil; vocab = nil
            throw EngineError.loadFailed("could not create a \(nCtx)-token context (not enough memory?)")
        }
        ctx = c
        self.nCtx = Int32(llama_n_ctx(c))
        batchCapacity = nBatch
        batch = llama_batch_init(nBatch, 0, 1)
        self.mmprojPath = mmprojPath
        compact = compactCache
        resetMemory()
    }

    /// Freed graphics memory is not handed back at once. Loading the next model (or the same one with a larger window)
    /// before it is would briefly hold both, and iOS closes the app for that: seen on the iPhone going from a 16K to a
    /// 64K window. So wait until the old memory has really gone, or stops shrinking.
    static func waitForRelease(timeout: TimeInterval = 10) {
        guard let gpu = MTLCreateSystemDefaultDevice() else { return }
        let t0 = Date()
        var last = gpu.currentAllocatedSize, still = 0
        while Date().timeIntervalSince(t0) < timeout {
            if last < 300 << 20 { break }
            Thread.sleep(forTimeInterval: 0.1)
            let now = gpu.currentAllocatedSize
            still = now < last ? 0 : still + 1
            last = now
            if still >= 15 { break }            // nothing has been released for 1.5 s: this is as low as it goes
        }
        engineLog(String(format: "released: graphics %d MB after %.1fs", last >> 20, Date().timeIntervalSince(t0)))
    }

    func unload() {
        if let mctx { mtmd_free(mctx) }
        if batchCapacity > 0 { llama_batch_free(batch); batchCapacity = 0 }
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        mctx = nil; ctx = nil; model = nil; vocab = nil
        nPast = 0; nCells = 0; committed = []; pendingGen = nil; evalToks = []; evalPos = []
        nCtx = 0; memoryDirty = false; mmprojPath = nil; compact = false
    }

    deinit { unload() }

    func resetMemory() {
        if let ctx { llama_memory_clear(llama_get_memory(ctx), true) }
        nPast = 0; nCells = 0; committed = []; pendingGen = nil; memoryDirty = false; evalToks = []; evalPos = []
    }

    // MARK: tokens

    func tokenize(_ text: String, special: Bool = true, addSpecial: Bool = false) -> [llama_token] {
        guard let vocab else { return [] }
        let utf8 = Array(text.utf8)
        if utf8.isEmpty { return [] }
        var toks = [llama_token](repeating: 0, count: utf8.count + 8)
        let n = utf8.withUnsafeBufferPointer { p in
            p.baseAddress!.withMemoryRebound(to: CChar.self, capacity: utf8.count) {
                llama_tokenize(vocab, $0, Int32(utf8.count), &toks, Int32(toks.count), addSpecial, special)
            }
        }
        return n > 0 ? Array(toks.prefix(Int(n))) : []
    }

    func countTokens(_ text: String) -> Int { tokenize(text).count }

    private func piece(_ tok: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 128)
        var n = llama_token_to_piece(vocab, tok, &buf, 128, 0, true)
        if n < 0 { buf = [CChar](repeating: 0, count: Int(-n)); n = llama_token_to_piece(vocab, tok, &buf, -n, 0, true) }
        return n > 0 ? buf.prefix(Int(n)).map { UInt8(bitPattern: $0) } : []
    }

    private func decode(_ toks: [llama_token], logitsLast: Bool, progress: ((Int) -> Void)? = nil) throws {
        guard let ctx else { throw EngineError.notLoaded }
        var i = 0
        while i < toks.count {
            if cancelFlag { memoryDirty = true; throw EngineError.cancelled }
            let n = min(Int(batchCapacity), toks.count - i)
            for j in 0..<n {
                batch.token[j] = toks[i + j]
                batch.pos[j] = nPast + Int32(j)
                batch.n_seq_id[j] = 1
                batch.seq_id[j]![0] = 0
                batch.logits[j] = 0
            }
            if logitsLast && i + n == toks.count { batch.logits[n - 1] = 1 }
            batch.n_tokens = Int32(n)
            let rc = llama_decode(ctx, batch)
            if rc != 0 { memoryDirty = true; throw EngineError.decodeFailed(rc) }
            nPast += Int32(n); nCells += Int32(n); i += n
            progress?(n)
        }
    }

    // MARK: vision

    private func ensureVision() throws -> OpaquePointer {
        if let mctx { return mctx }
        guard let path = mmprojPath, let model else { throw EngineError.vision("the vision file is not installed") }
        var p = mtmd_context_params_default()
        p.use_gpu = true
        p.print_timings = false
        p.warmup = false
        guard let m = mtmd_init_from_file(path, model, p) else { throw EngineError.vision("could not load the vision file") }
        mctx = m
        return m
    }

    /// A segment prepared for decoding: plain tokens, or vision chunks.
    private enum Prepared {
        case tokens([llama_token])
        case chunks(OpaquePointer, count: Int)   // count = memory cells used
        var count: Int { switch self { case .tokens(let t): return t.count; case .chunks(_, let c): return c } }
    }

    private func prepare(_ seg: Segment, addSpecial: Bool = false) throws -> Prepared {
        if seg.images.isEmpty { return .tokens(tokenize(seg.text, addSpecial: addSpecial)) }
        let m = try ensureVision()
        var bitmaps: [OpaquePointer?] = []
        defer { for b in bitmaps { if let b { mtmd_bitmap_free(b) } } }
        for d in seg.images {
            let w = d.withUnsafeBytes { raw in
                mtmd_helper_bitmap_init_from_buf(m, raw.bindMemory(to: UInt8.self).baseAddress, d.count, false, mtmd_helper_init_opt_default())
            }
            guard let b = w.bitmap else { throw EngineError.vision("unreadable image") }
            bitmaps.append(b)
        }
        guard let chunks = mtmd_input_chunks_init() else { throw EngineError.vision("out of memory") }
        let rc: Int32 = seg.text.withCString { cs in
            var t = mtmd_input_text(text: cs, text_len: strlen(cs), add_special: addSpecial, parse_special: true)
            return bitmaps.withUnsafeBufferPointer { bp in
                mtmd_tokenize(m, chunks, &t, bp.baseAddress, bp.count)
            }
        }
        if rc != 0 { mtmd_input_chunks_free(chunks); throw EngineError.vision("tokenize failed (\(rc))") }
        return .chunks(chunks, count: Int(mtmd_helper_get_n_tokens(chunks)))
    }

    private func free(_ p: [Prepared]) { for x in p { if case .chunks(let c, _) = x { mtmd_input_chunks_free(c) } } }

    // MARK: generation

    /// Brings the model's memory in line with `segments` (the last one being the generation prompt),
    /// then generates. `onProgress` reports prompt reading (0...1); `onPiece` streams raw output text.
    func generate(segments: [Segment], genID: UUID, params: SamplingParams, cancel: CancelToken = CancelToken(),
                  onProgress: @escaping (Double) -> Void, onPiece: (String) -> Void) throws -> GenStats {
        guard let ctx, let vocab else { throw EngineError.notLoaded }
        self.cancel = cancel
        var stats = GenStats()
        stats.contextSize = Int(nCtx)
        let t0 = Date()

        // 1. Work out how much of the request is already in memory.
        var start = 0
        var closeAssistant = false
        if !memoryDirty, segments.count > committed.count,
           zip(committed, segments).allSatisfy({ $0 == $1.key }) {
            start = committed.count
            if let pg = pendingGen {
                if segments[start].genID == pg, start + 1 < segments.count { closeAssistant = true; start += 1 }
                else { start = -1 }
            }
        } else { start = -1 }
        if start < 0 || !evalToks.isEmpty { resetMemory(); start = 0 }
        if start == 0, nPast == 0, segments.count > 1, segments[0].isSystem, restorePrefix(segments[0]) { start = 1 }
        let cachePrefix = start == 0 && nPast == 0 && segments.count > 1 && segments[0].isSystem

        // 2. Tokenise what is new and make sure it fits.
        let fresh = Array(segments[start...])
        var prepared: [Prepared] = []
        defer { free(prepared) }
        for s in fresh { prepared.append(try prepare(s)) }
        let closing = closeAssistant ? tokenize("<|im_end|>\n") : []
        let newCount = prepared.reduce(closing.count) { $0 + $1.count }
        // Leave room for a real reply, so a turn is trimmed before it would be cut short.
        let reserve = min(params.maxTokens, 640, Int(nCtx) / 4)
        if Int(nCells) + newCount + reserve > Int(nCtx) {
            throw EngineError.contextOverflow(needed: Int(nCells) + newCount + reserve, size: Int(nCtx))
        }

        // 3. Decode it.
        var done = 0
        let tick: (Int) -> Void = { n in done += n; onProgress(min(1, Double(done) / Double(max(1, newCount)))) }
        if closeAssistant {
            try decode(closing, logitsLast: false, progress: tick)
            committed.append(segments[start - 1].key)
            pendingGen = nil
        }
        for (i, p) in prepared.enumerated() {
            let last = i == prepared.count - 1
            switch p {
            case .tokens(let t):
                try decode(t, logitsLast: last, progress: tick)
            case .chunks(let c, let n):
                if cancelFlag { memoryDirty = true; throw EngineError.cancelled }
                var newPast = nPast
                let rc = mtmd_helper_eval_chunks(try ensureVision(), ctx, c, nPast, 0, batchCapacity, last, &newPast)
                if rc != 0 { memoryDirty = true; throw EngineError.decodeFailed(rc) }
                nPast = newPast; nCells += Int32(n)
                tick(n)
            }
            if !last { committed.append(fresh[i].key) }
            if i == 0 && cachePrefix { savePrefix(fresh[0]) }
        }
        pendingGen = genID
        llama_synchronize(ctx)
        stats.promptTokens = Int(nCells)
        stats.newPromptTokens = newCount
        stats.promptSeconds = Date().timeIntervalSince(t0)

        // 4. Sample.
        try sample(params: params, stops: ["</tool_call>"], keepToolCallEnd: true, stats: &stats, onPiece: onPiece)
        return stats
    }

    /// Samples until end of turn, a stop string, the token limit or cancellation.
    private func sample(params: SamplingParams, stops: [String], keepToolCallEnd: Bool, grammar: (() -> UnsafeMutablePointer<llama_sampler>?)? = nil,
                        stats: inout GenStats, onPiece: (String) -> Void) throws {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        defer { llama_sampler_free(chain) }
        // First in the chain: it only removes tokens the call format forbids, and must do so before top-k and top-p
        // narrow the choice, or nothing allowed could be left.
        if let g = grammar?() { llama_sampler_chain_add(chain, g) }
        if params.repeatPenalty != 1 {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 128, params.repeatPenalty, 0, 0))
        }
        if params.temperature <= 0.01 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(params.topK))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(params.topP, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(params.temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        }

        let t1 = Date()
        var pending = [UInt8]()
        var text = "", sent = text.startIndex       // everything before `sent` has been handed to onPiece
        // Text that might be the start of a stop string is held back until it is known not to be one.
        func flush(upTo end: String.Index) { if sent < end { onPiece(String(text[sent..<end])); sent = end } }
        let longestStop = stops.map(\.count).max() ?? 0
        stats.stop = .length
        while stats.tokens < params.maxTokens {
            if cancelFlag { stats.stop = .cancelled; break }
            if nCells + 4 >= nCtx { stats.stop = .context; break }
            let tok = llama_sampler_sample(chain, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { stats.stop = .eos; break }
            pending += piece(tok)
            if let s = String(bytes: pending, encoding: .utf8) { pending.removeAll(); text += s }
            else if pending.count > 16 { pending.removeAll() }
            let at = nPast
            try decode([tok], logitsLast: true)
            if trackCells { evalToks.append(tok); evalPos.append(at) }
            stats.tokens += 1
            if stops.isEmpty { flush(upTo: text.endIndex); continue }
            // a stop can arrive inside a longer piece, so look through the unsent tail rather than only at the very end
            let from = text.index(sent, offsetBy: -min(longestStop, text.distance(from: text.startIndex, to: sent)))
            if let hit = stops.compactMap({ s in text.range(of: s, range: from..<text.endIndex).map { (s, $0) } }).min(by: { $0.1.lowerBound < $1.1.lowerBound }) {
                let isCall = keepToolCallEnd && hit.0 == "</tool_call>"
                flush(upTo: isCall ? hit.1.upperBound : max(sent, hit.1.lowerBound))     // the call's closing tag is part of the output
                stats.stop = isCall ? .tool : .stop
                break
            }
            let held = stops.compactMap { PromptRenderer.partialTagStart(text, tag: $0) }.min() ?? text.endIndex
            flush(upTo: max(sent, held))
        }
        if stats.stop != .tool && stats.stop != .stop { flush(upTo: text.endIndex) }
        stats.seconds = Date().timeIntervalSince(t1)
        stats.contextUsed = Int(nCells)
    }

    // MARK: whole-prompt generation
    // Models that use their own chat template hand over one rendered prompt. What is already in memory is kept
    // up to the first token that differs; the rest is removed when the model allows it, or everything is re-read.

    private var trackCells = false

    private enum Item {
        case text([llama_token])
        case image(OpaquePointer, cells: Int, id: llama_token)
    }

    /// `grammar` makes the sampler that holds a tool call to its template's format (ChatTemplate.grammar); the sampler chain takes it over.
    func generate(prompt: String, images: [Data], addSpecial: Bool, stops: [String], params: SamplingParams, cancel: CancelToken = CancelToken(),
                  grammar: (() -> UnsafeMutablePointer<llama_sampler>?)? = nil,
                  onProgress: @escaping (Double) -> Void, onPiece: (String) -> Void) throws -> GenStats {
        guard let ctx else { throw EngineError.notLoaded }
        self.cancel = cancel
        var stats = GenStats()
        stats.contextSize = Int(nCtx)
        let t0 = Date()
        if memoryDirty || !committed.isEmpty || pendingGen != nil { resetMemory() }

        // 1. Tokenise.
        let prepared = try prepare(Segment(text: prompt, images: images), addSpecial: addSpecial)
        defer { free([prepared]) }
        var items: [Item] = []
        switch prepared {
        case .tokens(let t): items = [.text(t)]
        case .chunks(let chunks, _):
            var imageIndex = 0
            for i in 0..<mtmd_input_chunks_size(chunks) {
                guard let c = mtmd_input_chunks_get(chunks, i) else { continue }
                if mtmd_input_chunk_get_type(c) == MTMD_INPUT_CHUNK_TYPE_TEXT {
                    var n = 0
                    if let p = mtmd_input_chunk_get_tokens_text(c, &n) { items.append(.text(Array(UnsafeBufferPointer(start: p, count: n)))) }
                } else {
                    var h = Hasher64(); if imageIndex < images.count { h.add(images[imageIndex]) }; imageIndex += 1
                    items.append(.image(c, cells: mtmd_input_chunk_get_n_tokens(c), id: -llama_token(h.value % 2_000_000_000) - 1))
                }
            }
        }
        var want: [llama_token] = []
        for it in items {
            switch it {
            case .text(let t): want += t
            case .image(_, let n, let id): want += [llama_token](repeating: id, count: n)
            }
        }
        guard !want.isEmpty else { throw EngineError.failed("the prompt was empty") }

        // 2. Keep the matching prefix; never split an image, and always leave at least one token to read.
        var keep = 0
        while keep < min(want.count, evalToks.count), want[keep] == evalToks[keep] { keep += 1 }
        if keep == want.count { keep -= 1 }
        while keep > 0, want[keep] < 0, want[keep - 1] == want[keep] { keep -= 1 }
        if keep < evalToks.count {
            if keep > 0, llama_memory_seq_rm(llama_get_memory(ctx), 0, evalPos[keep], -1) {
                nPast = evalPos[keep]; nCells = Int32(keep)
                evalToks.removeSubrange(keep...); evalPos.removeSubrange(keep...)
            } else { resetMemory(); keep = 0 }
        }
        let reserve = min(params.maxTokens, 640, Int(nCtx) / 4)
        if want.count + reserve > Int(nCtx) { throw EngineError.contextOverflow(needed: want.count + reserve, size: Int(nCtx)) }

        // 3. Read what is new.
        let newCount = want.count - keep
        var done = 0
        let tick: (Int) -> Void = { n in done += n; onProgress(min(1, Double(done) / Double(max(1, newCount)))) }
        var offset = 0
        for (i, it) in items.enumerated() {
            let last = i == items.count - 1
            switch it {
            case .text(let t):
                let from = max(0, keep - offset)
                offset += t.count
                guard from < t.count else { continue }
                let fresh = Array(t[from...])
                let at = nPast
                do { try decode(fresh, logitsLast: last, progress: tick) } catch { memoryDirty = true; throw error }
                evalToks += fresh; evalPos += (0..<fresh.count).map { at + Int32($0) }
            case .image(let c, let n, let id):
                offset += n
                guard offset > keep else { continue }
                if cancelFlag { memoryDirty = true; throw EngineError.cancelled }
                let at = nPast
                var newPast = nPast
                let rc = mtmd_helper_eval_chunk_single(try ensureVision(), ctx, c, nPast, 0, batchCapacity, last, &newPast)
                if rc != 0 { memoryDirty = true; throw EngineError.decodeFailed(rc) }
                nPast = newPast; nCells += Int32(n)
                evalToks += [llama_token](repeating: id, count: n); evalPos += [Int32](repeating: at, count: n)
                tick(n)
            }
        }
        llama_synchronize(ctx)
        stats.promptTokens = Int(nCells)
        stats.newPromptTokens = newCount
        stats.promptSeconds = Date().timeIntervalSince(t0)

        trackCells = true
        defer { trackCells = false }
        try sample(params: params, stops: stops, keepToolCallEnd: false, grammar: grammar, stats: &stats, onPiece: onPiece)
        return stats
    }

    /// Facts read from the loaded model.
    var trainedContext: Int { model.map { Int(llama_model_n_ctx_train($0)) } ?? 0 }
    var canShift: Bool { ctx.map { llama_memory_can_shift(llama_get_memory($0)) } ?? false }
    func meta(_ key: String) -> String? {
        guard let model else { return nil }
        var buf = [CChar](repeating: 0, count: 1 << 16)
        let n = llama_model_meta_val_str(model, key, &buf, buf.count)
        return n >= 0 ? String(cString: buf) : nil
    }
    /// The raw model handle, for the chat-template bridge.
    var modelHandle: OpaquePointer? { model }

    // MARK: system-prompt cache
    // Reading a long system prompt (tools, persona) costs tens of seconds, so its memory state is
    // saved once and restored for every later chat that starts with the same text.

    var cacheDirectory: URL?
    static var restoreEnabled = ProcessInfo.processInfo.environment["GARTH_RESTORE"] != "0"
    private let minCacheTokens = 150

    private func cacheURL(_ seg: Segment) -> URL? {
        cacheDirectory?.appendingPathComponent("prefix-\(cacheTag)\(seg.key)-\(nCtx)-\(compact ? "q4" : "f16").state")
    }

    private func savePrefix(_ seg: Segment) {
        guard let ctx, let url = cacheURL(seg), nPast >= minCacheTokens else { return }
        if FileManager.default.fileExists(atPath: url.path) { return }       // already saved; each file is ~190 MB
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let marker = [llama_token](repeating: 0, count: Int(nPast))
        let n = llama_state_seq_save_file(ctx, url.path, 0, marker, marker.count)
        engineLog("prefix cache save: bytes \(n) tokens \(marker.count)")
        if n == 0 { try? FileManager.default.removeItem(at: url) }
    }

    private func restorePrefix(_ seg: Segment) -> Bool {
        // Verified on the iPhone 2026-11-25 (1.4 s to first read instead of ~45 s). GARTH_RESTORE=0 turns it off.
        guard LlamaEngine.restoreEnabled else { return false }
        guard let ctx, let url = cacheURL(seg), seg.images.isEmpty, FileManager.default.fileExists(atPath: url.path) else { return false }
        var toks = [llama_token](repeating: 0, count: Int(nCtx))
        var count = 0
        let n = llama_state_seq_load_file(ctx, url.path, 0, &toks, toks.count, &count)
        engineLog("prefix cache load: bytes \(n) tokens \(count)")
        guard n > 0, count > 0 else {
            try? FileManager.default.removeItem(at: url)
            llama_memory_clear(llama_get_memory(ctx), true)
            return false
        }
        nPast = Int32(count); nCells = Int32(count)
        committed = [seg.key]
        return true
    }

    /// Reads (or restores) a system prompt ahead of the first message so the user does not wait for it.
    /// Reads the system prompt ahead of the first message. With `force`, whatever conversation is in memory is
    /// dropped first (used when a new chat is opened, since that chat would have to start over anyway).
    func warm(_ seg: Segment, force: Bool = false, cancel: CancelToken = CancelToken()) throws {
        guard ctx != nil, seg.isSystem else { return }
        if committed == [seg.key], !memoryDirty { return }         // already read and nothing after it
        if nPast != 0 || !committed.isEmpty || memoryDirty { guard force || memoryDirty else { return }; resetMemory() }
        if restorePrefix(seg) { return }
        self.cancel = cancel
        do { try decode(tokenize(seg.text), logitsLast: false) } catch { resetMemory(); throw error }
        committed = [seg.key]
        savePrefix(seg)
    }

    /// Experiment hook used by the test harness: can memory be rewound part-way?
    func canRewind(to pos: Int32) -> Bool {
        guard let ctx else { return false }
        return llama_memory_seq_rm(llama_get_memory(ctx), 0, pos, -1)
    }
}
