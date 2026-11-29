import Foundation

/// Sampling values for one model. Every field is optional: a publisher may give only some, and the user may change only some.
struct ModelSampling: Codable, Equatable, Hashable {
    var temperature: Float?
    var topP: Float?
    var topK: Int32?
    var repeatPenalty: Float?
    var isEmpty: Bool { temperature == nil && topP == nil && topK == nil && repeatPenalty == nil }

    /// Fills `base` with whichever values are set here.
    func applied(to base: SamplingParams) -> SamplingParams {
        var s = base
        if let v = temperature { s.temperature = v }
        if let v = topP { s.topP = v }
        if let v = topK { s.topK = v }
        if let v = repeatPenalty { s.repeatPenalty = v }
        return s
    }

    /// Reads an Ollama-style `params` file or a `generation_config.json`; both use these key names.
    init?(json: [String: Any]) {
        func num(_ k: String) -> Double? { (json[k] as? NSNumber)?.doubleValue }
        if json["do_sample"] as? Bool == false { return nil }          // greedy decoding is a test setting, not advice
        temperature = num("temperature").flatMap { (0...2).contains($0) ? Float($0) : nil }
        topP = num("top_p").flatMap { $0 > 0 && $0 <= 1 ? Float($0) : nil }
        topK = num("top_k").flatMap { $0 >= 1 && $0 <= 1000 ? Int32($0) : nil }
        repeatPenalty = (num("repeat_penalty") ?? num("repetition_penalty")).flatMap { (0.5...2).contains($0) ? Float($0) : nil }
        if isEmpty { return nil }
    }
    init(temperature: Float? = nil, topP: Float? = nil, topK: Int32? = nil, repeatPenalty: Float? = nil) {
        self.temperature = temperature; self.topP = topP; self.topK = topK; self.repeatPenalty = repeatPenalty
    }
}

/// One model the app can talk to: a GGUF file on the phone, or Apple's built-in on-device model.
struct ModelRef: Codable, Identifiable, Equatable, Hashable {
    enum Kind: String, Codable { case gguf, apple }
    /// How prompts are built for a GGUF model: the hand-tuned Bonsai renderer, or the model's own chat template.
    enum Format: String, Codable { case bonsai, template }

    var id: String                      // gguf: file name; apple: "apple"
    var kind: Kind = .gguf
    var name: String
    var file: String?                   // file names inside Documents
    var mmproj: String?
    var repo: String?
    var sha256: String?
    var bytes: Int64 = 0
    var mmprojBytes: Int64 = 0
    var architecture: String?
    var quant = ""
    var trainedContext: Int?
    var parameterCount: Int64?
    var format: Format = .template
    var supportsTools = true            // refined from the chat template once the model has been loaded
    var supportsThinking = true
    var measuredTPS: Double?
    var measuredMB: Int?
    /// What the model really took on this iPhone right after a load, by context window: [graphics MB, app MB].
    /// Larger windows are judged from these in place of the estimate.
    var loads: [Int: [Int]]?
    var fewerTools: Bool?               // nil = decided by size
    var context: Int?                   // window chosen for this model; nil = automatic
    var upstreamChanged: Bool?          // the publisher has replaced this file since it was downloaded
    var upstreamChecked: Date?
    var summarise: Bool?                // when the window fills: summarise the older messages (nil = yes) or just drop them
    var recommended: ModelSampling?     // what the model's publisher suggests, fetched from Hugging Face
    var recommendedSource: String?      // where that came from, e.g. "unsloth/Qwen3-4B-GGUF"
    var sampling: ModelSampling?        // the user's own choices; unset fields fall back to the recommendation
    var loadKilled: Bool?               // iOS closed the app while this model was loading; cleared when it is chosen again or loads
    var samplingLookup: Int?            // version of the lookup that last ran for this model (it may have found nothing)

    /// Small models pick the wrong tool, or invent arguments, when shown a long list.
    var isSmall: Bool {
        switch kind {
        case .apple: return true
        case .gguf:
            if let p = parameterCount, p > 0 { return p < 8_000_000_000 }
            return bytes > 0 && bytes < 5_000_000_000
        }
    }
    /// The built-in model with its own prompt format, as opposed to one rendered by its chat template.
    var isBonsai: Bool { kind == .gguf && format == .bonsai }

    /// The tools this model is offered, out of those switched on in Settings.
    /// Bonsai always gets the full list: its saved start-up state depends on it.
    func toggles(_ t: ToolToggles) -> ToolToggles {
        var t = usesFewerTools ? t.reduced : t
        if !hasVision && !isBonsai { t.photos = false }      // it could not look at them
        return t
    }
    var usesFewerTools: Bool { !isBonsai && (fewerTools ?? isSmall) }

    var hasVision: Bool { mmproj != nil || kind == .apple }

    /// Stable tag for per-model caches (a replaced file of the same name gets a new one).
    var cacheTag: String {
        var h = Hasher64(); h.add(id); h.add(String(bytes))
        return String(h.value, radix: 16)
    }

    /// Plain-language line for lists.
    var summary: String {
        switch kind {
        case .apple: return "Apple's built-in model · no download"
        case .gguf:
            var what = hasVision ? "Chat and photos" : "Text chat"
            if supportsTools { what += ", tools" }
            return what + " · " + ModelRef.sizeText(bytes + mmprojBytes)
        }
    }

    static func sizeText(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        return gb >= 1 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }

    /// "gemma-3-4b-it-Q4_K_M.gguf" -> "Gemma 3 4B": drops the packing and training-style suffixes and tidies the case.
    static func displayName(file: String) -> String {
        var s = (file as NSString).deletingPathExtension
        if let r = s.range(of: #"[-._]((UD-)?(PTQ|PQ)\d_\d|(UD-)?IQ\d_\w+|(UD-)?Q\d(_\w+)*|[Ff]16|[Ff]32|BF16|\d(\.\d)?bpw)$"#, options: .regularExpression) { s.removeSubrange(r) }
        let drop: Set<String> = ["it", "instruct", "chat", "gguf"]       // "it" = instruction-tuned; noise in a title
        let words = s.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init).filter { !drop.contains($0.lowercased()) }
        return words.map { w in
            if w.range(of: #"^\d+(\.\d+)?[bmk]$"#, options: [.regularExpression, .caseInsensitive]) != nil { return w.uppercased() }   // 4b -> 4B
            return w == w.lowercased() ? w.prefix(1).uppercased() + w.dropFirst() : w
        }.joined(separator: " ")
    }

    static func isBonsai25(_ file: String) -> Bool { file.lowercased().contains("bonsai-2.5") }
}

/// Per-model fixes that do not need an app update. Matched against the lower-cased model id and name.
struct ModelProfile: Codable {
    var match: String                   // regular expression
    var format: ModelRef.Format?
    var temperature: Float?
    var topP: Float?
    var topK: Int32?
    var repeatPenalty: Float?
    var stops: [String]?
    var template: String?               // chat template override
    var tools: Bool?                    // force tool support on or off
    var thinking: Bool?
    var note: String?

    static func find(_ profiles: [ModelProfile], for model: ModelRef) -> ModelProfile? {
        let hay = (model.id + " " + model.name).lowercased()
        return profiles.first { hay.range(of: $0.match, options: .regularExpression) != nil }
    }
}
