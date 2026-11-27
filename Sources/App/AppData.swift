import Foundation
import SwiftUI

struct Persona: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var symbol: String
    var prompt: String
    var builtIn = false

    static let defaults: [Persona] = [
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Garth", symbol: "leaf.fill",
                prompt: "You are Garth, a thoughtful assistant that runs entirely on this iPhone. Be accurate, warm and concise. Use Markdown when it helps.", builtIn: true),
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "Coder", symbol: "chevron.left.forwardslash.chevron.right",
                prompt: "You are an expert software engineer. Give correct, idiomatic code in fenced blocks with the language named, then a brief explanation. Point out edge cases.", builtIn: true),
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, name: "Writer", symbol: "pencil.line",
                prompt: "You are a skilled editor and writing partner. Improve clarity, rhythm and tone while keeping the author's voice. Explain notable changes briefly.", builtIn: true),
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!, name: "Tutor", symbol: "graduationcap.fill",
                prompt: "You are a patient tutor. Explain step by step with simple examples, check understanding with a short question, and adapt to the learner's level.", builtIn: true),
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!, name: "Translator", symbol: "globe",
                prompt: "You are a translator. Translate the user's text into the language they ask for (default: English), preserving meaning and tone. Add a short note only when a phrase is ambiguous.", builtIn: true),
        Persona(id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!, name: "Brief", symbol: "bolt.fill",
                prompt: "Answer in as few words as possible. No preamble, no caveats unless essential.", builtIn: true),
    ]
}

struct AppSettings: Codable, Equatable {
    var contextSize = 8192
    var sampling = SamplingParams()
    var think: ThinkMode = .off
    var tools = ToolToggles()
    var toolsEnabled = true
    var autoSpeak = false
    var speechRate: Float = 0.5
    var voiceID: String?
    var haptics = true
    var defaultPersona = Persona.defaults[0].id
    var profilesURL: String?        // optional list of per-model fixes (see ModelProfile)
}

struct ConversationMeta: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var title = "New chat"
    var updated = Date()
    var personaID: UUID
    var pinned = false
    var preview = ""
    var modelName: String?          // the model that last answered in this chat
    var modelID: String?
    var titleIsDraft: Bool?         // still the first message's opening words; Apple Intelligence may replace it
}

struct Conversation: Codable {
    var meta: ConversationMeta
    var messages: [Message] = []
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
        let legacy = support.appendingPathComponent("Qwen" + "sai")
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
    func saveConversation(_ c: Conversation) { save(c, as: "chats/\(c.meta.id.uuidString).json") }

    func deleteConversation(_ id: UUID) {
        if let c = loadConversation(id) {
            for m in c.messages {
                for a in m.attachments where a.kind == .image { deleteImage(a.id) }
                for i in m.imageIDs { deleteImage(i) }
            }
        }
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(id.uuidString).json"))
    }

    func imageURL(_ id: UUID) -> URL { imagesDir.appendingPathComponent("\(id.uuidString).jpg") }
    func saveImage(_ data: Data, id: UUID) { try? data.write(to: imageURL(id), options: .atomic) }
    func imageData(_ id: UUID) -> Data? { try? Data(contentsOf: imageURL(id)) }
    func deleteImage(_ id: UUID) { try? FileManager.default.removeItem(at: imageURL(id)) }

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
    @Published var personas: [Persona] { didSet { store.save(personas.filter { !$0.builtIn }, as: "personas.json") } }
    @Published var memories: [String] { didSet { store.save(memories, as: "memories.json") } }
    @Published var chats: [ConversationMeta] { didSet { store.save(chats, as: "index.json") } }
    /// A request from a Shortcut, quick action or URL waiting to be picked up by the UI.
    @Published var pendingAsk: String?
    @Published var pendingVoice = false

    private var sessions: [UUID: ChatSession] = [:]

    init() {
        var loaded = store.load("settings.json", as: AppSettings.self) ?? AppSettings()
        loaded.contextSize = min(loaded.contextSize, 16384)   // larger windows made iOS close the app
        settings = loaded
        personas = Persona.defaults + (store.load("personas.json", as: [Persona].self) ?? [])
        memories = store.load("memories.json", as: [String].self) ?? []
        chats = store.load("index.json", as: [ConversationMeta].self) ?? []
        holdLoad = !EngineService.mock && !Titler.shared.ready && chats.contains { $0.titleIsDraft == true }
        EngineService.shared.refreshFiles()
        Downloader.shared.resume()
        if let u = settings.profilesURL, !u.isEmpty { Task { await library.loadRemoteProfiles(from: u) } }
        let env = ProcessInfo.processInfo.environment
        if let repo = env["GARTH_DOWNLOAD"] {                    // test hook: fetch a repository's best-fit file
            Task {
                guard let r = try? await HFClient.repo(repo), let pick = DiscoverModel.best(r) else { engineLog("download: could not resolve \(repo)"); return }
                engineLog("download: \(repo) -> \(pick.0.model.name) \(pick.1.level.rawValue) ctx \(pick.1.context) est \(pick.1.totalBytes >> 20) MB, vision \(pick.0.mmproj?.name ?? "none")")
                library.download(pick.0, repo: r)
            }
        }
        if let gone = env["GARTH_DELETE_MODEL"]?.lowercased(), let m = library.installed.first(where: { $0.id.lowercased().contains(gone) }) { library.delete(m) }
        pendingAsk = ProcessInfo.processInfo.environment["GARTH_ASK"]   // test hook
        if let c = ProcessInfo.processInfo.environment["GARTH_NCTX"].flatMap({ Int($0) }) { settings.contextSize = c }   // test hook
        if ProcessInfo.processInfo.environment["GARTH_TOOLS"] == "1" { settings.toolsEnabled = true }
        if let t = ProcessInfo.processInfo.environment["GARTH_DELETE_CHATS"] {      // test hook: remove chats whose title starts with any of these (| separated)
            let gone = { (c: ConversationMeta) in t.split(separator: "|").contains { c.title.hasPrefix($0) } }
            for c in chats where gone(c) { store.deleteConversation(c.id) }
            chats.removeAll(where: gone)
        }
        if ProcessInfo.processInfo.environment["GARTH_RESET"] != nil {   // UI tests start clean
            for c in chats { store.deleteConversation(c.id) }
            chats = []; settings = AppSettings(); memories = []; personas = Persona.defaults
        }
    }

