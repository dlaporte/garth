import Foundation

/// The few GGUF metadata values the app needs to size and describe a model before (or without) loading it.
struct GGUFInfo: Codable, Equatable {
    var architecture: String?; var name: String?
    var blockCount: Int?; var embeddingLength: Int?; var headCount: Int?; var headCountKV: Int?
    var keyLength: Int?; var valueLength: Int?     // {arch}.attention.key_length / value_length when present
    var contextLength: Int?; var chatTemplate: String?; var fileType: Int?
    var parameterCount: Int64?                      // general.parameter_count if present
    /// {arch}.full_attention_interval: hybrid models (qwen35) keep an attention cache on only one layer in this many;
    /// the rest are recurrent-state layers with no per-token cache.
    var fullAttentionInterval: Int?
}

enum GGUFHeader {
    enum Failure: Error, CustomStringConvertible {
        case notGGUF, truncated, http(Int)
        var description: String {
            switch self {
            case .notGGUF: return "not a GGUF file"
            case .truncated: return "the GGUF header is incomplete"
            case .http(let code): return "the server answered \(code)"
            }
        }
    }

    static func read(local url: URL) throws -> GGUFInfo {
        // mapped, so only the header pages of a multi-GB file are ever touched
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard isGGUF(data) else { throw Failure.notGGUF }
        let (info, complete) = parse(data)
        guard complete else { throw Failure.truncated }
        return info
    }

    /// Reads just enough of a remote file with HTTP Range requests. The tokenizer arrays make the metadata several MB
    /// and the chat template sits after them, so the read grows (512 KB, then doubling) until the wanted keys are in.
    /// Past `maxBytes` it returns what it has, as long as the architecture was readable.
    static func read(remote url: URL, maxBytes: Int = 24 << 20) async throws -> GGUFInfo {
        try await fetch(remote: url, maxBytes: maxBytes).info
    }

    /// The same read, also saying how many bytes it took.
    static func fetch(remote url: URL, maxBytes: Int = 24 << 20) async throws -> (info: GGUFInfo, bytes: Int) {
        var data = Data()
        var target = min(512 << 10, maxBytes)
        while true {
            var req = URLRequest(url: url)
            req.setValue("garth/1", forHTTPHeaderField: "User-Agent")
            req.setValue("bytes=\(data.count)-\(target - 1)", forHTTPHeaderField: "Range")
            let (chunk, status) = try await transport(req)
            guard status == 206 || status == 416 else { throw Failure.http(status) }
            data.append(chunk)
            guard isGGUF(data) else { throw Failure.notGGUF }
            let (info, complete) = parse(data)
            if complete || wanted(info) { return (info, data.count) }
            // a short or empty answer means the file ended
            if chunk.isEmpty || data.count < target || target >= maxBytes {
                guard info.architecture != nil else { throw Failure.truncated }
                return (info, data.count)
            }
            target = min(target * 2, maxBytes)
        }
    }

    /// The network call, replaceable by the Mac test. Returns the body of a 206 and nothing otherwise:
    /// a 200 would be the whole multi-GB file, so the status is checked before any of the body is read.
    static var transport: (URLRequest) async throws -> (Data, Int) = { req in
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 else { bytes.task.cancel(); return (Data(), status) }
        var chunk = [UInt8]()
        chunk.reserveCapacity(Int(response.expectedContentLength > 0 ? response.expectedContentLength : 0))
        for try await b in bytes { chunk.append(b) }
        return (Data(chunk), status)
    }

    /// file_type is written last, after the chat template, so waiting for it keeps the result independent of chunk edges.
    private static func wanted(_ i: GGUFInfo) -> Bool {
        i.architecture != nil && i.blockCount != nil && i.contextLength != nil && i.chatTemplate != nil && i.fileType != nil
    }

    private static func isGGUF(_ data: Data) -> Bool { data.count >= 4 && data.prefix(4).elementsEqual("GGUF".utf8) }

