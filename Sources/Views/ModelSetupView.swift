import SwiftUI

/// Downloads the model files straight from Hugging Face in the background.
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    @Published var progress: [String: Double] = [:]
    @Published var errors: [String: String] = [:]
    var backgroundCompletion: (() -> Void)?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "local.qwensai.downloads")
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.allowsCellularAccess = false
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()

    func resume() { session.getAllTasks { tasks in DispatchQueue.main.async { for t in tasks { if let n = t.taskDescription { self.progress[n] = self.progress[n] ?? 0 } } } } }

    func start(_ name: String) {
        guard progress[name] == nil, let url = URL(string: ModelFiles.base + name) else { return }
        errors[name] = nil; progress[name] = 0
        let t = session.downloadTask(with: url)
        t.taskDescription = name
        t.resume()
    }

    func cancel(_ name: String) {
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == name }.forEach { $0.cancel() } }
        progress[name] = nil
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if let n = t.taskDescription, e > 0 { progress[n] = Double(w) / Double(e) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let n = t.taskDescription else { return }
        if let http = t.response as? HTTPURLResponse, http.statusCode != 200 { errors[n] = "Server answered \(http.statusCode)."; return }
        let dest = ChatStore.documents.appendingPathComponent(n)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest); ModelFiles.excludeFromBackup(dest) }
        catch { errors[n] = error.localizedDescription }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let n = task.taskDescription else { return }
        progress[n] = nil
        if let error, (error as NSError).code != NSURLErrorCancelled { errors[n] = error.localizedDescription }
        Task { @MainActor in EngineService.shared.refreshFiles() }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession s: URLSession) { backgroundCompletion?(); backgroundCompletion = nil }
}

struct ModelSetupView: View {
    @ObservedObject var dl = Downloader.shared
    @ObservedObject var engine = EngineService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var tick = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    fileRow(title: "Bonsai 2.5 27B", detail: "Language model · 6.0 GB · required", name: ModelFiles.modelName, url: ModelFiles.model)
                    fileRow(title: "Vision", detail: "Lets the model see photos · 630 MB · optional", name: ModelFiles.visionName, url: ModelFiles.vision)
                } footer: {
                    Text("Files download over Wi-Fi from Hugging Face (prism-ml/Ternary-Bonsai-2.5-27B-GGUF) and continue in the background. You can also copy the .gguf files into Files > On My iPhone > Qwensai. They are excluded from iPhone backups.")
                }
                Section("About the model") {
                    LabeledContent("Model", value: "Ternary Bonsai 2.5 27B")
                    LabeledContent("Packing", value: "PTQ1_0 · 1.76 bits/weight")
                    LabeledContent("Maker", value: "PrismML · Apache 2.0")
                    LabeledContent("Runtime", value: "PrismML llama.cpp · Metal")
                }
            }
            .id(tick)
            .navigationTitle("Model").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .onAppear { dl.resume(); engine.refreshFiles() }
            .onChange(of: dl.progress) { _, _ in tick += 1; engine.refreshFiles() }
        }
    }

    @ViewBuilder private func fileRow(title: String, detail: String, name: String, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(detail).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if let p = dl.progress[name] {
                    Button("Cancel") { dl.cancel(name) }.font(.footnote)
                    Text("\(Int(p * 100))%").font(.footnote.monospacedDigit())
                } else if url != nil {
                    Label("Installed", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(Theme.accent)
                } else {
                    Button("Download") { dl.start(name) }.buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
            if let p = dl.progress[name] { ProgressView(value: p) }
            if let e = dl.errors[name] { Text(e).font(.caption).foregroundStyle(.orange) }
        }.padding(.vertical, 4)
    }
}
