import SwiftUI
import Metal
import UniformTypeIdentifiers

/// What this iPhone can hold, for fit estimates.
@MainActor
enum Device {
    static var budget: DeviceBudget {
        var gpu = MTLCreateSystemDefaultDevice().map { Int64($0.recommendedMaxWorkingSetSize) } ?? 0
        if gpu < 1 << 30 { gpu = Int64(ProcessInfo.processInfo.physicalMemory) * 2 / 3 }      // the simulator reports nothing useful
        var b = DeviceBudget(gpuBytes: gpu)
        // speeds measured on this phone beat the built-in guess
        let measured = ModelLibrary.shared.models.compactMap { m -> Double? in
            guard m.kind == .gguf, m.bytes > 0, let t = m.measuredTPS else { return nil }
            return t * Double(m.bytes) / 1_000_000_000
        }.sorted()
        if !measured.isEmpty { b.speedConstant = measured[measured.count / 2] }
        return b
    }

    /// The 4-bit attention cache is only used for Bonsai 2.5, where it is proven; it garbles some other models
    /// (seen with Qwen3 0.6B), so everything else is sized for a full-precision cache.
    static func fit(file: String, bytes: Int64, mmproj: Int64, trained: Int?, params: Int64?, info: GGUFInfo? = nil) -> FitEstimate {
        let b = budget
        let compact: Bool? = ModelRef.isBonsai25(file) ? nil : false
        let ctx = FitEstimator.bestContext(modelBytes: bytes, mmprojBytes: mmproj, trainedContext: trained, info: info, parameterCount: params, budget: b, compact: compact)
        return FitEstimator.estimate(modelBytes: bytes, mmprojBytes: mmproj, context: ctx, info: info, parameterCount: params, budget: b, compact: compact)
    }

    /// Why an installed model is certain not to fit: its own file header, the smallest window, and still more than
    /// this iPhone gives the GPU. Loading it would end with iOS closing the app. Nil when it may fit.
    static func tooLarge(_ m: ModelRef) -> String? {
        guard m.kind == .gguf, m.bytes > 0, let f = m.file, let info = try? GGUFHeader.read(local: ModelLibrary.url(f)) else { return nil }
        let b = budget
        let e = FitEstimator.estimate(modelBytes: m.bytes, mmprojBytes: m.mmprojBytes, context: 4096, info: info, parameterCount: m.parameterCount,
                                      budget: b, compact: ModelRef.isBonsai25(f) ? nil : false)
        guard e.totalBytes > b.gpuBytes else { return nil }
        return "it needs about \(ModelRef.sizeText(e.totalBytes)) of memory and this iPhone can give a model \(ModelRef.sizeText(b.gpuBytes))"
    }
}

/// A small coloured label: fit, "Won't run", "Verified", "Untested".
struct StatusTag: View {
    let text: String
    let color: Color
    var dot = true
    var body: some View {
        HStack(spacing: 4) { if dot { Circle().fill(color).frame(width: 7, height: 7) }; Text(text) }
            .font(.caption.weight(.medium)).foregroundStyle(color)
    }
}

