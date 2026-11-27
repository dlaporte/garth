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
    @State private var path: [String] = []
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
                        Button { library.setActive(m.id) } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(m.name).font(.headline).foregroundStyle(.primary)
                                    Text(m.summary).font(.caption).foregroundStyle(.secondary)
                                    if m.kind == .gguf {
                                        HStack(spacing: 8) {
                                            FitTag(level: Device.fit(file: m.file ?? "", bytes: m.bytes, mmproj: m.mmprojBytes, trained: m.trainedContext, params: m.parameterCount).level)
                                            if let t = m.measuredTPS { Text(String(format: "%.0f tok/s measured", t)).font(.caption2).foregroundStyle(.tertiary) }
                                        }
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
                                Text("Automatic (\(auto / 1024)K)").tag(0)
                                ForEach([4096, 8192, 16384].filter { $0 <= auto || $0 == m.context }, id: \.self) { Text("\($0 / 1024)K tokens").tag($0) }
                            }
                        } footer: {
                            Text("Automatic is the largest window that fits this iPhone's memory with this model. A larger window remembers more of the conversation; a smaller one uses less memory. The model reloads on the next message.")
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
    }
    @Published var entries: [Entry] = []
    @Published var loading = false
    @Published var error: String?
    @Published var showAll = false
    @Published var query = ""
    private var generation = 0
    private var cache: [String: HFRepo] = [:]

    /// Fit-ranked: runs well first, then tight, larger (better) models first within each; unknown and won't-fit last.
    var ranked: [Entry] {
        let rank: (Entry) -> Int = { e in
            switch e.fit?.level { case .runsWell: 0; case .tight: 1; case .wontFit: 3; case nil: 2 }
        }
        return entries.filter { showAll || $0.fit?.level != .wontFit }
            .sorted { a, b in
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                return (a.fit?.weightsBytes ?? 0) > (b.fit?.weightsBytes ?? 0)
            }
    }
    var hidden: Int { entries.filter { $0.fit?.level == .wontFit }.count }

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
                    // the model this app was built around always leads the suggestions
                    for id in ModelLibrary.recommended where !repos.contains(where: { $0.id == id }) {
                        if let r = try? await HFClient.repo(id) { cache[id] = r; repos.insert(r, at: 0) }
                    }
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
                    engineLog("discover: budget \(Device.budget.gpuBytes >> 20) MB, shown \(r.count), hidden \(hidden); top: " + r.prefix(6).map { "\($0.repo.id) \($0.choice?.quant ?? "") \($0.fit?.level.rawValue ?? "?")" }.joined(separator: " | "))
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
        let budget = Device.budget
        guard pick.1.level == .wontFit, Double(pick.1.totalBytes) < Double(budget.gpuBytes) * 1.25 else { return }
        let gen = generation
        Task {
            guard let info = try? await GGUFHeader.read(remote: HFClient.downloadURL(repo: repo.id, file: pick.0.model.name, revision: repo.revision)),
                  gen == generation, let j = entries.firstIndex(where: { $0.id == id }), let again = DiscoverModel.best(repo, info: info) else { return }
            entries[j].choice = again.0; entries[j].fit = again.1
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
            } footer: { Text("Sorted by how well each model fits this iPhone. For each model the best-quality file that fits is shown.") }
            if let e = model.error { Section { Text(e).font(.footnote).foregroundStyle(.orange); Button("Try again") { model.load() } } }
            Section {
                ForEach(model.ranked) { e in
                    Button { open(e.id) } label: { row(e) }.buttonStyle(.plain)
                }
            }
            if model.hidden > 0 || model.showAll {
                Section { Toggle("Show models that won't fit (\(model.hidden))", isOn: $model.showAll) }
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
                } else if !e.loaded { Text("Checking sizes…").font(.caption).foregroundStyle(.tertiary) }
            }
            Spacer()
            if let f = e.fit { FitTag(level: f.level) }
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

    var body: some View {
        List {
            if let repo {
                let choices = HFClient.choices(repo)
                let best = DiscoverModel.best(repo, info: info)?.0
                Section {
                    LabeledContent("Publisher", value: repoID.split(separator: "/").first.map(String.init) ?? "")
                    if let a = repo.architecture { LabeledContent("Architecture", value: a) }
                    if let p = repo.parameterCount, p > 0 { LabeledContent("Size", value: String(format: "%.1fB parameters", Double(p) / 1e9)) }
                    if let c = repo.contextLength { LabeledContent("Trained context", value: "\(c / 1024)K tokens") }
                    LabeledContent("Tools", value: (repo.chatTemplate ?? "").contains("tools") ? "Supported by its template" : "Not in its template")
                    LabeledContent("Photos", value: choices.contains { $0.mmproj != nil } ? "Yes, with its vision file" : "No")
                    if repo.gated { Label("This model is gated: Hugging Face asks for an account before downloading, so it cannot be fetched here.", systemImage: "lock").font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    if choices.isEmpty { Text("No single-file GGUF models in this repository.").foregroundStyle(.secondary) }
                    ForEach(choices, id: \.model.name) { c in choiceRow(c, repo: repo, recommended: c.model.name == best?.model.name) }
                } header: { Text("Files") } footer: {
                    Text("Smaller files are faster and lighter; larger ones answer better. \"Tight\" models load but leave little room, so iOS may close the app during long replies.")
                }
            } else if let error {
                Section { Text(error).foregroundStyle(.orange); Button("Try again") { Task { await load() } } }
            } else {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(repoID.split(separator: "/").last.map(String.init) ?? repoID).navigationBarTitleDisplayMode(.inline)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(c.quant.isEmpty ? file : c.quant).font(.headline)
                        if recommended { Text("Best fit").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent.opacity(0.18), in: Capsule()).foregroundStyle(Theme.accent) }
                    }
                    Text("\(ModelRef.sizeText(c.model.size + (c.mmproj?.size ?? 0))) · ~\(speed(fit.tokensPerSecond)) tok/s · \(fit.context / 1024)K context")
                        .font(.caption).foregroundStyle(.secondary)
                    FitTag(level: fit.level)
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
                    Button("Download") { download(c, repo: repo) }.buttonStyle(.borderedProminent).controlSize(.small).disabled(repo.gated)
                }
            }
            if let p = dl.progress[file] { ProgressView(value: p) }
            if let e = dl.errors[file] { Text(e).font(.caption).foregroundStyle(.orange) }
        }.padding(.vertical, 2)
    }

    private func download(_ c: HFModelChoice, repo: HFRepo) { library.download(c, repo: repo) }
}
