import Foundation

/// Downloads model files in the background, straight into Documents. Survives the app being closed.
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    @Published var progress: [String: Double] = [:]
    @Published var errors: [String: String] = [:]
    @Published var verifying: Set<String> = []
    var backgroundCompletion: (() -> Void)?

    /// Expected checksums by file name; kept on disk because a download can finish after a relaunch.
    private var expected: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "download.sha256") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "download.sha256") }
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "local.garth.downloads")
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.allowsCellularAccess = false
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    func resume() {
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                for t in tasks { if let n = t.taskDescription { self.progress[n] = self.progress[n] ?? 0 } }
                // finish any checksum that was interrupted
                for n in self.expected.keys where self.progress[n] == nil && FileManager.default.fileExists(atPath: ChatStore.documents.appendingPathComponent(n).path) { self.verify(n) }
                Task { @MainActor in Titler.shared.fetchIfNeeded() }   // only now is it known whether it is already on its way
            }
        }
    }

    static var freeBytes: Int64 {
        let v = try? ChatStore.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Starts a download unless there is no room for it (1 GB is kept free).
    func start(name: String, url: URL, bytes: Int64 = 0, sha256: String? = nil) {
        guard progress[name] == nil else { return }
        if bytes > 0, Downloader.freeBytes > 0, Downloader.freeBytes < bytes + 1_000_000_000 {
            errors[name] = "Not enough free space: this needs \(ModelRef.sizeText(bytes)) and the iPhone has \(ModelRef.sizeText(Downloader.freeBytes)) free."
            return
        }
        errors[name] = nil; progress[name] = 0
        if let sha256 { expected[name] = sha256 } else { expected[name] = nil }
        let t = session.downloadTask(with: url)
        t.taskDescription = name
        t.resume()
    }

    /// A download that did not arrive leaves nothing behind: a file of the same name copied in later is not
    /// hidden as "still downloading" or checked against this download's checksum.
    private func forget(_ name: String) {
        guard !FileManager.default.fileExists(atPath: ChatStore.documents.appendingPathComponent(name).path) else { return }
        expected[name] = nil
        Task { @MainActor in ModelLibrary.shared.forget(name) }
    }

    func cancel(_ name: String) {
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == name }.forEach { $0.cancel() } }
        progress[name] = nil
        forget(name)
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if let n = t.taskDescription, e > 0 { progress[n] = Double(w) / Double(e) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let n = t.taskDescription else { return }
        if let http = t.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {     // a resumed download answers 206
            forget(n)
            errors[n] = http.statusCode == 401 || http.statusCode == 403 ? "This model needs a Hugging Face account to download (gated)." : "Server answered \(http.statusCode)."
            return
        }
        let dest = ChatStore.documents.appendingPathComponent(n)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest); ModelFiles.excludeFromBackup(dest) }
        catch { errors[n] = error.localizedDescription; return }
        engineLog("download: \(n) finished")
        verify(n)
    }

    /// Files whose checksum has not been confirmed yet. They are not offered as models until it has.
    var unverified: Set<String> { Set(expected.keys) }

    /// Checks a finished file against its published checksum. The expectation stays on disk until the check
    /// completes, so closing the app mid-check only postpones it.
    private func verify(_ n: String) {
        let dest = ChatStore.documents.appendingPathComponent(n)
        guard let want = expected[n], !verifying.contains(n) else { return }
        verifying.insert(n)
        DispatchQueue.global(qos: .userInitiated).async {
            let got = ModelLibrary.sha256(of: dest)
            DispatchQueue.main.async {
                self.verifying.remove(n)
                guard let got else {        // could not be read just now: it stays unverified and is checked again at the next launch
                    engineLog("download: \(n) could not be read to check it")
                    self.errors[n] = "The download could not be checked yet. It will be checked again when the app next opens."
                    return
                }
                self.expected[n] = nil
                engineLog("download: \(n) checksum \(got == want ? "verified" : "MISMATCH")")
                if got != want {
                    try? FileManager.default.removeItem(at: dest)
                    self.errors[n] = "The download was damaged (checksum mismatch) and was removed. Try again."
                }
                Task { @MainActor in ModelLibrary.shared.scan() }
            }
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let n = task.taskDescription else { return }
        progress[n] = nil
        if let error {
            forget(n)
            if (error as NSError).code != NSURLErrorCancelled { errors[n] = error.localizedDescription; engineLog("download: \(n) failed \(error.localizedDescription)") }
        }
        // a download that finished just as the app was closed is reported here on the next launch, after `resume` has run
        if error == nil, FileManager.default.fileExists(atPath: ChatStore.documents.appendingPathComponent(n).path) { verify(n) }
        Task { @MainActor in ModelLibrary.shared.scan(); engineLog("library: " + ModelLibrary.shared.models.map { "\($0.id)\($0.mmproj != nil ? "+vision" : "")" }.joined(separator: ", ")) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession s: URLSession) { backgroundCompletion?(); backgroundCompletion = nil }
}