/// Whether this exact file has been tested in Garth.
struct TestedTag: View {
    let verified: Bool
    var body: some View {
        if verified { Label("Verified", systemImage: "checkmark.seal.fill").labelStyle(.titleAndIcon).font(.caption.weight(.medium)).foregroundStyle(Theme.accent) }
        else { Text("Untested").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
    }
}

struct FitTag: View {
    let level: FitLevel
    var body: some View {
        let (text, color): (String, Color) = switch level {
        case .runsWell: ("Runs well", Theme.accent)
        case .tight: ("Tight", .orange)
        case .wontFit: ("Won't fit", .red)
        }
        HStack(spacing: 4) { Circle().fill(color).frame(width: 7, height: 7); Text(text) }
            .font(.caption.weight(.medium)).foregroundStyle(color)
            .accessibilityLabel("Fit: \(text)")
    }
}

struct ModelsView: View {
    @ObservedObject var library = ModelLibrary.shared
    @ObservedObject var dl = Downloader.shared
    @ObservedObject var engine = EngineService.shared
    @StateObject private var discover = DiscoverModel()
    @Environment(\.dismiss) private var dismiss
    @State private var tab = ProcessInfo.processInfo.environment["GARTH_SCREEN"] == "discover" ? 1 : 0
    @State private var path: [String] = ProcessInfo.processInfo.environment["GARTH_REPO"].map { [$0] } ?? []      // test hook: open one repository
    @State private var askLink = false
    @State private var link = ""
    @State private var importing = false
    @State private var notice: String?
    @State private var options: ModelRef?
    @State private var deleting: ModelRef?

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) { Text("Installed").tag(0); Text("Discover").tag(1) }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                if tab == 0 { installed } else { DiscoverList(model: discover) { path.append($0) } }
            }
            .navigationTitle("Models").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { RepoView(repoID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button { link = ""; askLink = true } label: { Label("Hugging Face link", systemImage: "link") }
                        Button { importing = true } label: { Label("GGUF from Files", systemImage: "folder") }
                    } label: { Image(systemName: "plus") }.accessibilityLabel("Add model")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .alert("Hugging Face link", isPresented: $askLink) {
                TextField("owner/model or a link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Open") {
                    if let p = HFClient.parseLink(link) { path.append(p.repo) } else { notice = "That does not look like a Hugging Face model link. Use owner/model, or paste the page address." }
                }
            } message: { Text("Paste a model page address, a file link, or owner/model.") }
            .alert("Models", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} } message: { Text(notice ?? "") }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { r in
                guard case .success(let url) = r else { return }
                Task { do { try await library.importFile(url) } catch { notice = "\(error)" } }
            }
            .sheet(item: $options) { m in ModelOptionsView(id: m.id) }
            .confirmationDialog("Delete \(deleting?.name ?? "this model")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let m = deleting { library.delete(m) } }
            } message: { Text(deleting?.kind == .gguf ? "Its file is removed from this iPhone." : "") }
            .onAppear { dl.resume(); library.scan(); if library.models.isEmpty && dl.progress.isEmpty { tab = 1 } }
        }
        .tint(Theme.accent)
    }

    private var installed: some View {
        List {
            if !library.models.isEmpty {
                Section {
                    ForEach(library.models) { m in
                        Button {
                            // one that cannot run is not put in use: the next message would only fail
                            if !ModelCatalog.canRun(architecture: m.architecture), let why = library.blocked(m) { notice = "\(m.name) cannot be used: \(why)." }
                            else if let why = Device.tooLarge(m) { notice = "\(m.name) cannot be used: \(why)." }
                            else { library.setActive(m.id) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(m.name).font(.headline).foregroundStyle(.primary)
                                    Text(m.summary).font(.caption).foregroundStyle(.secondary)
                                    if m.kind == .gguf {
                                        HStack(spacing: 8) {
                                            if !ModelCatalog.canRun(architecture: m.architecture) { StatusTag(text: "Won't run on this version", color: .red) }
                                            else if m.loadKilled == true { StatusTag(text: "Closed by iOS while loading", color: .red) }
                                            else { FitTag(level: Device.fit(file: m.file ?? "", bytes: m.bytes, mmproj: m.mmprojBytes, trained: m.trainedContext, params: m.parameterCount).level) }
                                            if let t = m.measuredTPS { Text(String(format: "%.0f tok/s measured", t)).font(.caption2).foregroundStyle(.tertiary) }
                                        }
                                        if m.upstreamChanged == true { StatusTag(text: "Publisher has replaced this file", color: .blue) }
                                    }
                                }
                                Spacer()
                                if m.id == library.activeID { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("In use") }
                                Button { options = m } label: { Image(systemName: "slider.horizontal.3").padding(.leading, 6).padding(.vertical, 8) }
                                    .buttonStyle(.borderless).accessibilityLabel("Options for \(m.name)")
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // a model is gigabytes and slow to fetch again, so deleting asks first (and a full swipe does not do it)
                        .swipeActions(allowsFullSwipe: false) { Button { deleting = m } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
                        .contextMenu { Button(role: .destructive) { deleting = m } label: { Label("Delete", systemImage: "trash") } }
                    }
                } header: { Text("On this iPhone") } footer: {
                    Text("Tap a model to use it. One model is loaded at a time; switching reloads on the next message.")
                }
                Section("Storage") {
                    let used = library.storage
                    LabeledContent("Models", value: ModelRef.sizeText(used.models))
                    if used.cache > 0 { LabeledContent("Saved instructions", value: ModelRef.sizeText(used.cache)) }
                    LabeledContent("Free on this iPhone", value: ModelRef.sizeText(Downloader.freeBytes))
                }
                .task { await library.checkUpstream() }
            }
            if !dl.progress.isEmpty || !dl.verifying.isEmpty || !dl.errors.isEmpty {
                Section("Downloads") {
                    ForEach(dl.progress.keys.sorted(), id: \.self) { n in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(n).font(.footnote).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(Int((dl.progress[n] ?? 0) * 100))%").font(.footnote.monospacedDigit())
                                Button("Cancel") { dl.cancel(n) }.font(.footnote).buttonStyle(.borderless)
                            }
                            ProgressView(value: dl.progress[n] ?? 0)
                        }
                    }
                    ForEach(dl.verifying.sorted(), id: \.self) { n in
                        HStack { ProgressView().controlSize(.small); Text("Checking \(n)").font(.footnote).lineLimit(1).truncationMode(.middle) }
                    }
                    ForEach(dl.errors.keys.sorted(), id: \.self) { n in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n).font(.footnote).lineLimit(1).truncationMode(.middle)
                            Text(dl.errors[n] ?? "").font(.caption).foregroundStyle(.orange)
                        }.swipeActions { Button("Dismiss") { dl.errors[n] = nil } }
                    }
                }
            }
            Section {
                Button { tab = 1 } label: { Label("Find a model that fits this iPhone", systemImage: "sparkle.magnifyingglass").labelStyle(RowLabelStyle()) }
                Button { link = ""; askLink = true } label: { Label("Paste a Hugging Face link", systemImage: "link").labelStyle(RowLabelStyle()) }
                Button { importing = true } label: { Label("Import a GGUF file", systemImage: "folder").labelStyle(RowLabelStyle()) }
            } header: { Text("Add a model") } footer: {
                Text("Models download over Wi-Fi from Hugging Face and are checked against their published checksum. Finding and downloading models contacts huggingface.co; your chats never leave this iPhone. You can also copy .gguf files into Files > On My iPhone > Garth.")
            }
            if engine.memoryMB > 0, engine.state == .ready {
                Section { LabeledContent("Memory in use", value: "\(engine.memoryMB) MB") }
            }
        }
    }
}

