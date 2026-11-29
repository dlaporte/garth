import SwiftUI
import Metal
import PhotosUI
import PDFKit
import UniformTypeIdentifiers
import Photos
import Vision

struct ChatView: View {
    @ObservedObject var session: ChatSession
    var onMenu: () -> Void = {}
    var onSettings: () -> Void = {}
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine = EngineService.shared
    @ObservedObject var library = ModelLibrary.shared
    @ObservedObject var dictation = Dictation.shared

    @State private var draft = ""
    @State private var typedBeforeDictation = ""
    @State private var pending: [Attachment] = []
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var showVoice = false
    @State private var showModels = false
    @State private var notice: String?
    @State private var viewer: ViewerImage?
    @State private var editText = ""
    @State private var showEdit = false
    @State private var readingFile = false
    @State private var addingPhotos = false
    @State private var pinned = true
    @State private var userScrolling = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if session.messages.isEmpty { EmptyChat(persona: session.persona) }
                        if session.trimmedCount > 0 {
                            Label("Earlier messages no longer fit in the context window and are not seen by the model.", systemImage: "scissors")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(session.messages) { m in
                            MessageRow(message: m, session: session, isLast: m.id == session.messages.last?.id,
                                       onEdit: { editText = $0.content; showEdit = true }) { viewer = ViewerImage(id: $0) }
                                .id(m.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal).padding(.top, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                // Follow the newest text as a reply grows, but only once the chat is taller than the screen and only if
                // the user has not scrolled up. (Scrolling to the bottom on every token made short chats jump up and down.)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.top, for: .alignment)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height - $0.containerSize.height }) { old, new in
                    if new > 0, new > old + 0.5, pinned { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onScrollPhaseChange { _, phase, context in
                    // Only a finger scroll changes whether we follow new text: keep following if it ends near the bottom.
                    if phase == .interacting || phase == .decelerating { userScrolling = true; return }
                    guard phase == .idle, userScrolling else { return }
                    userScrolling = false
                    let g = context.geometry
                    pinned = g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 120
                }
                .onChange(of: session.messages.count) { old, new in
                    // a new message was sent: bring it into view even if the user had scrolled up
                    if new > old, session.messages.last?.role == .user { pinned = true; DispatchQueue.main.async { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } }
                }
            }
            statusBar
            composer
        }
        .navigationTitle(session.meta.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button(action: onMenu) { Image(systemName: "line.3.horizontal") }.accessibilityLabel("Chats") }
            ToolbarItem(placement: .principal) { modelSwitcher }
            ToolbarItem(placement: .topBarTrailing) { Button(action: onSettings) { Image(systemName: "gearshape") }.accessibilityLabel("Settings") }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 3, matching: .images)
        .onChange(of: photoItems) { _, items in Task { await addPhotos(items) } }
        .fullScreenCover(isPresented: $showCamera) { CameraPicker { addImage($0) }.ignoresSafeArea() }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .plainText, .text, .sourceCode, .json, .commaSeparatedText, .image], allowsMultipleSelection: false) { addFile($0) }
        .fullScreenCover(isPresented: $showVoice) { VoiceModeView(session: session) }
        .sheet(isPresented: $showModels) { ModelsView() }
        .sheet(item: $viewer) { ImageViewer(id: $0.id) }
        .alert("Garth", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") {} } message: { Text(notice ?? "") }
        .alert("Edit message", isPresented: $showEdit) {
            TextField("Message", text: $editText, axis: .vertical)
            Button("Cancel", role: .cancel) {}
            Button("Resend") { session.editLast(editText) }
        } message: { Text("The reply will be written again from this point.") }
        .onChange(of: dictation.transcript) { _, t in
            // dictation adds to what was already typed
            if dictation.listening && !showVoice { draft = typedBeforeDictation.isEmpty ? t : typedBeforeDictation + " " + t }
        }
        .onAppear {
            consumePending()
            // a fresh chat: read the instructions now, while the user is still typing
            if session.messages.isEmpty && !session.generating { app.prewarm(persona: session.meta.personaID, force: true) }
        }
        .onChange(of: app.settings) { old, new in
            // tools or thinking mode changed: the instructions are different, so read them again early
            guard old.tools != new.tools || old.toolsEnabled != new.toolsEnabled || old.think != new.think else { return }
            if session.messages.isEmpty && !session.generating { app.prewarm(persona: session.meta.personaID, force: true) }
        }
        .onChange(of: app.pendingVoice) { _, _ in consumePending() }
        .onDisappear { if dictation.listening { dictation.stop() } }
    }

    /// Test hook GARTH_TESTIMAGE: a generated picture (three coloured shapes and the number 42), at the largest size a photo is sent at.
    static func testImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).image { c in
            UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            UIColor.systemRed.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 110, y: 220, width: 380, height: 380))
            UIColor.systemYellow.setFill(); c.fill(CGRect(x: 680, y: 260, width: 380, height: 300))
            ("42" as NSString).draw(at: CGPoint(x: 500, y: 620), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 180), .foregroundColor: UIColor.white])
        }
    }

    /// Test hook GARTH_ASKS: more turns (| separated), each sent when the reply before it has finished. A turn that starts
    /// with "photo:" attaches the test picture; "ctx:32768" changes the model's context window instead of asking anything.
    private static var followedUp = false
    private func followUps() {
        guard let more = ProcessInfo.processInfo.environment["GARTH_ASKS"], !ChatView.followedUp else { return }
        ChatView.followedUp = true
        Task { @MainActor in
            for q in more.split(separator: "|").map(String.init) {
                while session.generating { try? await Task.sleep(for: .milliseconds(300)) }
                try? await Task.sleep(for: .milliseconds(500))
                if q.hasPrefix("ctx:"), var m = library.active { m.context = Int(q.dropFirst(4)); library.update(m); engineLog("test: context window set to \(q.dropFirst(4))"); continue }
                if q.hasPrefix("library:") {       // "library:2:question": the two most recent photos in the library, at full size, added the way the picker adds them
                    let parts = q.split(separator: ":", maxSplits: 2).map(String.init)
                    let opts = PHFetchOptions(); opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]; opts.fetchLimit = Int(parts[1]) ?? 1
                    let assets = PHAsset.fetchAssets(with: .image, options: opts)
                    for i in 0..<assets.count {
                        let asset = assets.object(at: i)
                        let ro = PHImageRequestOptions(); ro.isNetworkAccessAllowed = true; ro.deliveryMode = .highQualityFormat; ro.version = .current
                        let t0 = Date()
                        let d: Data? = await withCheckedContinuation { k in PHImageManager.default().requestImageDataAndOrientation(for: asset, options: ro) { data, _, _, _ in k.resume(returning: data) } }
                        engineLog("test: library photo \(asset.pixelWidth)x\(asset.pixelHeight), \((d?.count ?? 0) >> 10) KB, fetched in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s; " + MemoryGauge.describe())
                        if let d { await addImage(data: d) }
                        engineLog("test: after adding; " + MemoryGauge.describe())
                    }
                    let atts = pending; pending = []
                    engineLog("test: sending with \(atts.count) library photo(s)")
                    session.send(parts.count > 2 ? parts[2] : "What is in this photo?", attachments: atts)
                } else if q.hasPrefix("photo:") {
                    addImage(ChatView.testImage())
                    let atts = pending; pending = []
                    engineLog("test: sending with \(atts.count) photo(s)")
                    session.send(String(q.dropFirst(6)), attachments: atts)
                } else { session.send(q) }
                try? await Task.sleep(for: .milliseconds(500))
            }
            engineLog("test: follow-ups done")
        }
    }

    private func consumePending() {
        if let q = app.pendingAsk, ProcessInfo.processInfo.environment["GARTH_TESTIMAGE"] != nil {
            // test hook: attach a generated picture (three coloured shapes and the number 42)
            app.pendingAsk = nil
            addImage(ChatView.testImage())
            let atts = pending; pending = []
            session.send(q, attachments: atts)
            followUps()
            return
        }
        if let q = app.pendingAsk { app.pendingAsk = nil; session.send(q); followUps() }
        if let q = app.pendingDraft { app.pendingDraft = nil; draft = q }
        if let want = ProcessInfo.processInfo.environment["GARTH_SWITCH"]?.lowercased() {   // test hook: after the first reply, switch model and ask again
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                while session.generating { try? await Task.sleep(for: .milliseconds(200)) }
                guard let m = library.models.first(where: { $0.id.lowercased().contains(want) }) else { return }
                library.setActive(m.id)
                session.send("Hi")
            }
        }
        if app.pendingVoice { app.pendingVoice = false; showVoice = true }
    }

    // MARK: status

    @ViewBuilder private var statusBar: some View {
        if engine.state == .missingModel {
            Button { showModels = true } label: {
                Label("No model is on this iPhone yet. Tap to add one.", systemImage: "arrow.down.circle.fill")
                    .font(.footnote).frame(maxWidth: .infinity).padding(10)
                    .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            }.padding(.horizontal).padding(.top, 6)
        }
        if let e = session.error {
            HStack(alignment: .top) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(e).font(.footnote)
                Spacer()
                Button { session.error = nil } label: { Image(systemName: "xmark") }.foregroundStyle(.secondary)
            }.padding(10).background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal).padding(.top, 6)
        }
        if addingPhotos {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Adding photo…"); Spacer() }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 6)
        }
        if readingFile {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading scanned pages…"); Spacer() }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 6)
        }
        if session.generating, !session.phase.isEmpty {
            HStack(spacing: 8) {
                if let p = session.progress { ProgressView(value: p).frame(width: 90); Text("\(session.phase) \(Int(p * 100))%") }
                else { ProgressView().controlSize(.small); Text(session.phase) }
                Spacer()
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 6)
        }
    }

    // MARK: composer

    private var composer: some View {
        VStack(spacing: 8) {
            if !pending.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(pending) { a in
                            AttachmentChip(attachment: a) { pending.removeAll { $0.id == a.id }; if a.kind == .image { app.store.deleteImage(a.id) } }
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { requireVision { showPhotos = true } } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                    Button { requireVision { showCamera = true } } label: { Label("Take Photo", systemImage: "camera") }
                    Button { showFiles = true } label: { Label("PDF or Text File", systemImage: "doc.text") }
                    Button { if let s = UIPasteboard.general.string { draft += s } } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Menu {
                        ForEach(ideas, id: \.1) { idea in Button { draft = idea.1; focused = true } label: { Label(idea.1, systemImage: idea.0) } }
                    } label: { Label("Try asking", systemImage: "sparkles") }
                } label: {
                    Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).frame(width: 36, height: 36)
                        .background(Theme.bubble, in: Circle())
                }.accessibilityLabel("Add attachment")
                HStack(alignment: .bottom, spacing: 4) {
                    TextField(dictation.listening ? "Listening…" : "Ask Garth", text: $draft, axis: .vertical)
                        .lineLimit(1...6).focused($focused).padding(.vertical, 8).padding(.leading, 12)
                    Button {
                        if dictation.listening { dictation.stop() } else { typedBeforeDictation = draft.trimmingCharacters(in: .whitespaces); dictation.onSilence = nil; Task { await dictation.start() } }
                    } label: {
                        Image(systemName: dictation.listening ? "waveform.circle.fill" : "mic")
                            .font(.system(size: 18)).foregroundStyle(dictation.listening ? .red : .secondary)
                            .symbolEffect(.pulse, isActive: dictation.listening)
                            .frame(width: 34, height: 36)
                    }.accessibilityLabel(dictation.listening ? "Stop dictation" : "Dictate")
                }
                .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 20))
                if session.generating {
                    Button { session.stop() } label: {
                        Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Color.red.opacity(0.85), in: Circle())
                    }.accessibilityLabel("Stop")
                } else if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pending.isEmpty {
                    Button { showVoice = true } label: {
                        Image(systemName: "waveform").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Theme.gradient, in: Circle())
                    }.disabled(engine.state == .missingModel).accessibilityLabel("Voice mode")
                } else {
                    Button { submit() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Theme.gradient, in: Circle())
                    }.disabled(engine.state == .missingModel).accessibilityLabel("Send")
                }
            }
            HStack(spacing: 8) {
                // an unseen, zero-width chip holds the row's height, so the page does not shift when a model shows no chips
                Chip(icon: "brain", text: "Off", on: false).hidden().frame(width: 0).padding(.trailing, -8).accessibilityHidden(true)
                if library.active?.supportsThinking ?? true {
                    Menu {
                        Picker("Thinking", selection: $app.settings.think) { ForEach(ThinkMode.allCases) { Text($0.label).tag($0) } }
                    } label: { Chip(icon: "brain", text: app.settings.think.label, on: app.settings.think != .off) }
                    .accessibilityLabel("Thinking: \(app.settings.think.label)")
                }
                if let m = library.active, m.supportsTools, !ToolRegistry.specs(m.toggles(app.settings.tools)).isEmpty { Button { app.settings.toolsEnabled.toggle() } label: { Chip(icon: "wrench.and.screwdriver", text: "Tools", on: app.settings.toolsEnabled) } }
                if session.temporary { Chip(icon: "eye.slash", text: "Temporary", on: true) }
                if session.summarised { Chip(icon: "rectangle.compress.vertical", text: "Compacted", on: false).accessibilityLabel("Older messages compacted into a summary to fit the context window") }
                else if session.trimmedCount > 0 { Chip(icon: "scissors", text: "Trimmed", on: false).accessibilityLabel("Older messages trimmed from context") }
                Spacer()
                // context sits inside and memory outside, so memory does not move when a chat's first reply adds the context gauge
                if let s = session.messages.last(where: { $0.stats != nil })?.stats {
                    ContextGauge(used: s.contextUsed, size: s.contextSize)
                }
                if library.active?.kind == .gguf, engine.memoryMB > 0 || MemoryGauge.staged { MemoryGauge() }
            }
        }
        .padding(.horizontal).padding(.top, 8).padding(.bottom, 8)
        .background(.bar)
    }

    private func submit() {
        if dictation.listening { dictation.stop() }
        let text = draft, atts = pending
        draft = ""; pending = []; photoItems = []
        if app.settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        session.send(text, attachments: atts)
    }

    private func requireVision(_ go: () -> Void) {
        if let why = engine.photoBlocked(adding: pending.filter { $0.kind == .image }.count + 1) { notice = why; return }
        if engine.visionAvailable { go() } else { notice = "\(library.active?.name ?? "This model") cannot look at images. Pick a model with photo support, or add its vision file, in Models." }
    }

    /// The model name at the top of the chat: tap to switch among installed models.
    private var modelSwitcher: some View {
        Menu {
            Picker("Model", selection: Binding(get: { library.activeID ?? "" }, set: { library.setActive($0) })) {
                ForEach(library.models) { m in
                    Text(m.name).tag(m.id)
                }
            }
            Divider()
            Button("Manage Models…") { showModels = true }      // no icon: the system places it apart from the tick on the chosen model
        } label: {
            HStack(spacing: 4) {
                Text(library.active?.name ?? "No model").font(.headline).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }.foregroundStyle(.primary)
        }
        .tint(.primary)
        .disabled(app.anyGenerating)        // any reply, not just this chat's: switching unloads the model
        .accessibilityIdentifier("ModelSwitcher")
    }

    /// Things to try, limited to what the current model and the enabled tools can do.
    private var ideas: [(String, String)] {
        let m = library.active
        let t = m?.toggles(app.settings.tools) ?? app.settings.tools
        let tools = app.settings.toolsEnabled && (m?.supportsTools ?? true)
        var out: [(String, String)] = []
        if tools, t.calendar { out.append(("calendar", "What's on my calendar tomorrow?")) }
        if tools, t.reminders { out.append(("checklist", "Remind me to water the bonsai at 9am")) }
        if tools, t.imageGeneration { out.append(("paintbrush.pointed.fill", "Draw a watercolor bonsai at sunrise")) }
        if tools, t.photos, m?.hasVision ?? false { out.append(("photo.on.rectangle", "What's in my most recent photo?")) }
        if tools, t.math { out.append(("function", "What is 18% of 2,340?")) }
        out.append(("chevron.left.forwardslash.chevron.right", "Build a tiny HTML tip calculator"))
        out.append(("text.book.closed", "Explain ternary neural networks simply"))
        out.append(("pencil.line", "Rewrite this to sound friendlier: "))
        return out
    }

    // MARK: attachments

    private func addImage(_ image: UIImage) {
        // each photo is checked as it is added: several picked at once may not all fit
        if let why = engine.photoBlocked(adding: pending.filter { $0.kind == .image }.count + 1) { notice = why; return }
        guard let data = ImagePrep.jpeg(image) else { return }
        let a = Attachment(kind: .image, name: "Image")
        app.store.saveImage(data, id: a.id)
        pending.append(a)
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        addingPhotos = true                 // a photo kept in iCloud has to be fetched first, which can take a while
        defer { addingPhotos = false }
        for item in items {
            if let d = try? await item.loadTransferable(type: Data.self) { await addImage(data: d) }
            else { notice = "That photo could not be loaded." }
        }
        photoItems = []
    }

    /// Adds a photo from its file data, shrinking it off the main thread without ever decoding it at full size.
    private func addImage(data: Data) async {
        if let why = engine.photoBlocked(adding: pending.filter { $0.kind == .image }.count + 1) { notice = why; return }
        guard let small = await Task.detached(priority: .userInitiated, operation: { ImagePrep.jpeg(data: data) }).value else { notice = "That photo could not be read."; return }
        let a = Attachment(kind: .image, name: "Image")
        app.store.saveImage(small, id: a.id)
        pending.append(a)
    }

    private func addFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            // read now, while the file may be reached; shrunk like a library photo, never decoded at full size
            if let d = try? Data(contentsOf: url) { requireVision { Task { await addImage(data: d) } } }
            return
        }
        var text = ""
        var scanned: PDFDocument?
        if url.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: url) else { notice = "That PDF could not be opened."; return }
            for i in 0..<pdf.pageCount { text += (pdf.page(at: i)?.string ?? "") + "\n" }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 40 { scanned = pdf }
        } else {
            // Latin-1 accepts any bytes at all, so it is only believed when the result looks like text.
            let latin = (try? String(contentsOf: url, encoding: .isoLatin1)).flatMap { t in
                t.unicodeScalars.prefix(4000).filter { $0.value < 32 && !"\n\r\t".unicodeScalars.contains($0) }.count <= 4 ? t : nil
            }
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .utf16)) ?? latin ?? ""
            if text.isEmpty { notice = "That file is not text Garth can read."; return }
        }
        if let scanned {
            // A scanned PDF has no text layer: recognise the page images on device.
            let limit = 12
            let name = url.lastPathComponent + (scanned.pageCount > limit ? " (scanned, first \(limit) of \(scanned.pageCount) pages)" : " (scanned)")
            let pages = (0..<min(scanned.pageCount, limit)).compactMap { scanned.page(at: $0)?.thumbnail(of: CGSize(width: 1600, height: 2000), for: .mediaBox).cgImage }
            readingFile = true
            Task {
                let ocr = await Task.detached { TextRecognizer.recognize(pages) }.value
                readingFile = false
                finishDocument(text: ocr, name: name)
            }
            return
        }
        finishDocument(text: text, name: url.lastPathComponent)
    }

    private func finishDocument(text raw: String, name original: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = original
        guard !text.isEmpty else { notice = "No readable text was found in that file."; return }
        // Leave about half the context for the conversation; ~3.5 characters per token.
        let window = library.active.map { $0.kind == .apple ? AppleEngine.contextSize() : EngineService.shared.context(for: $0) } ?? 8192
        let budget = Int(Double(window) * 0.5 * 3.5)
        if text.count > budget {
            text = String(text.prefix(budget)) + "\n[…document truncated…]"
            name += " (first \(budget / 1000)K characters)"
            notice = "That document is longer than the context window, so only the beginning was attached. A larger context window, where this model's options offer one, fits more."
        }
        pending.append(Attachment(kind: .document, name: name, text: text))
    }
}

