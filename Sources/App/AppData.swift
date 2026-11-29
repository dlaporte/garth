import Foundation
import SwiftUI

/// Personas were removed in favour of one set of instructions (2026-11-28). This remains only to carry an older
/// install's chosen persona over as those instructions.
struct LegacyPersona: Codable {
    var id = UUID()
    var prompt: String
    static let garth = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    /// The built-in ones an older install could have chosen as its default.
    static let builtIn: [UUID: String] = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000002")!: "You are an expert software engineer. Give correct, idiomatic code in fenced blocks with the language named, then a brief explanation. Point out edge cases.",
        UUID(uuidString: "00000000-0000-0000-0000-000000000003")!: "You are a skilled editor and writing partner. Improve clarity, rhythm and tone while keeping the author's voice. Explain notable changes briefly.",
        UUID(uuidString: "00000000-0000-0000-0000-000000000004")!: "You are a patient tutor. Explain step by step with simple examples, check understanding with a short question, and adapt to the learner's level.",
        UUID(uuidString: "00000000-0000-0000-0000-000000000005")!: "You are a translator. Translate the user's text into the language they ask for (default: English), preserving meaning and tone. Add a short note only when a phrase is ambiguous.",
        UUID(uuidString: "00000000-0000-0000-0000-000000000006")!: "Answer in as few words as possible. No preamble, no caveats unless essential.",
    ]
}

struct AppSettings: Codable, Equatable {
    var maxTokens = 2048            // longest reply; temperature and context window belong to each model (ModelRef)
    var think: ThinkMode = .off
    var tools = ToolToggles()
    var toolsEnabled = true
    var autoSpeak = false
    var speechRate: Float = 0.5
    var voiceID: String?
    var haptics = true
    var autoCompact = true          // when a chat nearly fills the context window, summarise the older messages before they leave it
    /// What Garth is told about how to behave, in every chat. Nil is the standard text below.
    var instructions: String?
    static let defaultInstructions = "You are Garth, a thoughtful assistant that runs entirely on this iPhone. Be accurate, warm and concise. Use Markdown when it helps."
    var defaultPersona: UUID?       // from before personas were removed; read once to carry the choice over
    var profilesURL: String?        // optional list of per-model fixes (see ModelProfile)

    init() {}

    /// Tolerant of files from other versions: a missing key keeps its default instead of discarding every setting.
    /// Older files held the reply length inside a global `sampling` block, with a temperature that is now per model.
    init(from decoder: Decoder) throws {
        enum Old: String, CodingKey { case sampling }
        struct OldSampling: Decodable { var maxTokens: Int? }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try? decoder.container(keyedBy: Old.self).decode(OldSampling.self, forKey: .sampling)
        maxTokens = (try? c.decode(Int.self, forKey: .maxTokens)) ?? old?.maxTokens ?? maxTokens
        think = (try? c.decode(ThinkMode.self, forKey: .think)) ?? think
        tools = (try? c.decode(ToolToggles.self, forKey: .tools)) ?? tools
        toolsEnabled = (try? c.decode(Bool.self, forKey: .toolsEnabled)) ?? toolsEnabled
        autoSpeak = (try? c.decode(Bool.self, forKey: .autoSpeak)) ?? autoSpeak
        speechRate = (try? c.decode(Float.self, forKey: .speechRate)) ?? speechRate
        voiceID = try? c.decode(String.self, forKey: .voiceID)
        haptics = (try? c.decode(Bool.self, forKey: .haptics)) ?? haptics
        autoCompact = (try? c.decode(Bool.self, forKey: .autoCompact)) ?? autoCompact
        defaultPersona = try? c.decode(UUID.self, forKey: .defaultPersona)
        instructions = try? c.decode(String.self, forKey: .instructions)
        profilesURL = try? c.decode(String.self, forKey: .profilesURL)
    }
}

struct ConversationMeta: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var title = "New chat"
    var updated = Date()
    var personaID: UUID?            // from before personas were removed; unused
    var pinned = false
    var preview = ""
    var modelName: String?          // the model that last answered in this chat
    var modelID: String?
    var titleIsDraft: Bool?         // still the first message's opening words; the titling model may replace it
}

struct Conversation: Codable {
    var meta: ConversationMeta
    var messages: [Message] = []
    var windowStart: Int?           // first message the model still sees; earlier ones left the context window
    var summary: String?            // what those earlier messages said, written by the model before they left
}