// MARK: one installed model

/// Temperature and the other sampling values for one model: the publisher's recommendation unless the user changes it.
struct SamplingSection: View {
    let model: ModelRef
    @ObservedObject var library = ModelLibrary.shared
    @State private var advanced = false

    private var base: SamplingParams { library.recommendedSampling(for: model) }
    private var now: SamplingParams { (model.sampling ?? ModelSampling()).applied(to: base) }

    private func set(_ change: (inout ModelSampling) -> Void) {
        var m = model, s = m.sampling ?? ModelSampling()
        change(&s)
        // a value put back to the recommendation is no longer a choice of the user's
        // (compared loosely: a slider's 0.60 is not bit-for-bit the 0.6 in a file)
        func same(_ a: Float?, _ b: Float) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
        if same(s.temperature, base.temperature) { s.temperature = nil }
        if same(s.topP, base.topP) { s.topP = nil }
        if s.topK == base.topK { s.topK = nil }
        if same(s.repeatPenalty, base.repeatPenalty) { s.repeatPenalty = nil }
        m.sampling = s.isEmpty ? nil : s
        library.update(m)
    }

    private var sourceText: String {
        if model.isBonsai { return "Bonsai starts from values tuned for it in Garth." }
        if model.kind == .apple { return "Apple publishes no recommendation; this starts from Garth's default." }
        if let from = model.recommendedSource, model.recommended != nil { return from == model.repo ? "Starts from the publisher's recommendation." : "Starts from the values recommended by \(from)." }
        if model.samplingLookup != nil { return "The publisher gives no recommendation; this starts from Garth's defaults." }
        return model.repo == nil ? "Added from a file, so there is no publisher recommendation; this starts from Garth's defaults."
                                 : "The publisher's recommendation has not been fetched yet; this starts from Garth's defaults."
    }