/// How full the context window is: a small ring and a percentage: green, orange when filling up, red when nearly full.
struct ContextGauge: View {
    let used: Int
    let size: Int
    @State private var detail = false

    var body: some View {
        let fraction = size > 0 ? min(1, Double(used) / Double(size)) : 0
        let tint: Color = fraction >= 0.9 ? .red : fraction >= 0.7 ? .orange : Theme.accent        // green, then orange from 70% full, red from 90%
        HStack(spacing: 5) {
            if size > 0 {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.22), lineWidth: 2.5)
                    Circle().trim(from: 0, to: fraction).stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)
                Text("\(Int((fraction * 100).rounded()))%")
            } else {
                Text(used >= 1000 ? String(format: "%.1fK", Double(used) / 1000) : "\(used)")     // Apple's model before it reports a window
            }
        }
        .font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(tint)
        .contentShape(Rectangle()).onTapGesture { detail = true }
        .popover(isPresented: $detail) {
            GaugeDetail(title: "Context window", rows: size > 0
                        ? [("Used", "\(used.formatted()) of \(size.formatted()) tokens"), ("Left", "\(max(0, size - used).formatted()) tokens")]
                        : [("Used", "\(used.formatted()) tokens")],
                        note: "How much of the conversation the model can still see. As it fills, the oldest messages leave the window; whether they are compacted into a summary first is set in Settings.")
        }
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
        .accessibilityLabel(size > 0 ? "Context \(Int((fraction * 100).rounded())) percent full, \(used) of \(size) tokens" : "\(used) tokens used")
    }
}

