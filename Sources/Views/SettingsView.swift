import SwiftUI
import AVFoundation

struct SettingsView: View {
    @ObservedObject var library = ModelLibrary.shared
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine = EngineService.shared
    @ObservedObject private var downloads = Downloader.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showModels = false
    @State private var newMemory = ""
    @State private var editing: Persona?
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showModels = true } label: {
                        HStack {
                            Label(library.active?.name ?? "No model", systemImage: "square.stack.3d.up.fill").labelStyle(RowLabelStyle())
                            Spacer()
                            Text(stateText).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }.foregroundStyle(.primary)
                    Picker("Context window", selection: $app.settings.contextSize) {
                        Text("4K tokens").tag(4096); Text("8K tokens").tag(8192); Text("16K tokens").tag(16384)
                    }
                    if engine.memoryMB > 0 { LabeledContent("Memory in use", value: "\(engine.memoryMB) MB of 6,144 MB") }
                    if engine.state == .ready && !EngineService.mock { Button("Unload model from memory") { engine.unload() }.disabled(app.anyGenerating) }
                } header: { Text("Model") } footer: {
                    Text("A larger window remembers more of the conversation and fits bigger documents, and uses more memory. 16K stores the attention cache in a compact 4-bit form to save memory. If iOS closes the app mid-reply, choose a smaller window. Changing the window reloads the model on the next message.")
                }

                Section {
                    Picker("Thinking", selection: $app.settings.think) { ForEach(ThinkMode.allCases) { Text($0.label).tag($0) } }
                    VStack(alignment: .leading) {
                        Text("Creativity: \(app.settings.sampling.temperature, specifier: "%.2f")")
                        Slider(value: $app.settings.sampling.temperature, in: 0...1.5, step: 0.05)
                    }
                    Picker("Max reply length", selection: $app.settings.sampling.maxTokens) {
                        Text("Short (512)").tag(512); Text("Medium (1024)").tag(1024); Text("Long (2048)").tag(2048); Text("Very long (4096)").tag(4096)
                    }
                } header: { Text("Replies") } footer: {
                    Text("Thinking lets the model reason before answering. It is more accurate on hard questions and slower: the model writes about 10 tokens per second.")
                }

                Section {
                    Toggle(isOn: $app.settings.tools.calendar) { Label("Calendar", systemImage: "calendar") }
                    Toggle(isOn: $app.settings.tools.reminders) { Label("Reminders", systemImage: "checklist") }
                    Toggle(isOn: $app.settings.tools.contacts) { Label("Contacts", systemImage: "person.crop.circle") }
                    Toggle(isOn: $app.settings.tools.photos) { Label("Recent photos", systemImage: "photo.on.rectangle") }
                    Toggle(isOn: $app.settings.tools.location) { Label("Location", systemImage: "location.fill") }
                    Toggle(isOn: $app.settings.tools.imageGeneration) { Label("Image generation", systemImage: "paintbrush.pointed.fill") }
                    Toggle(isOn: $app.settings.tools.memory) { Label("Memory", systemImage: "brain") }
                    Toggle(isOn: $app.settings.tools.math) { Label("Calculator, units and dates", systemImage: "function") }
                    Toggle(isOn: $app.settings.tools.chatSearch) { Label("Search past chats", systemImage: "text.magnifyingglass") }
                    if ToolRegistry.homeAndHealthAvailable {
                        Toggle(isOn: $app.settings.tools.home) { Label("Home devices", systemImage: "house.fill") }
                        Toggle(isOn: $app.settings.tools.health) { Label("Health and activity", systemImage: "heart.fill") }
                    }
                    Toggle(isOn: $app.settings.tools.alarms) { Label("Alarms and timers", systemImage: "alarm.fill") }
                    Toggle(isOn: $app.settings.tools.shortcuts) { Label("Run Shortcuts", systemImage: "square.2.layers.3d") }
                    Toggle(isOn: $app.settings.tools.messages) { Label("Message and email drafts", systemImage: "square.and.pencil") }
                    Toggle(isOn: $app.settings.tools.music) { Label("Music", systemImage: "music.note") }
                    Toggle(isOn: $app.settings.tools.device) { Label("iPhone status and clipboard", systemImage: "iphone") }
                    Toggle(isOn: $app.settings.tools.web) { Label("Web search, pages and weather", systemImage: "globe") }
                } header: { Text("Tools Garth may use") } footer: {
                    Text("Switch tools on or off for a reply with the Tools button under the message box. Everything runs on this iPhone except the web tools, which send your search terms and page requests to the internet (DuckDuckGo, Open-Meteo and the sites you ask for). iOS asks for permission the first time each app is used. Each tool you switch on adds a little to what the model reads at the start of a chat, so turn off the ones you never use. Image generation uses Apple's Image Playground and needs Apple Intelligence. Changing tools makes the next chat take a little longer to start.")
                }

                if app.settings.tools.memory {
                    Section {
                        ForEach(app.memories, id: \.self) { Text($0) }.onDelete { app.memories.remove(atOffsets: $0) }
                        HStack {
                            TextField("Add something to remember", text: $newMemory)
                            Button("Add") { let m = newMemory.trimmingCharacters(in: .whitespaces); if !m.isEmpty, !app.memories.contains(m) { app.memories.append(m) }; newMemory = "" }.disabled(newMemory.isEmpty)
                        }
                    } header: { Text("Memory") } footer: { Text("Shared with every chat. You can also say \"remember that…\" in a conversation.") }
                }

                Section("Voice") {
                    Toggle("Speak replies aloud", isOn: $app.settings.autoSpeak)
                    Picker("Voice", selection: $app.settings.voiceID) {
                        Text("Best available").tag(String?.none)
                        ForEach(Speaker.voices(), id: \.identifier) { v in
                            Text("\(v.name)\(v.quality == .premium ? " (Premium)" : v.quality == .enhanced ? " (Enhanced)" : "")").tag(String?.some(v.identifier))
                        }
                    }
                    VStack(alignment: .leading) { Text("Speed"); Slider(value: $app.settings.speechRate, in: 0.35...0.65) }
                }

                Section {
                    ForEach(app.personas) { p in
                        Button { editing = p } label: {
                            HStack {
                                Label(p.name, systemImage: p.symbol)
                                Spacer()
                                if p.id == app.settings.defaultPersona { Text("Default").font(.caption).foregroundStyle(.secondary) }
                            }
                        }.foregroundStyle(.primary)
                    }
                    Button { editing = Persona(name: "", symbol: "sparkles", prompt: "") } label: { Label("New persona", systemImage: "plus").labelStyle(RowLabelStyle()) }
                } header: { Text("Personas") } footer: { Text("A persona is a standing instruction. To start a chat with one, touch and hold New chat in the chat list. Tap a persona here to edit it or make it the default.") }

                Section {
                    Toggle("Haptics", isOn: $app.settings.haptics)
                    LabeledContent("Chat titles") {
                        Label(titlesText, systemImage: Titler.shared.ready ? "checkmark.circle" : "exclamationmark.triangle.fill")
                            .foregroundStyle(Titler.shared.ready ? Color.secondary : .orange)
                    }
                    if !Titler.shared.ready, downloads.progress[Titler.file] == nil, !downloads.verifying.contains(Titler.file) {
                        if let e = downloads.errors[Titler.file] { Text(e).font(.footnote).foregroundStyle(.secondary) }
                        Button("Download titling model (\(ModelRef.sizeText(Titler.bytes)))") { Titler.shared.fetchIfNeeded() }
                    }
                    Button("Delete all chats", role: .destructive) { confirmDelete = true }
                    TextField("Model fixes list (optional https link)", text: Binding(get: { app.settings.profilesURL ?? "" }, set: { app.settings.profilesURL = $0.isEmpty ? nil : $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).font(.footnote)
                        .onSubmit { if let u = app.settings.profilesURL { Task { await library.loadRemoteProfiles(from: u) } } }
                } header: { Text("General") } footer: {
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                        .frame(maxWidth: .infinity).padding(.top, 12)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showModels) { ModelsView() }
            .sheet(item: $editing) { PersonaEditor(persona: $0) }
            .confirmationDialog("Delete every chat on this iPhone?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete all chats", role: .destructive) { for c in app.chats { app.delete(c) } }
            }
        }
        .tint(Theme.accent)
    }

    /// Chats are named by a small model of their own; until it has downloaded they keep their first words.
    private var titlesText: String {
        if Titler.shared.ready { return Titler.name }
        if let p = downloads.progress[Titler.file] { return "Downloading \(Int(p * 100))%" }
        if downloads.verifying.contains(Titler.file) { return "Checking download" }
        return "Off: model not downloaded"
    }

    private var stateText: String {
        switch engine.state {
        case .missingModel: return "Not installed"
        case .idle: return "Installed"
        case .loading: return "Loading…"
        case .ready: return EngineService.mock ? "Demo engine" : "Ready"
        case .failed: return "Error"
        }
    }
}