    var body: some View {
        Section {
            VStack(alignment: .leading) {
                HStack {
                    Text("Temperature")
                    Spacer()
                    Text(String(format: "%.2f", now.temperature)).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { now.temperature }, set: { v in set { $0.temperature = v } }), in: 0...1.5, step: 0.05)
                    .accessibilityLabel("Temperature")
            }
            if model.kind == .gguf {
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    VStack(alignment: .leading) {
                        HStack { Text("Top-p"); Spacer(); Text(String(format: "%.2f", now.topP)).monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: Binding(get: { now.topP }, set: { v in set { $0.topP = v } }), in: 0.05...1, step: 0.05).accessibilityLabel("Top-p")
                    }
                    Stepper(value: Binding(get: { Int(now.topK) }, set: { v in set { $0.topK = Int32(v) } }), in: 1...200) {
                        HStack { Text("Top-k"); Spacer(); Text("\(now.topK)").monospacedDigit().foregroundStyle(.secondary) }
                    }
                    VStack(alignment: .leading) {
                        HStack { Text("Repeat penalty"); Spacer(); Text(String(format: "%.2f", now.repeatPenalty)).monospacedDigit().foregroundStyle(.secondary) }
                        Slider(value: Binding(get: { now.repeatPenalty }, set: { v in set { $0.repeatPenalty = v } }), in: 1...1.5, step: 0.01).accessibilityLabel("Repeat penalty")
                    }
                }
            }
            if model.sampling != nil {
                Button("Reset to recommended (temperature \(String(format: "%.2f", base.temperature)))") { var m = model; m.sampling = nil; library.update(m) }
            }
        } header: { Text("Replies") } footer: {
            Text("\(sourceText) Lower temperature is more predictable, higher is more varied.")
        }
    }
}

struct ModelOptionsView: View {
    let id: String
    @ObservedObject var library = ModelLibrary.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let m = library.models.first(where: { $0.id == id }) {
                    let bonsai = m.isBonsai
                    if m.supportsTools && !bonsai {
                        Section {
                            Toggle("Shorter tool list", isOn: Binding(get: { m.usesFewerTools }, set: { v in var c = m; c.fewerTools = v; library.update(c) }))
                        } header: { Text("Tools") } footer: {
                            Text("Offers only calendar, reminders, location, maths and (if turned on) the web. Small models choose tools more reliably from a short list, and it leaves more room for the conversation.\(m.fewerTools == nil ? (m.isSmall ? " On by default for a model this size." : " Off by default for a model this size.") : "")")
                        }
                    }
                    SamplingSection(model: m)
                    if m.kind == .gguf {
                        let auto = EngineService.shared.automaticContext(for: m)
                        Section {
                            Picker("Context window", selection: Binding(get: { m.context ?? 0 }, set: { v in var c = m; c.context = v == 0 ? nil : v; library.update(c) })) {
                                let choices = EngineService.shared.contextChoices(for: m)
                                Text("Recommended (\(auto / 1024)K" + (choices.first { $0.size == auto }.map { " · \($0.percent)" } ?? "") + ")").tag(0)
                                ForEach(choices, id: \.size) { c in Text("\(c.size / 1024)K · \(c.percent)").tag(c.size) }
                            }
                            Toggle("Auto-compact", isOn: Binding(get: { m.summarise ?? true }, set: { v in var c = m; c.summarise = v ? nil : false; library.update(c) }))
                        } footer: {
                            Text("A larger window remembers more of the conversation but uses more memory, and iOS may close Garth. Recommended is the safe choice. The percentage is the share of this iPhone's memory a size takes, photos included. With Auto-compact on, when the window is nearly full the model writes a summary of the older messages before they leave it, for a short pause. Off, they are simply dropped.")
                        }
                    }
                    if bonsai {
                        Section { Text("Bonsai always uses the full tool list.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    Section("About") {
                        if let f = m.file { LabeledContent("File", value: f) }
                        if m.bytes > 0 { LabeledContent("Size", value: ModelRef.sizeText(m.bytes + m.mmprojBytes)) }
                        if !m.quant.isEmpty { LabeledContent("Packing", value: m.quant) }
                        if let p = m.parameterCount, p > 0 { LabeledContent("Parameters", value: String(format: "%.1f billion", Double(p) / 1e9)) }
                        if let t = m.trainedContext { LabeledContent("Trained window", value: "\(t) tokens") }
                        if let r = m.repo { LabeledContent("Source", value: r) }
                        if m.upstreamChanged == true {
                            Text("The publisher has replaced this file since you downloaded it. Your copy is unchanged and keeps working. The file offered now is a different one"
                                 + (ModelCatalog.verified(repo: m.repo ?? "", file: m.file ?? "", sha256: m.sha256) != nil ? "; yours is the one tested in Garth." : "."))
                                .foregroundStyle(.secondary)
                        }
                        if let t = m.measuredTPS { LabeledContent("Measured speed", value: String(format: "%.0f tokens per second", t)) }
                    }
                    .font(.footnote)
                }
            }
            .navigationTitle(library.models.first { $0.id == id }?.name ?? "Model").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .tint(Theme.accent)
    }
}