/// What a gauge's number is made of, shown when it is tapped.
struct GaugeDetail: View {
    let title: String
    let rows: [(String, String)]
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(rows, id: \.0) { r in
                HStack { Text(r.0).foregroundStyle(.secondary); Spacer(minLength: 16); Text(r.1).monospacedDigit() }.font(.footnote)
            }
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(width: 280)
        .presentationCompactAdaptation(.popover)
    }
}

/// How close the app is to the memory iOS allows it, read every two seconds. There are two limits and the gauge shows
/// the nearer one: the app's own memory, and the graphics memory that holds the model. iOS closes the app when either
/// runs out, so this is the warning that a reply or a longer chat may not finish. Green, orange when little is left, red when almost none.
struct MemoryGauge: View {
    private static let gpu = MTLCreateSystemDefaultDevice()

    struct Reading { var app: Double; var graphics: Double; var fraction: Double { max(app, graphics) } }
    @State private var detail = false

    private static func rows() -> [(String, String)] {
        let used = footprintMB(), left = Int(os_proc_available_memory() >> 20)
        let cap = Int((gpu?.recommendedMaxWorkingSetSize ?? 0) >> 20)
        var out: [(String, String)] = []
        if cap > 0 { out.append(("Model (graphics)", "\(graphicsMB().formatted()) of \(cap.formatted()) MB")) }
        if left > 0 { out.append(("App", "\(used.formatted()) of \((used + left).formatted()) MB")) }
        return out
    }

