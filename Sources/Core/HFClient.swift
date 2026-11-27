import Foundation

struct HFFile: Codable, Hashable { var name: String; var size: Int64; var sha256: String? }

struct HFRepo: Codable, Identifiable {
    var id: String                 // "owner/name"
    var downloads: Int; var likes: Int
    var architecture: String?      // from the gguf block
    var contextLength: Int?
    var parameterCount: Int64?     // gguf.total: checked against gemma-3-1b (999,885,952) and the 27B model (26.9e9)
    var chatTemplate: String?
    var files: [HFFile]            // all .gguf files with sizes
    var gated: Bool
    var revision: String?          // commit sha
}

struct HFModelChoice { var model: HFFile; var mmproj: HFFile?; var quant: String }   // one concrete download option

/// Hugging Face Hub, read-only and anonymous.
enum HFClient {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static let host = "https://huggingface.co"
    /// Pipelines a chat app can run; untagged repos are kept because many GGUF conversions carry no tag.
    private static let chatPipelines: Set<String> = ["text-generation", "image-text-to-text", "any-to-any", "text2text-generation"]

    /// GGUF chat repos, most downloaded first; an empty query lists what is trending.
    /// The search endpoint gives the gguf block (parameters, context, template) but file NAMES only: every size is 0 and
    /// sha256 nil here, so call `repo` for the one the user opens. Vision chat models are tagged image-text-to-text, so
    /// the pipeline is filtered here rather than with the server's single-valued `pipeline_tag`.
    static func search(_ query: String, limit: Int = 30, sort: String? = nil) async throws -> [HFRepo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var c = URLComponents(string: host + "/api/models")!
        // asked for a few extra because embedding and image repos are dropped below
        c.queryItems = [URLQueryItem(name: "filter", value: "gguf"), URLQueryItem(name: "direction", value: "-1"),
                        URLQueryItem(name: "sort", value: sort ?? (q.isEmpty ? "trendingScore" : "downloads")),
                        URLQueryItem(name: "limit", value: String(min(limit * 2, 100)))]
            + (q.isEmpty ? [] : [URLQueryItem(name: "search", value: q)])
            // expand[] replaces the default fields, so everything needed is named
            + ["gguf", "siblings", "downloads", "likes", "gated", "sha", "pipeline_tag"].map { URLQueryItem(name: "expand[]", value: $0) }
        guard let list = try await json(c.url!) as? [[String: Any]] else { throw Failure(description: "unexpected answer from Hugging Face") }
        let repos = list.filter { ($0["pipeline_tag"] as? String).map(chatPipelines.contains) ?? true }.compactMap(decode)
        return Array(repos.filter { !choices($0).isEmpty }.prefix(limit))
    }

    /// Full details, with file sizes and sha256 (`blobs=true`).
    static func repo(_ id: String) async throws -> HFRepo {
        let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        guard let url = URL(string: "\(host)/api/models/\(path)?blobs=true"),
              let d = try await json(url) as? [String: Any], let r = decode(d) else { throw Failure(description: "unexpected answer from Hugging Face") }
        return r
    }

    enum Recommendation { case found(ModelSampling, source: String), none, failed }