extension Conversation {
    var markdown: String {
        var s = "# \(meta.title)\n\n"
        for m in messages {
            switch m.role {
            case .user: s += "**You:** \(m.content)\n\n"
            case .assistant: if !m.content.isEmpty { s += "**Garth:** \(m.content)\n\n" }
            case .tool: break
            }
        }
        return s
    }
}

/// A chat as Markdown for the share sheet, read from disk only when it is actually shared.
struct ChatExport: Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { (e: ChatExport) in ChatStore.shared.loadConversation(e.id)?.markdown ?? "" }
    }
}

/// Plain JSON files under Application Support. Small, inspectable, and saved after every turn.
final class ChatStore {
    static let shared = ChatStore()
    let root: URL
    let chatsDir: URL
    let imagesDir: URL
    let cacheDir: URL
    private let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("Garth")
        // the app was first called Qwensai: carry its chats and settings over
        let legacy = support.appendingPathComponent("Qwensai")
        if fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: root.path) { try? fm.moveItem(at: legacy, to: root) }
        chatsDir = root.appendingPathComponent("chats")
        imagesDir = root.appendingPathComponent("images")
        cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("prefix-cache")
        for d in [chatsDir, imagesDir, cacheDir] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let d = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? dec.decode(T.self, from: d)
    }

    func save<T: Encodable>(_ value: T, as name: String) {
        if let d = try? enc.encode(value) { try? d.write(to: root.appendingPathComponent(name), options: .atomic) }
    }

    func loadConversation(_ id: UUID) -> Conversation? { load("chats/\(id.uuidString).json", as: Conversation.self) }

    /// A chat file that exists but cannot be read is set aside, so saving the chat again does not destroy it.
    /// Returns true if that happened.
    func setAsideIfUnreadable(_ id: UUID) -> Bool {
        let url = chatsDir.appendingPathComponent("\(id.uuidString).json")
        guard FileManager.default.fileExists(atPath: url.path), loadConversation(id) == nil else { return false }
        let kept = chatsDir.appendingPathComponent("\(id.uuidString).unreadable.json")
        try? FileManager.default.removeItem(at: kept)
        try? FileManager.default.moveItem(at: url, to: kept)
        engineLog("chat \(id) could not be read; kept as \(kept.lastPathComponent)")
        return true
    }
    func saveConversation(_ c: Conversation) { save(c, as: "chats/\(c.meta.id.uuidString).json") }

    func deleteConversation(_ id: UUID) {
        if let c = loadConversation(id) { deleteImages(of: c.messages) }
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(id.uuidString).json"))
    }

    func imageURL(_ id: UUID) -> URL { imagesDir.appendingPathComponent("\(id.uuidString).jpg") }
    func saveImage(_ data: Data, id: UUID) { try? data.write(to: imageURL(id), options: .atomic) }
    func imageData(_ id: UUID) -> Data? { try? Data(contentsOf: imageURL(id)) }
    func deleteImage(_ id: UUID) { try? FileManager.default.removeItem(at: imageURL(id)) }
    func deleteImages(of messages: [Message]) { for id in messages.flatMap(\.imageRefs) { deleteImage(id) } }

    /// Removes image files that no saved chat refers to: left by temporary chats, attachments that were never
    /// sent, or a crash. Files from the last day are kept, since a chat on screen may not have been saved yet.
    func sweepImages() {
        DispatchQueue.global(qos: .utility).async { [chatsDir, imagesDir] in
            let fm = FileManager.default, dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            var used = Set<String>()
            for f in (try? fm.contentsOfDirectory(at: chatsDir, includingPropertiesForKeys: nil)) ?? [] {
                // an unreadable chat means we cannot know what it uses: delete nothing
                guard let d = try? Data(contentsOf: f), let c = try? dec.decode(Conversation.self, from: d) else { return }
                for id in c.messages.flatMap(\.imageRefs) { used.insert(id.uuidString) }
            }
            let cutoff = Date().addingTimeInterval(-86400)
            var removed = 0
            for f in (try? fm.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where !used.contains(f.deletingPathExtension().lastPathComponent) {
                let changed = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                if changed < cutoff { try? fm.removeItem(at: f); removed += 1 }
            }
            if removed > 0 { engineLog("images: removed \(removed) that no chat uses") }
        }
    }

    /// Keeps the newest few system-prompt caches (each is ~170 MB).
    func pruneCache(keep: Int = 3) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for f in sorted.dropFirst(keep) { try? fm.removeItem(at: f) }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    let store = ChatStore.shared
    let library = ModelLibrary.shared

    @Published var settings: AppSettings { didSet { if settings != oldValue { store.save(settings, as: "settings.json") } } }
    @Published var memories: [String] { didSet { store.save(memories, as: "memories.json") } }
    @Published var chats: [ConversationMeta] { didSet { saveIndex() } }
    /// Chats that are never written to disk.
    private var temporary: Set<UUID> = []
    private func saveIndex() { store.save(chats.filter { !temporary.contains($0.id) }, as: "index.json") }
    /// A request from a Shortcut, quick action or URL waiting to be picked up by the UI.
    @Published var pendingAsk: String?         // a question to send in a new chat (Siri, Shortcuts)
    @Published var pendingDraft: String?       // a question to put in a new chat's message box (a link: the user decides whether to send)
    @Published var pendingVoice = false

    private var sessions: [UUID: ChatSession] = [:]

    init() {
        var loaded = store.load("settings.json", as: AppSettings.self) ?? AppSettings()
        // an older install's chosen persona becomes the instructions, once
        if let old = loaded.defaultPersona {
            if loaded.instructions == nil, old != LegacyPersona.garth {
                loaded.instructions = LegacyPersona.builtIn[old] ?? store.load("personas.json", as: [LegacyPersona].self)?.first { $0.id == old }?.prompt
            }
            loaded.defaultPersona = nil
            store.save(loaded, as: "settings.json")
        }
        settings = loaded
        memories = store.load("memories.json", as: [String].self) ?? []
        chats = store.load("index.json", as: [ConversationMeta].self) ?? []
        library.isReplying = { [unowned self] in anyGenerating }
        EngineService.shared.refreshFiles()
        Downloader.shared.resume()
        if let u = settings.profilesURL, !u.isEmpty { Task { await library.loadRemoteProfiles(from: u) } }
        let env = ProcessInfo.processInfo.environment
        if let repo = env["GARTH_DOWNLOAD"] {                    // test hook: fetch a repository's best-fit file
            Task {
                guard let r = try? await HFClient.repo(repo) else { engineLog("download: could not resolve \(repo)"); return }
                // GARTH_DOWNLOAD_FILE names one file of the repository instead of the best-fit one
                let named = env["GARTH_DOWNLOAD_FILE"].flatMap { want in HFClient.choices(r).first { ($0.model.name as NSString).lastPathComponent == want } }
                    .map { c in (c, Device.fit(file: c.model.name, bytes: c.model.size, mmproj: c.mmproj?.size ?? 0, trained: r.contextLength, params: r.parameterCount)) }
                guard let pick = env["GARTH_DOWNLOAD_FILE"] == nil ? DiscoverModel.best(r) : named else { engineLog("download: could not resolve \(repo)"); return }
                engineLog("download: \(repo)@\(r.revision ?? "?") -> \(pick.0.model.name) sha256 \(pick.0.model.sha256 ?? "?") \(pick.1.level.rawValue) ctx \(pick.1.context) est \(pick.1.totalBytes >> 20) MB, vision \(pick.0.mmproj?.name ?? "none")")
                library.download(pick.0, repo: r)
            }
        }
        if let gone = env["GARTH_DELETE_MODEL"]?.lowercased(), let m = library.models.first(where: { $0.id.lowercased().contains(gone) }) { library.delete(m) }
        pendingAsk = env["GARTH_ASK"]   // test hook
        if env["GARTH_AWAKE"] != nil { DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true } }   // test hook: long unattended runs
        if env["GARTH_TOOLS"] == "1" { settings.toolsEnabled = true }
        if let t = env["GARTH_THINK"].flatMap(ThinkMode.init(rawValue:)) { settings.think = t }     // test hook: off, low, medium, high
        if let t = env["GARTH_DELETE_CHATS"] {      // test hook: remove chats whose title starts with any of these (| separated)
            let gone = { (c: ConversationMeta) in t.split(separator: "|").contains { c.title.hasPrefix($0) } }
            for c in chats where gone(c) { store.deleteConversation(c.id) }
            chats.removeAll(where: gone)
        }
        if env["GARTH_RESET"] != nil {   // UI tests start clean
            for c in chats { store.deleteConversation(c.id) }
            chats = []; settings = AppSettings(); memories = []
        }
        saveIndex()                 // property observers do not run inside init
        store.sweepImages()
    }

    var sortedChats: [ConversationMeta] {
        chats.sorted { ($0.pinned ? 1 : 0, $0.updated) > ($1.pinned ? 1 : 0, $1.updated) }
    }

    func newChat(temporary isTemporary: Bool = false) -> ConversationMeta {
        let m = ConversationMeta()
        if isTemporary { temporary.insert(m.id) }
        chats.append(m)
        if isTemporary { session(for: m).temporary = true } else { store.saveConversation(Conversation(meta: m)) }
        return m
    }

    var anyGenerating: Bool { sessions.values.contains { $0.generating } }

    func session(for meta: ConversationMeta) -> ChatSession {
        if let s = sessions[meta.id] { return s }
        let unreadable = !temporary.contains(meta.id) && store.setAsideIfUnreadable(meta.id)
        let conv = (temporary.contains(meta.id) ? nil : store.loadConversation(meta.id)) ?? Conversation(meta: meta)
        let s = ChatSession(app: self, conversation: conv)
        if unreadable { s.error = "This chat's saved file could not be read, so it opens empty. The file was kept." }
        sessions[meta.id] = s
        return s
    }

    func update(_ meta: ConversationMeta) {
        if let i = chats.firstIndex(where: { $0.id == meta.id }) { chats[i] = meta } else { chats.append(meta) }
    }

    func rename(_ meta: ConversationMeta, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let s = session(for: meta)
        s.meta.title = t
        s.meta.titleIsDraft = nil
        s.saveQuietly()             // renaming or pinning is not "using" the chat: it keeps its place in the list
    }

    func togglePin(_ meta: ConversationMeta) {
        let s = session(for: meta)
        s.meta.pinned.toggle()
        s.saveQuietly()
    }

    /// Lets go of chats that are not on screen and not replying; each holds its whole message list.
    func dropIdleSessions(except keep: UUID?) {
        sessions = sessions.filter { $0.key == keep || $0.value.generating || $0.value.temporary }
    }

    func delete(_ meta: ConversationMeta) {
        if let s = sessions[meta.id] { s.stop(); store.deleteImages(of: s.messages) }      // also what was never saved
        sessions[meta.id] = nil
        temporary.remove(meta.id)
        chats.removeAll { $0.id == meta.id }
        store.deleteConversation(meta.id)
    }

    /// Clears out chats nobody can get back to: ones with no messages, and temporary ones that were left.
    func deleteEmptyChats(except keep: UUID? = nil) {
        for c in chats where c.id != keep && sessions[c.id]?.generating != true {
            if temporary.contains(c.id) || (c.preview.isEmpty && sessions[c.id]?.messages.isEmpty != false) { delete(c) }
        }
    }

    func stopAll() { for s in sessions.values { s.stop() }; EngineService.shared.cancelWarm() }

    private var titlingNow = false

    /// Titles chats that still carry their first-words title, e.g. ones made before the titling model arrived.
    func titleDrafts() async {
        guard !titlingNow, Titler.shared.ready else { return }
        titlingNow = true; defer { titlingNow = false }
        for m in sortedChats.filter({ $0.titleIsDraft == true && !$0.preview.isEmpty }).prefix(5) {
            await session(for: m).retitle()      // it gives up by itself once a chat is long and still has no usable title
        }
    }

    /// The tools a model is offered: the user's switches, narrowed to what that model can handle.
    func tools(for model: ModelRef?) -> [ToolSpec] {
        guard settings.toolsEnabled, let model, model.supportsTools else { return [] }
        return ToolRegistry.specs(model.toggles(settings.tools))
    }

    /// Loads the model and reads the instructions before the user sends anything. `force` is for an empty chat
    /// that is on screen: it replaces whatever earlier conversation the model still holds.
    func prewarm(force: Bool = false) {
        let tools = self.tools(for: library.active)
        EngineService.shared.prewarm(system: PromptRenderer.systemSegment(system: systemPrompt(), tools: tools, think: settings.think), force: force)
    }

    /// System prompt = the user's instructions + stable context. Date is day-granular so the cached prefix survives the day.
    func systemPrompt() -> String {
        let own = settings.instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var s = own.isEmpty ? AppSettings.defaultInstructions : own
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d, yyyy"
        s += "\n\nToday is \(f.string(from: Date())). The user's time zone is \(TimeZone.current.identifier) and locale is \(Locale.current.identifier)."
        if settings.toolsEnabled && settings.tools.memory && !memories.isEmpty {
            s += "\n\nThings the user asked you to remember:\n" + memories.map { "- \($0)" }.joined(separator: "\n")
        }
        return s
    }
}