    /// Nil where the system does not say (the simulator).
    static func reading() -> Reading? {
        if let mock = ProcessInfo.processInfo.environment["GARTH_MOCK_MEM"].flatMap({ Double($0) }) { return Reading(app: mock / 100, graphics: 0) }   // test hook: percent in use
        let free = Double(os_proc_available_memory()), used = Double(footprintMB()) * 1_048_576
        guard free > 0, used > 0 else { return nil }
        let cap = Double(gpu?.recommendedMaxWorkingSetSize ?? 0)
        return Reading(app: used / (used + free), graphics: cap > 0 ? min(1, Double(gpu?.currentAllocatedSize ?? 0) / cap) : 0)
    }

    /// Test hook GARTH_MOCK_MEM: a staged reading, also shown with the mock engine (store screenshots).
    static let staged = ProcessInfo.processInfo.environment["GARTH_MOCK_MEM"] != nil

    /// Graphics memory this app holds now, in MB. 0 where the system does not say.
    static func graphicsMB() -> Int { Int((gpu?.currentAllocatedSize ?? 0) >> 20) }

    static func describe() -> String {
        guard let r = reading() else { return "memory: no reading" }
        return String(format: "memory: app %.0f%% (%d MB left), graphics %.0f%% (%d of %d MB)", r.app * 100, Int(os_proc_available_memory() >> 20),
                      r.graphics * 100, (gpu?.currentAllocatedSize ?? 0) >> 20, Int((gpu?.recommendedMaxWorkingSetSize ?? 0) >> 20))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            if let r = MemoryGauge.reading() {
                let percent = Int((r.fraction * 100).rounded())
                let tint: Color = r.fraction >= 0.93 ? .red : r.fraction >= 0.8 ? .orange : Theme.accent     // green, then orange from 80% in use, red from 93%
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                    Text("\(percent)%")
                }
                .font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(tint)
                .contentShape(Rectangle()).onTapGesture { detail = true }
                .popover(isPresented: $detail) {
                    GaugeDetail(title: "Memory", rows: MemoryGauge.rows(),
                                note: "iOS limits both. The gauge shows whichever is nearer its limit. It is set by the model and its context window, not by how long the chat is.")
                }
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
                .accessibilityLabel("Memory \(percent) percent in use")
            }
        }
    }
}