    /// The sampling values a model's publisher suggests. GGUF repos made for Ollama carry them in a `params` file;
    /// otherwise the repo the model was converted from may have them in `generation_config.json` (not readable when
    /// that repo is gated), and failing that another conversion of the same model may. `.failed` means the network did not answer, so it is worth asking again later.
    static func recommendedSampling(repo: String) async -> Recommendation {
        func fetch(_ repo: String, _ file: String) async -> (ModelSampling?, reached: Bool) {
            var req = URLRequest(url: downloadURL(repo: repo, file: file, revision: nil))
            req.setValue("garth/1", forHTTPHeaderField: "User-Agent")
            guard let (data, status) = try? await transport(req), status > 0 else { return (nil, false) }
            guard status == 200, data.count < 100_000, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (nil, true) }
            return (ModelSampling(json: obj), true)
        }
        let own = await fetch(repo, "params")
        if let s = own.0 { return .found(s, source: repo) }
        guard own.reached else { return .failed }
        let path = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        guard let url = URL(string: "\(host)/api/models/\(path)"), let info = try? await json(url) as? [String: Any] else { return .failed }
        let card = info["cardData"] as? [String: Any]
        let bases = (card?["base_model"] as? [String]) ?? (card?["base_model"] as? String).map { [$0] } ?? []
        guard let base = bases.first, base != repo else { return .none }
        let upstream = await fetch(base, "generation_config.json")
        if let s = upstream.0 { return .found(s, source: base) }
        guard upstream.reached else { return .failed }
        // Last resort: another conversion of the same model that does publish a `params` file. Second-hand, but
        // the same weights; only the most downloaded few are asked, which keeps odd derivatives out.
        var c = URLComponents(string: host + "/api/models")!
        c.queryItems = [URLQueryItem(name: "filter", value: "gguf"), URLQueryItem(name: "filter", value: "base_model:quantized:\(base)"),
                        URLQueryItem(name: "sort", value: "downloads"), URLQueryItem(name: "direction", value: "-1"), URLQueryItem(name: "limit", value: "5")]
        guard let others = try? await json(c.url!) as? [[String: Any]] else { return .failed }
        for other in others.compactMap({ $0["id"] as? String }) where other != repo {
            let r = await fetch(other, "params")
            if let s = r.0 { return .found(s, source: other) }
            if !r.reached { return .failed }
        }
        return .none
    }

    /// The network call, replaceable by the Mac test.
    static var transport: (URLRequest) async throws -> (Data, Int) = { req in
        var req = req
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func json(_ url: URL) async throws -> Any {
        var req = URLRequest(url: url)
        req.setValue("garth/1", forHTTPHeaderField: "User-Agent")
        let (data, status) = try await transport(req)
        // anonymous requests get 401 for private, gated-listing and nonexistent repos alike
        guard status == 200 else { throw Failure(description: status == 401 || status == 404 ? "model not found (or private)" : "Hugging Face answered \(status)") }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func decode(_ d: [String: Any]) -> HFRepo? {
        guard let id = (d["id"] ?? d["modelId"]) as? String else { return nil }
        let g = d["gguf"] as? [String: Any]
        let files = (d["siblings"] as? [[String: Any]] ?? []).compactMap { s -> HFFile? in
            guard let name = s["rfilename"] as? String, name.lowercased().hasSuffix(".gguf") else { return nil }
            let lfs = s["lfs"] as? [String: Any]
            return HFFile(name: name, size: (s["size"] as? NSNumber)?.int64Value ?? 0, sha256: lfs?["sha256"] as? String)
        }
        // gated is false, or the string "auto"/"manual"
        let gated = (d["gated"] as? String).map { $0 != "false" } ?? (d["gated"] as? Bool ?? false)
        return HFRepo(id: id, downloads: d["downloads"] as? Int ?? 0, likes: d["likes"] as? Int ?? 0,
                      architecture: g?["architecture"] as? String, contextLength: g?["context_length"] as? Int,
                      parameterCount: (g?["total"] as? NSNumber)?.int64Value, chatTemplate: g?["chat_template"] as? String,
                      files: files, gated: gated, revision: d["sha"] as? String)
    }

    // MARK: links

    /// Accepts `owner/name`, `owner/name:QUANT`, and hf.co / huggingface.co links to a repo, a tree, or a file
    /// (blob or resolve, any revision, any sub-directory). Anything else, bare words included, is nil.
    static func parseLink(_ text: String) -> (repo: String, file: String?, quant: String?)? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        var hadHost = false
        if let r = s.range(of: "^(https?://)?(www\\.)?(huggingface\\.co|hf\\.co)/", options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r); hadHost = true
        } else if s.contains("://") { return nil }
        if let cut = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<cut]) }
        var quant: String?
        if let colon = s.lastIndex(of: ":") {
            quant = String(s[s.index(after: colon)...]); s = String(s[..<colon])
            guard quant!.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false).map { $0.removingPercentEncoding ?? String($0) }
        let nameOK = { (p: String) in p.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil }
        guard parts.count >= 2, nameOK(parts[0]), nameOK(parts[1]), !["datasets", "spaces", "api", "docs", "collections"].contains(parts[0]) else { return nil }
        let repo = parts[0] + "/" + parts[1]
        var rest = Array(parts.dropFirst(2))
        if rest.last == "" { rest.removeLast() }   // trailing slash
        if rest.isEmpty { return (repo, nil, quant) }
        guard quant == nil else { return nil }
        if hadHost, rest[0] == "tree" { return (repo, nil, nil) }
        // blob/resolve carry a revision segment; a host-less owner/name/dir/file.gguf is taken as a path
        if hadHost { guard ["blob", "resolve"].contains(rest[0]), rest.count >= 3 else { return nil }; rest.removeFirst(2) }
        guard rest.last!.lowercased().hasSuffix(".gguf"), !rest.contains("") else { return nil }
        return (repo, rest.joined(separator: "/"), nil)
    }

    static func downloadURL(repo: String, file: String, revision: String?) -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        let path = "\(repo)/resolve/\(revision ?? "main")/\(file)".addingPercentEncoding(withAllowedCharacters: allowed)!
        return URL(string: "\(host)/\(path)")!
    }

    // MARK: files

    /// Every single-file model, smallest first, each with its projector if the repo has one.
    /// Left out: projectors, split multi-part files, and `mtp-…` draft heads, which are add-ons rather than models.
    static func choices(_ repo: HFRepo) -> [HFModelChoice] {
        let isProjector = { (f: HFFile) in f.name.lowercased().contains("mmproj") }
        let projectors = repo.files.filter(isProjector)
        // Repos also carry helper files (importance matrices, draft heads, LoRA patches). A real model cannot be smaller
        // than about one bit per weight, which rules those out when the parameter count is known.
        let floor = (repo.parameterCount ?? 0) >= 100_000_000 ? (repo.parameterCount ?? 0) / 8 : 0
        return repo.files.filter { f in
            let base = (f.name as NSString).lastPathComponent.lowercased()
            return !isProjector(f) && !base.hasPrefix("mtp-")
                && base.range(of: "-\\d{5}-of-\\d{5}\\.gguf$", options: .regularExpression) == nil
                && base.range(of: "imatrix|(^|[-_.])lora([-_.]|$)|(^|[-_.])patch|vocab|draft|embedding", options: .regularExpression) == nil
                && (f.size == 0 || f.size >= max(floor, 50_000_000))
        }
        .map { f in HFModelChoice(model: f, mmproj: projector(for: f, in: projectors), quant: quantName(f.name)) }
        .sorted { ($0.model.size, $0.model.name) < ($1.model.size, $1.model.name) }
    }

    /// Nearest projector: same directory first, then the same quant as the model, then Q8_0 before the float ones
    /// (it is the smallest that loses nothing visible, and memory is what the phone is short of), then the closest name.
    private static func projector(for model: HFFile, in all: [HFFile]) -> HFFile? {
        let dir = { (f: HFFile) in (f.name as NSString).deletingLastPathComponent }
        let quant = quantName(model.name), order = ["Q8_0", "F16", "BF16", "F32"]
        func rank(_ p: HFFile) -> (Int, Int, Int, Int64) {
            let q = quantName(p.name)
            let shared = zip((model.name as NSString).lastPathComponent.lowercased(), (p.name as NSString).lastPathComponent.lowercased()).prefix { $0 == $1 }.count
            return (dir(p) == dir(model) ? 0 : dir(p).isEmpty ? 1 : 2, q == quant && !q.isEmpty ? 0 : 1 + (order.firstIndex(of: q) ?? order.count), -shared, p.size)
        }
        return all.min { rank($0) < rank($1) }
    }

    /// "Q4_K_M", "IQ4_XS", "UD-Q4_K_XL", "PTQ1_0", "F16"… taken from the last such token in the file name; "" if none.
    static func quantName(_ filename: String) -> String {
        var base = (filename as NSString).lastPathComponent
        if base.lowercased().hasSuffix(".gguf") { base.removeLast(5) }
        let pattern = "(?<![A-Za-z0-9])((?:UD-)?(?:[A-Z]{0,2}Q\\d+(?:_[A-Z0-9]+)*|BF16|F16|F32|FP16|FP32))(?![A-Za-z0-9_])"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.matches(in: base, range: NSRange(base.startIndex..., in: base)).last,
              let r = Range(m.range(at: 1), in: base) else { return "" }
        return base[r].uppercased()
    }

    /// Approximate bits per weight, for ordering by quality; nil when the name says nothing.
    static func bitsPerWeight(_ quant: String) -> Double? {
        var q = quant.uppercased()
        if q.hasPrefix("UD-") { q.removeFirst(3) }
        let known: [String: Double] = [
            "F32": 32, "FP32": 32, "F16": 16, "FP16": 16, "BF16": 16, "Q8_0": 8.5, "Q6_K": 6.56,
            "Q5_K_M": 5.69, "Q5_K_S": 5.54, "Q5_0": 5.54, "Q5_1": 6.0, "Q4_K_M": 4.85, "Q4_K_S": 4.58, "Q4_0": 4.55, "Q4_1": 5.0,
            "Q3_K_L": 4.27, "Q3_K_M": 3.91, "Q3_K_S": 3.5, "Q2_K": 3.35, "Q2_K_S": 3.1,
            "IQ4_NL": 4.5, "IQ4_XS": 4.25, "IQ3_M": 3.66, "IQ3_S": 3.44, "IQ3_XS": 3.3, "IQ3_XXS": 3.06,
            "IQ2_M": 2.7, "IQ2_S": 2.5, "IQ2_XS": 2.31, "IQ2_XXS": 2.06, "IQ1_M": 1.75, "IQ1_S": 1.56,
            "TQ1_0": 1.69, "TQ2_0": 2.06,
            // Bonsai's own formats, from file size over parameter count
            "PTQ1_0": 1.78, "PQ2_0": 2.16, "Q2_0": 2.28,
        ]
        if let v = known[q] { return v }
        // unknown variant of a known family: the digit after Q is the nominal width, K-quants carry about half a bit more
        guard let r = q.range(of: "Q\\d+", options: .regularExpression), let n = Double(q[r].dropFirst()) else { return nil }
        return n + (q.contains("_XL") ? 0.9 : q.contains("_L") ? 0.7 : 0.5)
    }
}
