import Foundation

enum Role: String, Codable { case user, assistant, tool }

enum ThinkMode: String, Codable, CaseIterable, Identifiable {
    case off, low, medium, high
    var id: String { rawValue }
    var label: String {
        switch self { case .off: return "Off"; case .low: return "Quick"; case .medium: return "Balanced"; case .high: return "Deep" }
    }
}

struct ToolCall: Codable, Equatable {
    var name: String
    var arguments: [String: String]
}

struct Attachment: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case image, document }
    var id = UUID()
    var kind: Kind
    var name: String
    /// Extracted text for documents; nil for images (image bytes live on disk under `id`).
    var text: String?
}

/// Garth's own sampling defaults, tuned for Bonsai; a model's recommendation or the user's choice replaces them.
struct SamplingParams: Codable, Equatable {
    var temperature: Float = 0.7
    var topP: Float = 0.8
    var topK: Int32 = 20
    var repeatPenalty: Float = 1.05
    var maxTokens = 2048
}

/// Why a reply ended.
enum StopReason: String, Codable {
    case eos, length, cancelled, context
    case tool       // a tool call was completed
    case stop       // a stop string was reached
    /// Saved chats must stay readable even if they hold a reason this version does not know.
    init(from decoder: Decoder) throws { self = StopReason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .eos }
}

struct GenStats: Codable, Equatable {
    var promptTokens = 0
    var newPromptTokens = 0
    var promptSeconds = 0.0
    var tokens = 0
    var seconds = 0.0
    var contextUsed = 0
    var contextSize = 0
    var stop = StopReason.eos
    var tokensPerSecond: Double { seconds > 0 ? Double(tokens) / seconds : 0 }
}

struct Message: Codable, Identifiable, Equatable {
    var id = UUID()
    var role: Role
    var content = ""
    var reasoning = ""
    var toolCalls: [ToolCall] = []
    var toolName: String?            // role == .tool
    var attachments: [Attachment] = []
    var imageIDs: [UUID] = []        // images produced by tools (shown inline)
    var genID: UUID?                 // links an assistant turn to what is already in the model's memory
    var stats: GenStats?
    var date = Date()
    var failed = false

    /// Every image file this message refers to: attached pictures and ones a tool produced.
    var imageRefs: [UUID] { attachments.filter { $0.kind == .image }.map(\.id) + imageIDs }
}

struct ToolParam: Codable {
    var name: String
    var type: String = "string"
    var description: String
    var required = true
}

struct ToolSpec: Codable {
    var name: String
    var description: String
    var params: [ToolParam]

    var json: String {
        var props: [String: Any] = [:]
        for p in params { props[p.name] = ["type": p.type, "description": p.description] }
        let obj: [String: Any] = ["type": "function", "function": [
            "name": name, "description": description,
            "parameters": ["type": "object", "properties": props, "required": params.filter(\.required).map(\.name)],
        ] as [String: Any]]
        let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        return d.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

/// A piece of prompt text, optionally carrying images that replace media markers in `text`.
struct Segment {
    var text: String
    var images: [Data] = []
    var genID: UUID?        // set for assistant turns
    var isSystem = false    // eligible for the on-disk prefix cache

    var key: String {
        var h = Hasher64()
        h.add(text); for i in images { h.add(i) }
        return String(h.value, radix: 16)
    }
}

/// Small stable FNV-1a hash (Swift's Hasher is seeded per process).
struct Hasher64 {
    var value: UInt64 = 0xcbf29ce484222325
    mutating func add(_ s: String) { for b in s.utf8 { value = (value ^ UInt64(b)) &* 0x100000001b3 } }
    mutating func add(_ d: Data) { for b in d { value = (value ^ UInt64(b)) &* 0x100000001b3 } }
}