struct Chip: View {
    let icon: String; let text: String; let on: Bool
    var body: some View {
        Label(text, systemImage: icon).font(.caption).labelStyle(.titleAndIcon)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(on ? Theme.accent : .secondary)
            .background((on ? Theme.accent.opacity(0.14) : Color(.tertiarySystemFill)), in: Capsule())
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var remove: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            if attachment.kind == .image, let d = ChatStore.shared.imageData(attachment.id), let img = UIImage(data: d) {
                Image(uiImage: img).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "doc.text.fill").foregroundStyle(Theme.accent)
                Text(attachment.name).font(.caption).lineLimit(1).frame(maxWidth: 160)
            }
            if let remove { Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) } }
        }
        .padding(6).background(Theme.bubble, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The start of a chat: the mark and the persona's name. Suggestions live under "Try asking" in the + menu.
struct EmptyChat: View {
    let persona: Persona
    var body: some View {
        VStack(spacing: 18) {
            Group {
                if persona.id == Persona.defaults[0].id {
                    GarthMark(size: 132)
                } else {
                    ZStack {
                        Circle().fill(Theme.gradient).frame(width: 84, height: 84)
                        Image(systemName: persona.symbol).font(.system(size: 36, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            }.padding(.top, 110)
            Text(persona.name).font(.title2.bold())
        }.frame(maxWidth: .infinity)
    }
}

struct MessageRow: View {
    let message: Message
    @ObservedObject var session: ChatSession
    let isLast: Bool
    var onEdit: (Message) -> Void = { _ in }
    let openImage: (UUID) -> Void
    @EnvironmentObject var app: AppModel
    @State private var showThinking = false
    @State private var showResult = false

    var streaming: Bool { session.streamingID == message.id }

    var body: some View {
        switch message.role {
        case .user: user
        case .assistant: assistant
        case .tool: tool
        }
    }

    private var user: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                HStack { ForEach(message.attachments) { a in
                    if a.kind == .image { StoredImage(id: a.id, height: 130).onTapGesture { openImage(a.id) } } else { AttachmentChip(attachment: a) }
                } }
            }
            if !message.content.isEmpty {
                Text(message.content).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .foregroundStyle(.white).background(Theme.gradient, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44)
        .contextMenu {
            Button { UIPasteboard.general.string = message.content } label: { Label("Copy", systemImage: "doc.on.doc") }
            if !session.generating, message.id == session.messages.last(where: { $0.role == .user })?.id {
                Button { onEdit(message) } label: { Label("Edit and Resend", systemImage: "pencil") }
            }
        }
    }

    private var assistant: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.reasoning.isEmpty {
                let live = streaming && message.content.isEmpty && message.toolCalls.isEmpty
                DisclosureGroup(isExpanded: Binding(get: { showThinking || live }, set: { showThinking = $0 })) {
                    Text(message.reasoning).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                } label: {
                    Label(live ? "Thinking…" : "Thought process", systemImage: "brain").font(.footnote).foregroundStyle(.secondary)
                }
                .tint(.secondary)
            }
            if !message.content.isEmpty { MarkdownView(text: message.content).equatable() }
            else if streaming && message.reasoning.isEmpty && message.toolCalls.isEmpty { TypingDots() }
            ForEach(Array(message.toolCalls.enumerated()), id: \.offset) { _, c in
                Label(ToolRegistry.label(c.name).replacingOccurrences(of: "…", with: ""), systemImage: ToolRegistry.symbol(c.name))
                    .font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                    .foregroundStyle(Theme.accent).background(Theme.accent.opacity(0.12), in: Capsule())
            }
            if !streaming, !message.content.isEmpty {
                HStack(spacing: 18) {
                    Button { UIPasteboard.general.string = message.content } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("Copy reply")
                    Button {
                        if Speaker.shared.speaking { Speaker.shared.stop() } else { Speaker.shared.speak(message.content, settings: app.settings) }
                    } label: { Image(systemName: "speaker.wave.2") }.accessibilityLabel("Read aloud")
                    ShareLink(item: message.content) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share reply")
                    if isLast && !session.generating { Button { session.regenerate() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Regenerate") }
                    if let s = message.stats, s.tokens > 0 {
                        Text(s.tokensPerSecond > 0 ? String(format: "%.1f tok/s · %d tokens", s.tokensPerSecond, s.tokens) : "\(s.tokens) tokens").font(.caption2.monospacedDigit())
                    }
                }
                .font(.footnote).foregroundStyle(.tertiary).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tool: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(message.imageIDs, id: \.self) { id in
                StoredImage(id: id, height: 240).onTapGesture { openImage(id) }
            }
            DisclosureGroup(isExpanded: $showResult) {
                Text(message.content.trimmingCharacters(in: .whitespacesAndNewlines)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            } label: {
                Label(message.failed ? "Could not complete" : "Result", systemImage: message.failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.caption).foregroundStyle(message.failed ? .orange : .secondary)
            }.tint(.secondary)
        }
    }
}

enum TextRecognizer {
    /// On-device OCR (Vision) for scanned pages.
    static func recognize(_ pages: [CGImage]) -> String {
        var out: [String] = []
        for (i, page) in pages.enumerated() {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: page).perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            if !lines.isEmpty { out.append("[Page \(i + 1)]\n" + lines.joined(separator: "\n")) }
        }
        return out.joined(separator: "\n\n")
    }
}

struct TypingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Theme.accent).frame(width: 7, height: 7).opacity(on ? 1 : 0.25)
                    .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.2), value: on)
            }
        }.padding(.vertical, 8).onAppear { on = true }
    }
}

struct StoredImage: View {
    let id: UUID
    let height: CGFloat
    var body: some View {
        if let d = ChatStore.shared.imageData(id), let img = UIImage(data: d) {
            Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: height).clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            RoundedRectangle(cornerRadius: 14).fill(Theme.bubble).frame(width: 120, height: 90)
                .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
    }
}

struct ViewerImage: Identifiable { let id: UUID }

struct ImageViewer: View {
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var saved: String?
    var image: UIImage? { ChatStore.shared.imageData(id).flatMap(UIImage.init(data:)) }
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let image {
                        Button {
                            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                                guard status == .authorized || status == .limited else { DispatchQueue.main.async { saved = "Allow adding photos in Settings." }; return }
                                PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.creationRequestForAsset(from: image) }) { ok, _ in
                                    DispatchQueue.main.async { saved = ok ? "Saved to Photos" : "Could not save" }
                                }
                            }
                        } label: { Image(systemName: "square.and.arrow.down") }
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("Image", image: Image(uiImage: image)))
                    }
                }
            }
            .overlay(alignment: .bottom) { if let saved { Text(saved).font(.footnote).padding(10).background(.thinMaterial, in: Capsule()).padding() } }
            .toolbarBackground(.black, for: .navigationBar).toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