// MARK: discover

@MainActor
final class DiscoverModel: ObservableObject {
    struct Entry: Identifiable {
        var repo: HFRepo
        var choice: HFModelChoice?
        var fit: FitEstimate?
        var loaded = false
        var id: String { repo.id }
        var fileArchitecture: String?      // read from the chosen file itself, when the repository's own label made that worth doing
        /// False once the file itself names a design the engine lacks. The repository's label alone does not decide:
        /// it is not always the file's (the Bonsai 2 repositories say "dflash", their files "qwen35").
        var runs: Bool { fileArchitecture.map { ModelCatalog.canRun(architecture: $0) } ?? true }
        var verified: Bool { choice.map { ModelCatalog.verified(repo: repo.id, file: $0.model.name, sha256: $0.model.sha256) != nil } ?? false }
        var usable: Bool { runs && fit?.level != .wontFit }
    }
    @Published var entries: [Entry] = []
    @Published var loading = false
    @Published var error: String?
    @Published var showAll = false
    @Published var query = ""
    private var generation = 0
    private var cache: [String: HFRepo] = [:]

    /// Fit-ranked: runs well first, then tight; within each, files tested in Garth first, then larger (better) models.
    /// Unknown comes after those; what won't fit or won't run is last and hidden unless asked for.
    var ranked: [Entry] {
        let rank: (Entry) -> Int = { e in
            if !e.runs { return 4 }
            switch e.fit?.level { case .runsWell: return 0; case .tight: return 1; case .wontFit: return 3; case nil: return 2 }
        }
        return entries.filter { showAll || $0.usable }
            .sorted { a, b in
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                if a.verified != b.verified { return a.verified }
                return (a.fit?.weightsBytes ?? 0) > (b.fit?.weightsBytes ?? 0)
            }
    }
    var hidden: Int { entries.filter { !$0.usable }.count }