struct PersonaEditor: View {
    @State var persona: Persona
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    private let symbols = ["sparkles", "leaf.fill", "bolt.fill", "book.fill", "pencil.line", "globe", "graduationcap.fill", "heart.fill", "briefcase.fill", "fork.knife", "figure.run", "music.note", "gamecontroller.fill", "stethoscope", "hammer.fill", "theatermasks.fill"]

    var exists: Bool { app.personas.contains { $0.id == persona.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Name", text: $persona.name).disabled(persona.builtIn) }
                if !persona.builtIn {
                    Section("Icon") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 12) {
                            ForEach(symbols, id: \.self) { s in
                                Image(systemName: s).frame(width: 34, height: 34)
                                    .foregroundStyle(persona.symbol == s ? .white : .primary)
                                    .background(persona.symbol == s ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color.clear), in: Circle())
                                    .onTapGesture { persona.symbol = s }
                            }
                        }
                    }
                }
                Section("Instructions") {
                    TextEditor(text: $persona.prompt).frame(minHeight: 170).disabled(persona.builtIn)
                }
                Section {
                    if exists {
                        Button("Use for new chats") { app.settings.defaultPersona = persona.id; dismiss() }.disabled(app.settings.defaultPersona == persona.id)
                        if !persona.builtIn {
                            Button("Delete persona", role: .destructive) {
                                app.personas.removeAll { $0.id == persona.id }
                                if app.settings.defaultPersona == persona.id { app.settings.defaultPersona = Persona.defaults[0].id }
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle(exists ? persona.name : "New persona").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                if !persona.builtIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            if let i = app.personas.firstIndex(where: { $0.id == persona.id }) { app.personas[i] = persona } else { app.personas.append(persona) }
                            dismiss()
                        }.disabled(persona.name.trimmingCharacters(in: .whitespaces).isEmpty || persona.prompt.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}