    /// Tolerant of truncated or damaged data: returns whatever was read before the cut, with `complete` false.
    static func parse(_ data: Data) -> (info: GGUFInfo, complete: Bool) {
        var ints: [String: Int64] = [:], strings: [String: String] = [:]
        let complete = data.withUnsafeBytes { raw -> Bool in
            var r = Reader(raw: raw)
            guard raw.count >= 4, raw.prefix(4).elementsEqual("GGUF".utf8) else { return false }
            r.at = 4
            // v1 used 32-bit lengths and is long gone
            guard let version: UInt32 = r.scalar(), version >= 2, version <= 3,
                  let _: UInt64 = r.scalar(), let pairs: UInt64 = r.scalar() else { return false }
            var left = pairs
            while left > 0 {
                guard let key = r.string(), let type: UInt32 = r.scalar() else { return false }
                switch type {
                case 8:
                    guard let s = r.string() else { return false }
                    strings[key] = s
                case 9:
                    guard let elem: UInt32 = r.scalar(), let count: UInt64 = r.scalar() else { return false }
                    if elem == 8 {
                        // strings can only be walked: the token and merge lists, a few hundred thousand entries each
                        var n = count
                        while n > 0 { guard r.skipString() else { return false }; n -= 1 }
                    } else if let size = Reader.size(elem) {
                        if count > 0, count <= 4096, let first = r.int(elem, peek: true) {
                            // per-layer head counts: the widest layer bounds the cache
                            var m = first, at = r.at
                            for _ in 0..<Int(count) { if let v = r.int(elem, at: &at) { m = max(m, v) } }
                            ints[key] = m
                        }
                        let (bytes, overflow) = count.multipliedReportingOverflow(by: UInt64(size))
                        guard !overflow, r.skip(bytes) else { return false }
                    } else { return false }   // nested arrays do not occur in model files
                default:
                    guard let v = r.int(type) else { return false }
                    ints[key] = v
                }
                left -= 1
            }
            return true
        }
        var info = GGUFInfo()
        info.architecture = strings["general.architecture"]
        info.name = strings["general.name"]
        info.chatTemplate = strings["tokenizer.chat_template"]
        info.fileType = ints["general.file_type"].map(Int.init)
        info.parameterCount = ints["general.parameter_count"]
        if let arch = info.architecture {
            func int(_ k: String) -> Int? { ints["\(arch).\(k)"].flatMap { Int(exactly: $0) } }
            info.blockCount = int("block_count"); info.embeddingLength = int("embedding_length")
            info.headCount = int("attention.head_count"); info.headCountKV = int("attention.head_count_kv")
            info.keyLength = int("attention.key_length"); info.valueLength = int("attention.value_length")
            info.contextLength = int("context_length"); info.fullAttentionInterval = int("full_attention_interval")
        }
        return (info, complete)
    }

    /// Bounds-checked little-endian cursor. Every length comes from the file, so nothing is trusted or added unchecked.
    private struct Reader {
        let raw: UnsafeRawBufferPointer
        var at = 0

        static func size(_ type: UInt32) -> Int? {
            switch type {
            case 0, 1, 7: return 1
            case 2, 3: return 2
            case 4, 5, 6: return 4
            case 10, 11, 12: return 8
            default: return nil
            }
        }
        mutating func skip(_ n: UInt64) -> Bool {
            guard n <= UInt64(raw.count - at) else { return false }
            at += Int(n); return true
        }
        mutating func scalar<T: FixedWidthInteger>() -> T? {
            guard raw.count - at >= MemoryLayout<T>.size else { return nil }
            defer { at += MemoryLayout<T>.size }
            return T(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: T.self))
        }
        mutating func skipString() -> Bool {
            guard let n: UInt64 = scalar() else { return false }
            return skip(n)
        }
        mutating func string() -> String? {
            guard let n: UInt64 = scalar(), n <= UInt64(raw.count - at) else { return nil }
            defer { at += Int(n) }
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[at..<at + Int(n)]), as: UTF8.self)
        }
        /// Any scalar as an integer; floats are consumed and rounded, since no wanted key is one.
        mutating func int(_ type: UInt32, peek: Bool = false) -> Int64? {
            var p = at
            guard let v = int(type, at: &p) else { return nil }
            if !peek { at = p }
            return v
        }
        func int(_ type: UInt32, at p: inout Int) -> Int64? {
            guard let size = Reader.size(type), raw.count - p >= size else { return nil }
            defer { p += size }
            func load<T: FixedWidthInteger>(_: T.Type) -> T { T(littleEndian: raw.loadUnaligned(fromByteOffset: p, as: T.self)) }
            switch type {
            case 0, 7: return Int64(load(UInt8.self))
            case 1: return Int64(load(Int8.self))
            case 2: return Int64(load(UInt16.self))
            case 3: return Int64(load(Int16.self))
            case 4: return Int64(load(UInt32.self))
            case 5: return Int64(load(Int32.self))
            case 6: return Int64(exactly: Float(bitPattern: load(UInt32.self)).rounded()) ?? 0
            case 10: return Int64(truncatingIfNeeded: load(UInt64.self))
            case 11: return load(Int64.self)
            default: return Int64(exactly: Double(bitPattern: load(UInt64.self)).rounded()) ?? 0
            }
        }
    }
}