    func load() {
        generation += 1
        let gen = generation
        loading = true; error = nil
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                var repos = try await HFClient.search(q, limit: q.isEmpty ? 20 : 30)
                if q.isEmpty {
                    // what is trending is mostly too big for a phone; the most-downloaded list adds the small, proven ones
                    let popular = (try? await HFClient.search("", limit: 25, sort: "downloads")) ?? []
                    repos += popular.filter { p in !repos.contains { $0.id == p.id } }
                    // the app's own suggestions are always among the candidates
                    // (fetched together: one after another, the tested list would hold the screen back for seconds)
                    let missing = ModelLibrary.recommended.filter { id in !repos.contains { $0.id == id } }
                    let fetched = await withTaskGroup(of: HFRepo?.self) { group -> [HFRepo] in
                        for id in missing { group.addTask { try? await HFClient.repo(id) } }
                        var out: [HFRepo] = []
                        for await r in group { if let r { out.append(r) } }
                        return out
                    }
                    for id in missing.reversed() { if let r = fetched.first(where: { $0.id == id }) { cache[id] = r; repos.insert(r, at: 0) } }
                }
                guard gen == generation else { return }
                entries = repos.map { Entry(repo: $0) }
                engineLog("discover: \(repos.count) repositories for '\(q)'")
                loading = false
                // file sizes come from one request per repo; fetch a few at a time
                let known = cache
                var pending = repos.map(\.id)[...]
                await withTaskGroup(of: (String, HFRepo?).self) { group in
                    var running = 0
                    while running > 0 || !pending.isEmpty {
                        while running < 6, let id = pending.popFirst() {
                            running += 1
                            group.addTask { (id, known[id] != nil ? known[id] : try? await HFClient.repo(id)) }
                        }
                        guard let (id, r) = await group.next() else { break }
                        running -= 1
                        if gen == generation { resolve(id, r) }
                    }
                }
                if gen == generation {
                    let r = ranked
                    engineLog("discover: budget \(Device.budget.gpuBytes >> 20) MB, shown \(r.count), hidden \(hidden); top: " + r.prefix(24).map { "\($0.repo.id) \($0.choice?.quant ?? "") \($0.fit?.level.rawValue ?? "?")\($0.verified ? " verified" : "")" }.joined(separator: " | "))
                }
            } catch {
                engineLog("discover: failed \(error)")
                guard gen == generation else { return }
                self.error = "Could not reach Hugging Face. Check the connection and try again."
                loading = false
            }
        }
    }

    private func resolve(_ id: String, _ repo: HFRepo?) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].loaded = true
        guard let repo else { return }
        cache[id] = repo
        entries[i].repo = repo
        let pick = DiscoverModel.best(repo)
        entries[i].choice = pick?.0; entries[i].fit = pick?.1
        // nothing downloadable (split files only), or not a chat model (music, speech and image models also ship as GGUF)
        guard let pick, repo.chatTemplate?.isEmpty == false else { entries.remove(at: i); return }
        // Without the file header the memory estimate is cautious. For a near miss, read the header and judge again.
        // The same header settles whether the engine has the model's design, when the repository's label says it may not.
        let budget = Device.budget
        let nearMiss = pick.1.level == .wontFit && Double(pick.1.totalBytes) < Double(budget.gpuBytes) * 1.25
        let doubtful = !ModelCatalog.canRun(architecture: repo.architecture)
        guard nearMiss || doubtful else { return }
        let gen = generation
        Task {
            guard let info = try? await GGUFHeader.read(remote: HFClient.downloadURL(repo: repo.id, file: pick.0.model.name, revision: repo.revision)),
                  gen == generation, let j = entries.firstIndex(where: { $0.id == id }) else { return }
            if doubtful { entries[j].fileArchitecture = info.architecture }
            if doubtful { engineLog("discover: \(id) file design \(info.architecture ?? "?") \(entries[j].runs ? "runs" : "hidden")") }
            if nearMiss, let again = DiscoverModel.best(repo, info: info) { entries[j].choice = again.0; entries[j].fit = again.1 }
        }
    }

    /// The best file of a repo for this phone: the largest that runs well, else the largest that is tight, else the smallest.
    static func best(_ repo: HFRepo, info: GGUFInfo? = nil) -> (HFModelChoice, FitEstimate)? {
        let all = HFClient.choices(repo).map { c in
            (c, Device.fit(file: c.model.name, bytes: c.model.size, mmproj: c.mmproj?.size ?? 0, trained: repo.contextLength, params: repo.parameterCount, info: info))
        }
        // beyond 8 bits per weight is wasted space on a phone
        let sane = all.filter { (HFClient.bitsPerWeight($0.0.quant) ?? 5) <= 8.5 }
        let pool = sane.isEmpty ? all : sane
        // below about 3.5 bits per weight answers degrade noticeably, so a 4-bit file is preferred when one fits
        let solid = pool.filter { (HFClient.bitsPerWeight($0.0.quant) ?? 0) >= 3.5 }
        // a file that has been tested in Garth is the one to offer, as long as it fits
        if let tested = all.first(where: { $0.1.level != .wontFit && ModelCatalog.verified(repo: repo.id, file: $0.0.model.name, sha256: $0.0.model.sha256) != nil }) { return tested }
        return solid.last { $0.1.level == .runsWell } ?? solid.last { $0.1.level == .tight }
            ?? pool.last { $0.1.level == .runsWell } ?? pool.last { $0.1.level == .tight } ?? pool.first
    }
}