    func persona(_ id: UUID) -> Persona { personas.first { $0.id == id } ?? Persona.defaults[0] }

    var sortedChats: [ConversationMeta] {
        chats.sorted { ($0.pinned ? 1 : 0, $0.updated) > ($1.pinned ? 1 : 0, $1.updated) }
    }

    func newChat(persona: UUID? = nil) -> ConversationMeta {
        let m = ConversationMeta(personaID: persona ?? settings.defaultPersona)
        chats.append(m)
        store.saveConversation(Conversation(meta: m))
        return m
    }

    var anyGenerating: Bool { sessions.values.contains { $0.generating } }

    func session(for meta: ConversationMeta) -> ChatSession {
        if let s = sessions[meta.id] { return s }
        let conv = store.loadConversation(meta.id) ?? Conversation(meta: meta)
        let s = ChatSession(app: self, conversation: conv)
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
        s.save()
    }

    func delete(_ meta: ConversationMeta) {
        sessions[meta.id]?.stop()
        sessions[meta.id] = nil
        chats.removeAll { $0.id == meta.id }
        store.deleteConversation(meta.id)
    }

    func deleteEmptyChats(except keep: UUID? = nil) {
        for c in chats where c.preview.isEmpty && c.id != keep && sessions[c.id]?.messages.isEmpty != false { delete(c) }
    }

    func stopAll() { for s in sessions.values { s.stop() }; EngineService.shared.cancel() }

    private var holdLoad = false        // drafts are waiting for a title; set at launch, cleared by titleDrafts
    private var titlingNow = false
    private var heldPrewarm: (UUID?, Bool)?

    /// Titles chats that still carry their first-words title. Without the titling model this falls to
    /// Apple's, which cannot run while a large model holds the phone's memory: then it only runs while
    /// nothing is loaded, and loading waits until it is done.
    func titleDrafts() async {
        guard !titlingNow else { return }
        let engine = EngineService.shared, own = Titler.shared.ready
        if !EngineService.mock, own || (engine.loadedModelID == nil && engine.state != .loading) {
            let drafts = sortedChats.filter { $0.titleIsDraft == true && !$0.preview.isEmpty }.prefix(5)
            if !drafts.isEmpty {
                titlingNow = true; holdLoad = !own
                for m in drafts {
                    let s = session(for: m)
                    // nothing better will come for this one: keep its first words rather than retry at every launch
                    if await !s.retitle(), !s.generating, s.messages.contains(where: { $0.role == .assistant && !$0.content.isEmpty }) {
                        s.meta.titleIsDraft = nil; s.saveQuietly()
                    }
                }
                titlingNow = false
            }
        }
        holdLoad = false
        if let h = heldPrewarm { heldPrewarm = nil; prewarm(persona: h.0, force: h.1) }
    }

    /// Loads the model and reads the instructions before the user sends anything. `force` is for an empty chat
    /// that is on screen: it replaces whatever earlier conversation the model still holds.
    func prewarm(persona id: UUID? = nil, force: Bool = false) {
        if holdLoad { heldPrewarm = (id, force || (heldPrewarm?.1 ?? false)); return }
        let p = persona(id ?? settings.defaultPersona)
        let tools = settings.toolsEnabled ? ToolRegistry.specs(settings.tools) : []
        EngineService.shared.prewarm(context: settings.contextSize,
                                     system: PromptRenderer.systemSegment(system: systemPrompt(for: p), tools: tools, think: settings.think), force: force)
    }

    /// System prompt = persona + stable context. Date is day-granular so the cached prefix survives the day.
    func systemPrompt(for persona: Persona) -> String {
        var s = persona.prompt
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d, yyyy"
        s += "\n\nToday is \(f.string(from: Date())). The user's time zone is \(TimeZone.current.identifier) and locale is \(Locale.current.identifier)."
        if settings.toolsEnabled && settings.tools.memory && !memories.isEmpty {
            s += "\n\nThings the user asked you to remember:\n" + memories.map { "- \($0)" }.joined(separator: "\n")
        }
        return s
    }
}
