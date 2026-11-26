import Foundation
import SwiftUI
import CryptoKit

/// The models on this iPhone and which one is in use. GGUF files live in Documents (so they can also be
/// copied in through the Files app); the records are kept in models.json.
@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()

    private struct Saved: Codable { var models: [ModelRef] = []; var active: String?; var pending: [String: ModelRef] = [:] }

    @Published private(set) var models: [ModelRef] = []
    @Published private(set) var activeID: String?
    /// Details known before a download finishes (repo, checksum, vision pairing), keyed by file name.
    private var pending: [String: ModelRef] = [:]
    private(set) var profiles: [ModelProfile] = ModelLibrary.builtInProfiles

    var active: ModelRef? { models.first { $0.id == activeID } }
    var installed: [ModelRef] { models }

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
        if let want = ProcessInfo.processInfo.environment["GARTH_MODEL"]?.lowercased(),       // test hook: pick the model by name
           let m = models.first(where: { $0.id.lowercased().contains(want) }) { activeID = m.id; save() }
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
            .filter { $0.pathExtension.lowercased() == "gguf" }
        let names = Set(files.map(\.lastPathComponent))
        let size: (String) -> Int64 = { n in Int64((try? ModelLibrary.url(n).resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let projectors = names.filter { $0.lowercased().contains("mmproj") }
        let downloading = Set(Downloader.shared.progress.keys).union(Downloader.shared.unverified)   // not usable yet

        var out = models.filter { $0.kind != .gguf || ($0.file.map(names.contains) ?? false) }
        // Apple's built-in model needs no download: list it whenever this iPhone offers it
        out.removeAll { $0.kind == .apple && AppleEngine.unavailableReason(.onDevice) != nil }
        if AppleEngine.unavailableReason(.onDevice) == nil, !out.contains(where: { $0.kind == .apple }) {
            out.append(ModelRef(id: "apple", kind: .apple, name: "Apple Intelligence", supportsThinking: false))
        }
        for name in names.sorted() where !projectors.contains(name) && !downloading.contains(name) && !out.contains(where: { $0.file == name }) {
            var m = pending[name] ?? ModelRef(id: name, name: ModelRef.displayName(file: name))
            m.id = name; m.file = name; m.kind = .gguf
            m.quant = m.quant.isEmpty ? HFClient.quantName(name) : m.quant
            m.format = ModelRef.isBonsai25(name) ? .bonsai : .template
            if m.format == .bonsai { m.name = "Bonsai 2.5 27B" }
            if let f = profile(for: m)?.format { m.format = f }
            if let info = try? GGUFHeader.read(local: ModelLibrary.url(name)) {
                m.architecture = info.architecture; m.trainedContext = info.contextLength; m.parameterCount = info.parameterCount ?? m.parameterCount
            }
            pending[name] = nil
            out.append(m)
        }
        for i in out.indices where out[i].kind == .gguf {
            guard let file = out[i].file else { continue }
            out[i].bytes = size(file)
            if out[i].format != .bonsai { out[i].name = ModelRef.displayName(file: file) }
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
            activeID = (out.first { $0.kind == .gguf && $0.format == .bonsai } ?? out.first { $0.onDevice })?.id   // never fall back to a model that leaves the phone
        }
        if out != models { models = out }
        save()
        if notify { EngineService.shared.refreshFiles() }
    }

    func setActive(_ id: String) {
        guard id != activeID, models.contains(where: { $0.id == id }) else { return }
        activeID = id
        save()
        EngineService.shared.modelChanged()
    }

    func update(_ m: ModelRef) {
        guard let i = models.firstIndex(where: { $0.id == m.id }), models[i] != m else { return }
        models[i] = m
        save()
    }

    func add(_ m: ModelRef) {
        if let i = models.firstIndex(where: { $0.id == m.id }) { models[i] = m } else { models.append(m) }
        if activeID == nil, m.onDevice { activeID = m.id }       // an off-phone model is only ever chosen by hand
        save()
        EngineService.shared.refreshFiles()
    }

    func delete(_ m: ModelRef) {
        let wasActive = m.id == activeID
        if wasActive { EngineService.shared.unload() }
        let shared = models.filter { $0.id != m.id }.compactMap(\.mmproj)
        for f in [m.file, m.mmproj].compactMap({ $0 }) where m.kind == .gguf && !shared.contains(f) {
            try? FileManager.default.removeItem(at: ModelLibrary.url(f))
        }
        if m.kind == .server { ServerKeys.set(nil, for: m.id) }
        models.removeAll { $0.id == m.id }
        if wasActive { activeID = nil }
        scan()
    }

    /// A chat server the user runs or rents. Never added or chosen automatically: its chats leave the phone.
    func saveServer(_ existing: ModelRef?, name: String, url: String, model: String, key: String, tools: Bool) {
        var m = existing ?? ModelRef(id: "server:" + UUID().uuidString, kind: .server, name: name, supportsThinking: false)
        m.name = name; m.serverURL = url; m.serverModel = model; m.supportsTools = tools
        ServerKeys.set(key.isEmpty ? nil : key, for: m.id)
        if existing == nil { add(m) } else { update(m) }
    }

    /// Apple's larger model runs in Apple's cloud, so it is only listed when the user asks for it.
    var cloudEnabled: Bool { models.contains { $0.kind == .appleCloud } }
    func setCloud(_ on: Bool) {
        if on, !cloudEnabled { add(ModelRef(id: "apple-cloud", kind: .appleCloud, name: "Apple Private Cloud", supportsThinking: false)) }
        else if !on, let m = models.first(where: { $0.kind == .appleCloud }) { delete(m) }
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

    func profile(for m: ModelRef) -> ModelProfile? { ModelProfile.find(profiles, for: m) }

    /// Sampling settings for a model: the user's, adjusted by the model's profile.
    func sampling(_ base: SamplingParams, for m: ModelRef) -> SamplingParams {
        guard let p = profile(for: m) else { return base }
        var s = base
        if let v = p.temperature { s.temperature = v }
        if let v = p.topP { s.topP = v }
        if let v = p.topK { s.topK = v }
        if let v = p.repeatPenalty { s.repeatPenalty = v }
        return s
    }

    /// Copies a GGUF picked in the Files app into Documents.
    func importFile(_ src: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        guard src.pathExtension.lowercased() == "gguf" else { throw EngineError.loadFailed("that is not a GGUF model file") }
        let dest = ModelLibrary.url(src.lastPathComponent)
        if src.standardizedFileURL != dest.standardizedFileURL {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: src, to: dest)
        }
        scan()
    }

    /// Always offered first in Discover.
    nonisolated static let recommended = ["prism-ml/Ternary-Bonsai-2.5-27B-GGUF"]

    /// Fixes that ship with the app. A remote list can extend these without an update (Settings > Models).
    static let builtInProfiles: [ModelProfile] = [
        ModelProfile(match: "bonsai-2\\.5", format: .bonsai, note: "Hand-tuned prompt format and saved system-prompt snapshot."),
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
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}


/// API keys for the user's servers, kept in the keychain rather than in models.json.
enum ServerKeys {
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "garth.server", kSecAttrAccount as String: id]
    }
    static func get(_ id: String) -> String? {
        var q = query(id); q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ key: String?, for id: String) {
        SecItemDelete(query(id) as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var q = query(id); q[kSecValueData as String] = Data(key.utf8); q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