private struct DiscoverList: View {
    @ObservedObject var model: DiscoverModel
    let open: (String) -> Void

    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Hugging Face", text: $model.query).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit { model.load() }
                    if model.loading { ProgressView().controlSize(.small) }
                }
            } footer: { Text("Sorted by how well each model fits this iPhone. For each model the best-quality file that fits is shown. \"Verified\" files have been tested in Garth; others may not load or may not use tools correctly.") }
            if let e = model.error { Section { Text(e).font(.footnote).foregroundStyle(.orange); Button("Try again") { model.load() } } }
            Section {
                ForEach(model.ranked) { e in
                    Button { open(e.id) } label: { row(e) }.buttonStyle(.plain)
                }
            }
            if model.hidden > 0 || model.showAll {
                Section { Toggle("Show models that won't fit or run (\(model.hidden))", isOn: $model.showAll) }
            }
        }
        .onAppear { if model.entries.isEmpty { model.load() } }
    }

    private func row(_ e: DiscoverModel.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(e.repo.id.split(separator: "/").last.map(String.init) ?? e.repo.id).font(.headline).lineLimit(1)
                Text(e.repo.id.split(separator: "/").first.map(String.init) ?? "").font(.caption2).foregroundStyle(.tertiary)
                if let c = e.choice, let f = e.fit {
                    Text("\(c.quant.isEmpty ? "GGUF" : c.quant) · \(ModelRef.sizeText(c.model.size + (c.mmproj?.size ?? 0))) · ~\(speed(f.tokensPerSecond)) tok/s · \(f.context / 1024)K\(c.mmproj != nil ? " · photos" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                    if e.runs { TestedTag(verified: e.verified) }
                } else if !e.loaded { Text("Checking sizes…").font(.caption).foregroundStyle(.tertiary) }
            }
            Spacer()
            if !e.runs { StatusTag(text: "Won't run", color: .red) } else if let f = e.fit { FitTag(level: f.level) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
    }
}

private func speed(_ t: Double) -> String { t >= 10 ? String(format: "%.0f", t) : String(format: "%.1f", t) }

// MARK: one repository

struct RepoView: View {
    let repoID: String
    @ObservedObject var library = ModelLibrary.shared
    @ObservedObject var dl = Downloader.shared
    @State private var repo: HFRepo?
    @State private var error: String?
    @State private var info: GGUFInfo?
    @State private var asking: HFModelChoice?        // a download that needs a yes first
    @State private var caution = ""

