import Foundation

/// One model the app can talk to: a GGUF file on the phone, one of Apple's built-in models, or a server.
struct ModelRef: Codable, Identifiable, Equatable, Hashable {
    enum Kind: String, Codable { case gguf, apple, appleCloud, server }
    /// How prompts are built for a GGUF model: the hand-tuned Bonsai renderer, or the model's own chat template.
    enum Format: String, Codable { case bonsai, template }

    var id: String                      // gguf: file name; apple: "apple"; appleCloud: "apple-cloud"; server: "server:<uuid>"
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
    var serverURL: String?
    var serverModel: String?
    var fewerTools: Bool?               // nil = decided by size
    var context: Int?                   // window chosen for this model; nil = automatic

    /// Small models pick the wrong tool, or invent arguments, when shown a long list.
    var isSmall: Bool {
        switch kind {
        case .apple: return true
        case .gguf:
            if let p = parameterCount, p > 0 { return p < 8_000_000_000 }
            return bytes > 0 && bytes < 5_000_000_000
        case .appleCloud, .server: return false
        }
    }
    /// Bonsai always gets the full list: its saved start-up state depends on it.
    /// The tools this model is offered, out of those switched on in Settings.
    func toggles(_ t: ToolToggles) -> ToolToggles {
        var t = usesFewerTools ? t.reduced : t
        if !hasVision && !(kind == .gguf && format == .bonsai) { t.photos = false }      // it could not look at them
        return t
    }
    var usesFewerTools: Bool { !(kind == .gguf && format == .bonsai) && (fewerTools ?? isSmall) }

    var onDevice: Bool { kind == .gguf || kind == .apple }
    var hasVision: Bool { mmproj != nil || kind == .apple || kind == .appleCloud }

    /// Stable tag for per-model caches (a replaced file of the same name gets a new one).
    var cacheTag: String {
        var h = Hasher64(); h.add(id); h.add(String(bytes))
        return String(h.value, radix: 16)
    }

    /// Plain-language line for lists.
    var summary: String {
        switch kind {
        case .apple: return "Apple's built-in model · no download"
        case .appleCloud: return "Apple's larger model · runs in Apple's cloud"
        case .server: return "Your server · leaves this iPhone"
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
