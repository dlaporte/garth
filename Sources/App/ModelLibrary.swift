import Foundation
import SwiftUI
import CryptoKit

/// The models on this iPhone and which one is in use. GGUF files live in Documents (so they can also be
/// copied in through the Files app); the records are kept in models.json.
@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()

    private struct Saved: Codable {
        var models: [ModelRef] = []; var active: String?; var pending: [String: ModelRef] = [:]
        init() {}
        init(models: [ModelRef], active: String?, pending: [String: ModelRef]) { self.models = models; self.active = active; self.pending = pending }
        /// Entries of a kind this version no longer has (the removed off-phone models) are dropped rather than failing the whole file.
        init(from decoder: Decoder) throws {
            struct Entry: Decodable { let value: ModelRef?; init(from d: Decoder) { value = try? ModelRef(from: d) } }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            models = ((try? c.decode([Entry].self, forKey: .models)) ?? []).compactMap(\.value)
            active = try? c.decodeIfPresent(String.self, forKey: .active)
            pending = (try? c.decodeIfPresent([String: ModelRef].self, forKey: .pending)) ?? [:]
        }
    }

    @Published private(set) var models: [ModelRef] = []
    @Published private(set) var activeID: String?
    /// Details known before a download finishes (repo, checksum, vision pairing), keyed by file name.
    private var pending: [String: ModelRef] = [:]
    private(set) var profiles: [ModelProfile] = ModelLibrary.builtInProfiles

    var active: ModelRef? { models.first { $0.id == activeID } }

    init() {
        if EngineService.mock {
            models = [ModelRef(id: "bonsai", name: "Bonsai 2.5 27B", file: "bonsai.gguf", mmproj: "mmproj.gguf", bytes: 5_993_834_848, quant: "PTQ1_0", format: .bonsai),
                      ModelRef(id: "gemma", name: "Gemma 3 1B", file: "gemma.gguf", bytes: 806_058_240, quant: "Q4_K_M", supportsTools: false, supportsThinking: false)]
            activeID = "bonsai"
            return
        }
        let s = ChatStore.shared.load("models.json", as: Saved.self) ?? Saved()
        models = s.models; activeID = s.active; pending = s.pending
        scan(notify: false)       // EngineService reads this library, so it must not be touched while we are still being created
        reapLoadMarker()
        reapLiveMarker()
        if let want = ProcessInfo.processInfo.environment["GARTH_MODEL"]?.lowercased(),       // test hook: pick the model by name
           let m = models.first(where: { $0.id.lowercased().contains(want) }) { activeID = m.id; save() }
    }

    // MARK: what cannot be used

    /// Why a model cannot be loaded at all, in words for the user; nil when nothing is known against it.
    func blocked(_ m: ModelRef) -> String? {
        guard m.kind == .gguf else { return nil }
        if !ModelCatalog.canRun(architecture: m.architecture) {
            return "this version of Garth cannot run its design (\(m.architecture ?? "unknown")). An update may add it"
        }
        if m.loadKilled == true {
            return "iOS closed Garth the last time it was loading, most likely because it needs more memory than this iPhone can give. Choose it again in Models to try once more, or use a smaller model"
        }
        return nil
    }

    /// A model whose load is under way is named here. If the app is killed before the load ends (iOS does that when
    /// memory runs out, and no code runs), the name is still there at the next launch. Without this the app would
    /// load the same model on every launch and be closed every time.
    private nonisolated static let loadMarker = "load.inFlight"
    /// Test runs end the app at any moment, which is not a failed load.
    private nonisolated static let markLoads = ProcessInfo.processInfo.environment["GARTH_ASK"] == nil || ProcessInfo.processInfo.environment["GARTH_LOADGUARD"] != nil
    nonisolated static func loadStarted(_ id: String) { if markLoads { UserDefaults.standard.set(id, forKey: loadMarker) } }
    /// Also called when the app leaves the screen: iOS may then end it for reasons that have nothing to do with this model.
    nonisolated static func loadEnded() { UserDefaults.standard.removeObject(forKey: loadMarker) }

    /// While Garth is on screen with a model loaded at a window above the recommended one, that model is named here.
    /// Leaving the screen clears it. If it is still there at launch, the app was closed while in use, which is what
    /// iOS does when memory runs out, and the user is offered the recommended window.
    private nonisolated static let liveMarker = "session.live"
    /// Test launches and installs end the app at any moment, which is not iOS closing it.
    private nonisolated static let hooked = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("GARTH_") }
    nonisolated static func sessionLive(_ id: String?) {
        if let id, !hooked { UserDefaults.standard.set(id, forKey: liveMarker) } else { UserDefaults.standard.removeObject(forKey: liveMarker) }
    }
    /// The model that was in use, with a large window, when the app was last closed without warning.
    @Published var closedWith: String?

    private func reapLiveMarker() {
        let staged = ProcessInfo.processInfo.environment["GARTH_CLOSED"]?.lowercased()        // test hook: as if the app had been closed while using this model
        let id = staged.flatMap { s in models.first { $0.id.lowercased().contains(s) }?.id } ?? (ModelLibrary.hooked ? nil : UserDefaults.standard.string(forKey: ModelLibrary.liveMarker))
        UserDefaults.standard.removeObject(forKey: ModelLibrary.liveMarker)
        if let id, models.contains(where: { $0.id == id }) { closedWith = id; engineLog("closed while using \(id) at a large window") }
    }

    /// Asks Hugging Face, at most once a day per model, whether the file a model came from has been replaced there.
    /// Publishers do replace files under the same name; the installed copy is untouched, but the user should know that
    /// what is offered for download now is not what they have (and not what was tested).
    func checkUpstream() async {
        let staged = ProcessInfo.processInfo.environment["GARTH_STALE"]?.lowercased()      // test hook: as if this model's file had been replaced
        for m in models where m.kind == .gguf {
            guard let repo = m.repo, let sha = m.sha256, let file = m.file else { continue }
            if let staged { if m.id.lowercased().contains(staged) { var c = m; c.upstreamChanged = true; update(c) }; continue }
            // once a day, except that a model already flagged is checked again each time, so a flag never outlives its cause
            if m.upstreamChanged != true, let t = m.upstreamChecked, Date().timeIntervalSince(t) < 86_400 { continue }
            guard let r = try? await HFClient.repo(repo),
                  let now = r.files.first(where: { ($0.name as NSString).lastPathComponent == file })?.sha256 else { continue }
            guard var c = models.first(where: { $0.id == m.id }) else { continue }
            c.upstreamChanged = now.lowercased() != sha.lowercased(); c.upstreamChecked = Date()
            if c.upstreamChanged == true { engineLog("model \(m.id): the publisher has replaced its file") }
            update(c)
        }
    }

    /// Bytes used by the models and their vision files, and by saved copies of the instructions (which make a new chat start fast).
    var storage: (models: Int64, cache: Int64) {
        let fm = FileManager.default
        let size = { (dir: URL, keep: (URL) -> Bool) -> Int64 in
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter(keep)
                .reduce(Int64(0)) { $0 + Int64((try? $1.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        // the listed models as listed (so the total matches the rows above), plus the small titling model, which is not listed
        let listed = models.filter { $0.kind == .gguf }.reduce(Int64(0)) { $0 + $1.bytes + $1.mmprojBytes }
        return (listed + size(ChatStore.documents) { $0.lastPathComponent == Titler.file }, size(ChatStore.shared.cacheDir) { _ in true })
    }

    private func reapLoadMarker() {
        let staged = ProcessInfo.processInfo.environment["GARTH_LOADKILLED"]       // test hook: as if this model's load had been cut short
        guard let id = staged ?? UserDefaults.standard.string(forKey: ModelLibrary.loadMarker) else { return }
        ModelLibrary.loadEnded()
        guard staged != nil || ModelLibrary.markLoads, let i = models.firstIndex(where: { $0.id == id }) else { return }
        models[i].loadKilled = true
        models[i].context = nil            // back to the recommended window: a larger one may be why iOS closed the app
        engineLog("model \(id) was loading when the app was last closed: held back")
        save()
    }

    private func save() {
        guard !EngineService.mock else { return }
        ChatStore.shared.save(Saved(models: models, active: activeID, pending: pending), as: "models.json")
    }

    static func url(_ file: String) -> URL { ChatStore.documents.appendingPathComponent(file) }
    func url(for m: ModelRef) -> URL? { m.file.map(ModelLibrary.url) }
    func mmprojURL(for m: ModelRef) -> URL? { m.mmproj.map(ModelLibrary.url).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }

    /// Vision files are stored under the model's own name: repos often call theirs just "mmproj-F16.gguf".
    nonisolated static func projectorName(for modelFile: String) -> String { (modelFile as NSString).deletingPathExtension + ".mmproj.gguf" }

    /// Brings the records in line with the files actually present.
    func scan(notify: Bool = true) {
        guard !EngineService.mock else { return }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: ChatStore.documents, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "gguf" && $0.lastPathComponent != Titler.file }   // the titling model is not a chat model
        let names = Set(files.map(\.lastPathComponent))
        let size: (String) -> Int64 = { n in Int64((try? ModelLibrary.url(n).resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let projectors = names.filter { $0.lowercased().contains("mmproj") }
        let downloading = Set(Downloader.shared.progress.keys).union(Downloader.shared.unverified)   // not usable yet

        var out = models.filter { $0.kind != .gguf || ($0.file.map(names.contains) ?? false) }
        // Apple's built-in model needs no download: list it whenever this iPhone offers it
        out.removeAll { $0.kind == .apple && AppleEngine.unavailableReason() != nil }
        if AppleEngine.unavailableReason() == nil, !out.contains(where: { $0.kind == .apple }) {
            out.append(ModelRef(id: "apple", kind: .apple, name: "Apple Intelligence", supportsThinking: false))
        }
        for name in names.sorted() where !projectors.contains(name) && !downloading.contains(name) && !out.contains(where: { $0.file == name }) {
            var m = pending[name] ?? ModelRef(id: name, name: ModelRef.displayName(file: name))
            m.id = name; m.file = name; m.kind = .gguf
            m.quant = m.quant.isEmpty ? HFClient.quantName(name) : m.quant
            m.format = profile(for: m)?.format ?? .template        // the built-in profile is what marks Bonsai
            if m.isBonsai { m.name = "Bonsai 2.5 27B" }
            if let info = try? GGUFHeader.read(local: ModelLibrary.url(name)) {
                m.architecture = info.architecture; m.trainedContext = info.contextLength; m.parameterCount = info.parameterCount ?? m.parameterCount
            }
            pending[name] = nil
            out.append(m)
        }
        for i in out.indices where out[i].kind == .gguf {
            guard let file = out[i].file else { continue }
            out[i].bytes = size(file)
            if !out[i].isBonsai { out[i].name = ModelRef.displayName(file: file) }
            if profile(for: out[i])?.tools == false { out[i].supportsTools = false }     // known before the first load, so the list does not promise tools
            if let p = out[i].mmproj, !names.contains(p), !downloading.contains(p) { out[i].mmproj = nil }
            if out[i].mmproj == nil {
                // a file copied in by hand: pair it with a projector that shares most of the model's name
                let own = ModelLibrary.projectorName(for: file)
                let base = (file as NSString).deletingPathExtension.lowercased()
                let best = projectors.subtracting(downloading).map { ($0, $0.lowercased().commonPrefix(with: base).count) }.max { $0.1 < $1.1 }
                if projectors.contains(own) { out[i].mmproj = own }
                else if let best, best.1 >= max(12, base.count * 3 / 5) { out[i].mmproj = best.0 }
            }
            out[i].mmprojBytes = out[i].mmproj.map { names.contains($0) ? size($0) : 0 } ?? 0
            for f in [out[i].file, out[i].mmproj].compactMap({ $0 }) { ModelFiles.excludeFromBackup(ModelLibrary.url(f)) }
        }
        if activeID == nil || !out.contains(where: { $0.id == activeID }) {
            activeID = (out.first { $0.isBonsai } ?? out.first)?.id
        }
        if out != models { models = out }
        save()
        fetchRecommendations()
        if notify { EngineService.shared.refreshFiles() }
    }

    /// The model used when nothing else decides: Bonsai if it is installed, otherwise the first model.
    var defaultID: String? { (models.first { $0.isBonsai } ?? models.first)?.id }

    /// Reopening a chat brings back the model that last answered in it; the default if that model is gone.
    func restore(id: String?, name: String?) {
        guard id != nil || name != nil else { return }      // a chat with no replies yet keeps the current model
        let m = models.first { $0.id == id } ?? models.first { $0.name == name }    // chats saved before ids were recorded have only the name
        if let target = m?.id ?? defaultID { setActive(target) }
    }

    /// Set by the app: true while any chat is writing a reply. Changing or removing the model then would pull it out from under that reply.
    var isReplying: () -> Bool = { false }

    func setActive(_ id: String) {
        // choosing a model again is how one that iOS closed while loading gets another try
        if let i = models.firstIndex(where: { $0.id == id }), models[i].loadKilled == true, !isReplying() { models[i].loadKilled = nil; save() }
        guard id != activeID, !isReplying(), models.contains(where: { $0.id == id }) else { return }
        activeID = id
        save()
        EngineService.shared.modelChanged()
    }

    func update(_ m: ModelRef) {
        guard let i = models.firstIndex(where: { $0.id == m.id }), models[i] != m else { return }
        models[i] = m
        save()
    }

    func delete(_ m: ModelRef) {
        let wasActive = m.id == activeID
        guard !(wasActive && isReplying()) else { return }
        if wasActive { EngineService.shared.unload() }
        let shared = models.filter { $0.id != m.id }.compactMap(\.mmproj)
        for f in [m.file, m.mmproj].compactMap({ $0 }) where m.kind == .gguf && !shared.contains(f) {
            try? FileManager.default.removeItem(at: ModelLibrary.url(f))
        }
        models.removeAll { $0.id == m.id }
        if wasActive { activeID = nil }
        scan()
    }

    /// Starts downloading one file choice of a repository (and its vision file, when it has one).
    func download(_ c: HFModelChoice, repo: HFRepo) {
        let dl = Downloader.shared
        let file = (c.model.name as NSString).lastPathComponent
        let projector = c.mmproj.map { _ in ModelLibrary.projectorName(for: file) }
        var m = ModelRef(id: file, name: ModelRef.displayName(file: file))
        m.file = file; m.repo = repo.id; m.sha256 = c.model.sha256; m.bytes = c.model.size; m.quant = c.quant
        m.architecture = repo.architecture; m.trainedContext = repo.contextLength; m.parameterCount = repo.parameterCount
        m.mmproj = projector; m.mmprojBytes = c.mmproj?.size ?? 0
        expect(m)
        if let p = c.mmproj, let projector, !FileManager.default.fileExists(atPath: ModelLibrary.url(projector).path) {
            dl.start(name: projector, url: HFClient.downloadURL(repo: repo.id, file: p.name, revision: repo.revision), bytes: p.size, sha256: p.sha256)
        }
        dl.start(name: file, url: HFClient.downloadURL(repo: repo.id, file: c.model.name, revision: repo.revision), bytes: c.model.size + (c.mmproj?.size ?? 0), sha256: c.model.sha256)
    }

    /// Remembers what is known about a file that is about to be downloaded.
    func expect(_ m: ModelRef) { if let f = m.file { pending[f] = m; save() } }
    /// The download did not arrive.
    func forget(_ file: String) { if pending.removeValue(forKey: file) != nil { save() } }

    func profile(for m: ModelRef) -> ModelProfile? { ModelProfile.find(profiles, for: m) }

    /// Sampling for a model, each layer overriding the one before: Garth's defaults, the publisher's
    /// recommendation, the model's profile (a known fix), then what the user set for this model.
    func sampling(for m: ModelRef, maxTokens: Int) -> SamplingParams {
        var s = recommendedSampling(for: m)
        if let own = m.sampling { s = own.applied(to: s) }
        s.maxTokens = maxTokens
        return s
    }

    /// What the model uses when the user has changed nothing.
    func recommendedSampling(for m: ModelRef) -> SamplingParams {
        var s = (m.recommended ?? ModelSampling()).applied(to: SamplingParams())
        if let p = profile(for: m) { s = ModelSampling(temperature: p.temperature, topP: p.topP, topK: p.topK, repeatPenalty: p.repeatPenalty).applied(to: s) }
        return s
    }

    private var lookingUp: Set<String> = []
    /// Raised when the lookup learns a new source, so models that came up empty before are asked again.
    private static let lookupVersion = 2

    /// Asks Hugging Face once per model for its publisher's sampling values. Bonsai keeps Garth's own tuned values.
    func fetchRecommendations() {
        guard !EngineService.mock else { return }
        for m in models where m.kind == .gguf && !m.isBonsai && m.samplingLookup != ModelLibrary.lookupVersion && !lookingUp.contains(m.id) {
            guard let repo = m.repo else { continue }
            lookingUp.insert(m.id)
            Task {
                let answer = await HFClient.recommendedSampling(repo: repo)
                lookingUp.remove(m.id)
                guard var c = models.first(where: { $0.id == m.id }) else { return }
                switch answer {
                case .found(let s, let source): c.recommended = s; c.recommendedSource = source; c.samplingLookup = ModelLibrary.lookupVersion
                    engineLog("recommended sampling for \(m.id) from \(source): \(s)")
                case .none: c.samplingLookup = ModelLibrary.lookupVersion; engineLog("no recommended sampling published for \(m.id)")
                case .failed: return                                    // offline: asked again at the next scan
                }
                update(c)
            }
        }
    }

    /// Copies a GGUF picked in the Files app into Documents. The copy runs off the main thread and lands under a
    /// temporary name first, so a failed copy leaves an existing model of the same name alone.
    func importFile(_ src: URL) async throws {
        let name = src.lastPathComponent
        guard src.pathExtension.lowercased() == "gguf" else { throw EngineError.failed("that is not a GGUF model file") }
        guard name != Titler.file, Downloader.shared.progress[name] == nil else { throw EngineError.failed("a file with that name is already in use") }
        let dest = ModelLibrary.url(name)
        guard src.standardizedFileURL != dest.standardizedFileURL else { scan(); return }
        guard !(isReplying() && models.contains { $0.file == name && $0.id == activeID }) else { throw EngineError.failed("wait for the reply to finish before replacing the model in use") }
        try await Task.detached(priority: .userInitiated) {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default, part = dest.appendingPathExtension("part")
            try? fm.removeItem(at: part)
            do { try fm.copyItem(at: src, to: part) } catch { try? fm.removeItem(at: part); throw error }
            if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: part) } else { try fm.moveItem(at: part, to: dest) }
        }.value
        if models.contains(where: { $0.file == name && $0.id == EngineService.shared.loadedModelID }) { EngineService.shared.unload() }   // the loaded copy is gone
        scan()
    }

    /// Always offered first in Discover.
    /// Bonsai is the model the app was built around; the others make sure every iPhone is offered something that
    /// fits it (Discover ranks by fit and hides what will not run), from 8 GB phones down to 4 GB ones.
    nonisolated static let recommended: [String] = {
        var out = ["prism-ml/Ternary-Bonsai-2.5-27B-GGUF"]
        for v in ModelCatalog.verified where !out.contains(v.repo) { out.append(v.repo) }       // every tested model is a candidate
        return out
    }()

    /// Fixes that ship with the app. A remote list can extend these without an update (Settings > Models).
    static let builtInProfiles: [ModelProfile] = [
        ModelProfile(match: "bonsai-2\\.5", format: .bonsai, note: "Hand-tuned prompt format and saved system-prompt snapshot."),
        ModelProfile(match: "lfm2[- ]2\\.6b", tools: false, note: "Chat only: given tools it looks up the calendar before plain questions (3 of 8 when tested)."),
        ModelProfile(match: "llama[- ]3\\.2", tools: false, note: "Chat only: given tools it calls one for every question, and often writes the call as plain text."),
    ]

    func loadRemoteProfiles(from text: String) async {
        guard let url = URL(string: text), url.scheme == "https",
              let (d, _) = try? await URLSession.shared.data(from: url),
              let extra = try? JSONDecoder().decode([ModelProfile].self, from: d) else { engineLog("profiles: could not load \(text)"); return }
        profiles = extra + ModelLibrary.builtInProfiles
        engineLog("profiles: \(extra.count) loaded")
        for m in models where m.kind == .gguf { if let f = profile(for: m)?.format, f != m.format { var c = m; c.format = f; update(c) } }
    }

    nonisolated static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            // Each chunk is released as soon as it is hashed; without the pool they all stay until the file is done.
            // A read error is not the end of the file: a hash of half the file would condemn a good download.
            let more: Bool? = autoreleasepool {
                do {
                    guard let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }   // end of file
                    hasher.update(data: chunk)
                    return true
                } catch { return nil }
            }
            guard let more else { return nil }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