    var body: some View {
        List {
            if let repo {
                let best = DiscoverModel.best(repo, info: info)?.0
                // the tested file leads the list, so a tested repository does not open on a screenful of "Untested"
                let all = HFClient.choices(repo)
                let isTested = { (c: HFModelChoice) in ModelCatalog.verified(repo: repo.id, file: c.model.name, sha256: c.model.sha256) != nil }
                let choices = all.filter(isTested) + all.filter { !isTested($0) }
                let tested = best.flatMap { ModelCatalog.verified(repo: repo.id, file: $0.model.name, sha256: $0.model.sha256) }
                if let a = info?.architecture, !ModelCatalog.canRun(architecture: a) {
                    Section { Label("This version of Garth cannot run this model's design (\(a)), so it cannot be downloaded here. An update may add it.", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    LabeledContent("Publisher", value: repoID.split(separator: "/").first.map(String.init) ?? "")
                    if let a = info?.architecture ?? repo.architecture { LabeledContent("Architecture", value: a) }
                    if let p = repo.parameterCount, p > 0 { LabeledContent("Size", value: String(format: "%.1fB parameters", Double(p) / 1e9)) }
                    if let c = repo.contextLength { LabeledContent("Trained context", value: "\(c / 1024)K tokens") }
                    // the template's wording is only a hint; a test in Garth is the answer
                    LabeledContent("Tools", value: tested.map { $0.tools ? "Yes, tested in Garth" : "No, chat only" }
                                                   ?? ((repo.chatTemplate ?? "").contains("tools") ? "Mentioned in its template, untested" : "Not in its template"))
                    LabeledContent("Photos", value: choices.contains { $0.mmproj != nil } ? "Yes, with its vision file" : "No")
                    if repo.gated { Label("This model is gated: Hugging Face asks for an account before downloading, so it cannot be fetched here.", systemImage: "lock").font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    if choices.isEmpty { Text("No single-file GGUF models in this repository.").foregroundStyle(.secondary) }
                    ForEach(choices, id: \.model.name) { c in choiceRow(c, repo: repo, recommended: c.model.name == best?.model.name) }
                } header: { Text("Files") } footer: {
                    Text("Smaller files are faster and lighter; larger ones answer better. \"Tight\" models load but leave little room, so iOS may close the app when the iPhone needs memory for something else. \"Verified\" files have been tested in Garth; an untested one may not load or may not use tools correctly.")
                }
            } else if let error {
                Section { Text(error).foregroundStyle(.orange); Button("Try again") { Task { await load() } } }
            } else {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(repoID.split(separator: "/").last.map(String.init) ?? repoID).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Download this model?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible) {
            Button("Download anyway") { if let c = asking, let repo { library.download(c, repo: repo) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(caution) }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let r = try await HFClient.repo(repoID)
            repo = r
            // the header gives exact layer sizes, which sharpens the memory estimate
            if let c = DiscoverModel.best(r)?.0 {
                info = try? await GGUFHeader.read(remote: HFClient.downloadURL(repo: r.id, file: c.model.name, revision: r.revision))
            }
        } catch { self.error = "Could not load \(repoID) from Hugging Face." }
    }

    @ViewBuilder private func choiceRow(_ c: HFModelChoice, repo: HFRepo, recommended: Bool) -> some View {
        let file = (c.model.name as NSString).lastPathComponent
        let fit = Device.fit(file: c.model.name, bytes: c.model.size, mmproj: c.mmproj?.size ?? 0, trained: repo.contextLength ?? info?.contextLength, params: repo.parameterCount, info: info)
        let runs = ModelCatalog.canRun(architecture: info?.architecture)       // judged from the file's own header, never the repository's label
        let verified = ModelCatalog.verified(repo: repo.id, file: c.model.name, sha256: c.model.sha256) != nil
        // "Won't fit" stops a download only when it was judged from the file's own header; the rough guess can be several times too high
        let tooLarge = fit.level == .wontFit && info != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(c.quant.isEmpty ? file : c.quant).font(.headline)
                        if recommended && runs { Text("Best fit").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent.opacity(0.18), in: Capsule()).foregroundStyle(Theme.accent) }
                    }
                    Text("\(ModelRef.sizeText(c.model.size + (c.mmproj?.size ?? 0))) · ~\(speed(fit.tokensPerSecond)) tok/s · \(fit.context / 1024)K context")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        if runs { FitTag(level: fit.level); TestedTag(verified: verified) } else { StatusTag(text: "Won't run", color: .red) }
                    }
                }
                Spacer()
                if let p = dl.progress[file] {
                    Text("\(Int(p * 100))%").font(.footnote.monospacedDigit())
                    Button("Cancel") { dl.cancel(file); dl.cancel(ModelLibrary.projectorName(for: file)) }.font(.footnote).buttonStyle(.borderless)
                } else if dl.verifying.contains(file) {
                    ProgressView().controlSize(.small)
                } else if library.models.contains(where: { $0.file == file }) {
                    Label("Installed", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(Theme.accent)
                } else {
                    Button("Download") { download(c, repo: repo, fit: fit.level, verified: verified) }.buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(repo.gated || !runs || tooLarge)
                }
            }
            if let p = dl.progress[file] { ProgressView(value: p) }
            if let e = dl.errors[file] { Text(e).font(.caption).foregroundStyle(.orange) }
            if runs, tooLarge, !library.models.contains(where: { $0.file == file }) {
                Text("Too large for this iPhone's memory: loading it would make iOS close Garth.").font(.caption).foregroundStyle(.red)
            }
        }.padding(.vertical, 2).alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    /// Starts the download, after a yes when there is a known risk to it.
    private func download(_ c: HFModelChoice, repo: HFRepo, fit: FitLevel, verified: Bool) {
        var risks: [String] = []
        if fit == .tight { risks.append("It leaves little memory to spare on this iPhone, so iOS may close Garth when the iPhone needs memory for something else.") }
        if fit == .wontFit { risks.append("It looks too large for this iPhone, though its details could not be checked. If so, it will not load.") }
        if !verified { risks.append("This file has not been tested in Garth: it may not load, or may not use tools correctly.") }
        if risks.isEmpty { library.download(c, repo: repo) } else { caution = risks.joined(separator: "\n\n"); asking = c }
    }
}
