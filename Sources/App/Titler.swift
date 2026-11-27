import Foundation

/// Names chats with a very small model that stays loaded on the CPU, beside whatever model is chatting.
/// The file is fetched once from Hugging Face and is not offered as a chat model.
/// Nothing else writes titles: without the file, chats keep their first words and Settings says so.
@MainActor
final class Titler {
    static let shared = Titler()
    static let name = "SmolLM2 360M"
    nonisolated static let file = "garth-titler.gguf"
    private static let repo = "bartowski/SmolLM2-360M-Instruct-GGUF", source = "SmolLM2-360M-Instruct-Q8_0.gguf"
    private static let revision = "7be6f65f1db715fe5dc5a4634c0d459b4eed42ec"
    static let bytes: Int64 = 386_405_280
    private static let sha256 = "c004ac34cce45e03e4452bca472535bc371fcb0d07ae560bba2c57ce4a284b7b"

    private let engine = TitleEngine()
    private let queue = DispatchQueue(label: "garth.titler", qos: .utility)
    private var url: URL { ModelLibrary.url(Titler.file) }

    /// Downloaded and checked.
    var ready: Bool {
        let dl = Downloader.shared
        return !EngineService.mock && dl.progress[Titler.file] == nil && !dl.unverified.contains(Titler.file) && FileManager.default.fileExists(atPath: url.path)
    }

    func fetchIfNeeded() {
        guard !EngineService.mock, !FileManager.default.fileExists(atPath: url.path) else { return }
        Downloader.shared.start(name: Titler.file, url: HFClient.downloadURL(repo: Titler.repo, file: Titler.source, revision: Titler.revision),
                                bytes: Titler.bytes, sha256: Titler.sha256)
    }

    /// Nil when the model is not here yet or its answer was not usable as a title.
    func title(question: String, reply: String) async -> String? {
        guard ready else { return nil }
        let path = url.path
        return await withCheckedContinuation { (k: CheckedContinuation<String?, Never>) in
            queue.async { [engine] in
                do {
                    if !engine.isLoaded { try engine.load(path: path); engineLog("titler loaded, footprint \(footprintMB()) MB") }
                    let t0 = Date()
                    let t = try engine.title(question: question, reply: reply)
                    engineLog(String(format: "titler: %@ (%.1fs)", t ?? "(unusable: \(engine.lastRaw.prefix(60)))", Date().timeIntervalSince(t0)))
                    k.resume(returning: t)
                } catch {
                    engineLog("titler failed: \(error)")
                    k.resume(returning: nil)
                }
            }
        }
    }
}
