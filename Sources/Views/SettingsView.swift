import SwiftUI
import AVFoundation

struct SettingsView: View {
    @ObservedObject var library = ModelLibrary.shared
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine = EngineService.shared
    @ObservedObject private var downloads = Downloader.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showModels = false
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
                    if engine.memoryMB > 0 {
                        // the limit is asked of this iPhone, not assumed: what the app holds plus what iOS will still grant it
                        let left = Int(os_proc_available_memory() >> 20)
                        LabeledContent("Memory in use", value: left > 0 ? "\(engine.memoryMB.formatted()) MB of \((engine.memoryMB + left).formatted()) MB" : "\(engine.memoryMB.formatted()) MB")
                    }
                    if engine.state == .ready && !EngineService.mock { Button("Unload model from memory") { engine.unload() }.disabled(app.anyGenerating) }
                } header: { Text("Model") } footer: {
                    Text("Temperature and context window are set for each model: open Models and tap a model's options button.")
                }

                Section {
                    Toggle("Auto-compact", isOn: $app.settings.autoCompact)
                    NavigationLink { InstructionsView() } label: {
                        LabeledContent("Instructions", value: app.settings.instructions == nil ? "Standard" : "Your own")
                    }
                    NavigationLink { ToolsSettingsView() } label: {
                        LabeledContent("Tools", value: "\(ToolsSettingsView.count(app.settings.tools).on) of \(ToolsSettingsView.count(app.settings.tools).all) on")
                    }
                    NavigationLink { MemorySettingsView() } label: {
                        LabeledContent("Memories", value: !app.settings.tools.memory ? "Off" : app.memories.isEmpty ? "Nothing saved" : "\(app.memories.count) saved")
                    }
                    Picker("Max reply length", selection: $app.settings.maxTokens) {
                        Text("Short (512)").tag(512); Text("Medium (1024)").tag(1024); Text("Long (2048)").tag(2048); Text("Very long (4096)").tag(4096)
                    }
                    LabeledContent("Chat titles") {
                        // a plain row, not a Label: inside a form row a Label's content grew to fill the screen
                        HStack(spacing: 6) {
                            if !Titler.shared.ready { Image(systemName: "exclamationmark.triangle.fill") }
                            Text(titlesText)
                        }
                        .foregroundStyle(Titler.shared.ready ? Color.secondary : .orange)
                    }
                    if !Titler.shared.ready, downloads.progress[Titler.file] == nil, !downloads.verifying.contains(Titler.file) {
                        if let e = downloads.errors[Titler.file] { Text(e).font(.footnote).foregroundStyle(.secondary) }
                        Button("Download titling model (\(ModelRef.sizeText(Titler.bytes)))") { Titler.shared.fetchIfNeeded() }
                    }
                    Button("Delete all chats", role: .destructive) { confirmDelete = true }
                } header: { Text("Chats") } footer: {
                    Text("Auto-compact: when a chat nearly fills the model's context window, the model summarises the older messages before they leave it. Off, they are simply dropped.")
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
                    Toggle("Haptics", isOn: $app.settings.haptics)
                    Link("Privacy policy", destination: URL(string: "https://davidlaporte.org/garth/privacy/")!)
                    Link("Support", destination: URL(string: "https://davidlaporte.org/garth/support/")!)
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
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

/// What Garth is told about how to behave, in every chat.
struct InstructionsView: View {
    @EnvironmentObject var app: AppModel
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).frame(minHeight: 220)
            } footer: {
                Text("Garth reads this at the start of every chat: who it is and how it should answer. The date, your time zone and anything you asked it to remember are added for you. A change applies from the next new chat.")
            }
            Section {
                Button("Restore the standard instructions") { text = AppSettings.defaultInstructions }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines) == AppSettings.defaultInstructions)
            }
        }
        .navigationTitle("Instructions").navigationBarTitleDisplayMode(.inline)
        .onAppear { text = app.settings.instructions ?? AppSettings.defaultInstructions }
        .onDisappear {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            app.settings.instructions = t.isEmpty || t == AppSettings.defaultInstructions ? nil : t
        }
    }
}

struct AcknowledgementsView: View {
    private static let mit = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated \
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation \
    the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and \
    to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of \
    the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO \
    THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF \
    CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS \
    IN THE SOFTWARE.
    """

    var body: some View {
        List {
            Section("Models") {
                Text("Created using Bonsai by Prism ML. Ternary Bonsai 2.5 27B is copyright Prism ML, Inc. and is built from Qwen3.8-27B, copyright Alibaba Cloud. Both are available under the Apache License 2.0.")
                Text("Chat titles are written by SmolLM2 360M Instruct, by Hugging Face, available under the Apache License 2.0.")
                Text("Other models you download come from their publishers on Hugging Face under their own licences, shown on each model's page there.")
            }
            Section("Software") {
                Text("llama.cpp. Copyright (c) 2023-2026 The ggml authors. MIT License.")
                Text("JSON for Modern C++. Copyright (c) 2013-2025 Niels Lohmann. MIT License.")
                Text(AcknowledgementsView.mit).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Link("Apache License 2.0", destination: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
            }
        }
        .font(.footnote)
        .navigationTitle("Acknowledgements").navigationBarTitleDisplayMode(.inline)
    }
}

/// What the tool switches mean, kept out of the Settings list itself.
struct ToolsInfoView: View {
    @Environment(\.dismiss) private var dismiss
    private let points: [(String, String)] = [
        ("wrench.and.screwdriver", "Switch tools on or off for a reply with the Tools button under the message box."),
        ("iphone", "Everything runs on this iPhone except the web tools, which send your search terms and page requests to the internet (DuckDuckGo, Open-Meteo and the sites you ask for)."),
        ("hand.raised", "iOS asks for permission the first time each app is used."),
        ("text.alignleft", "Each tool you switch on adds a little to what the model reads at the start of a chat, so turn off the ones you never use. Changing tools makes the next chat take a little longer to start."),
        ("photo", "Image generation uses Apple's Image Playground and needs Apple Intelligence."),
    ]
    var body: some View {
        NavigationStack {
            List(points, id: \.1) { p in
                Label(p.1, systemImage: p.0).font(.subheadline)
            }
            .navigationTitle("About tools").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .tint(Theme.accent)
    }
}


/// The tools Garth may use, grouped by what they touch.
struct ToolsSettingsView: View {
    @EnvironmentObject var app: AppModel
    @State private var showInfo = false

    /// How many tools are switched on, of those this build offers.
    static func count(_ t: ToolToggles) -> (on: Int, all: Int) {
        var all = [t.calendar, t.reminders, t.contacts, t.photos, t.location, t.memory, t.chatSearch, t.alarms, t.shortcuts, t.messages, t.music, t.device, t.web, t.math, t.imageGeneration]
        if ToolRegistry.homeAndHealthAvailable { all += [t.home, t.health] }
        return (all.filter { $0 }.count, all.count)
    }

    var body: some View {
        Form {
            Section("Your information") {
                Toggle(isOn: $app.settings.tools.calendar) { Label("Calendar", systemImage: "calendar") }
                Toggle(isOn: $app.settings.tools.reminders) { Label("Reminders", systemImage: "checklist") }
                Toggle(isOn: $app.settings.tools.contacts) { Label("Contacts", systemImage: "person.crop.circle") }
                Toggle(isOn: $app.settings.tools.photos) { Label("Recent photos", systemImage: "photo.on.rectangle") }
                Toggle(isOn: $app.settings.tools.location) { Label("Location", systemImage: "location.fill") }
                if ToolRegistry.homeAndHealthAvailable { Toggle(isOn: $app.settings.tools.health) { Label("Health and activity", systemImage: "heart.fill") } }
            }
            Section("What Garth remembers") {
                Toggle(isOn: $app.settings.tools.memory) { Label("Memories", systemImage: "brain") }
                Toggle(isOn: $app.settings.tools.chatSearch) { Label("Search past chats", systemImage: "text.magnifyingglass") }
            }
            Section("Actions on this iPhone") {
                Toggle(isOn: $app.settings.tools.alarms) { Label("Alarms and timers", systemImage: "alarm.fill") }
                Toggle(isOn: $app.settings.tools.messages) { Label("Message and email drafts", systemImage: "square.and.pencil") }
                Toggle(isOn: $app.settings.tools.music) { Label("Music", systemImage: "music.note") }
                Toggle(isOn: $app.settings.tools.shortcuts) { Label("Run Shortcuts", systemImage: "square.2.layers.3d") }
                if ToolRegistry.homeAndHealthAvailable { Toggle(isOn: $app.settings.tools.home) { Label("Home devices", systemImage: "house.fill") } }
                Toggle(isOn: $app.settings.tools.device) { Label("iPhone status and clipboard", systemImage: "iphone") }
            }
            Section {
                Toggle(isOn: $app.settings.tools.web) { Label("Web search, pages and weather", systemImage: "globe") }
                Toggle(isOn: $app.settings.tools.math) { Label("Calculator, units and dates", systemImage: "function") }
                Toggle(isOn: $app.settings.tools.imageGeneration) { Label("Image generation", systemImage: "paintbrush.pointed.fill") }
            } header: { Text("Knowledge and creation") } footer: {
                HStack(spacing: 4) {
                    Text("Only the web tools use the internet.")
                    Button("About tools") { showInfo = true }.font(.footnote)
                }
            }
        }
        .navigationTitle("Tools").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showInfo) { ToolsInfoView() }
    }
}


/// What Garth has been asked to remember, shared with every chat.
struct MemorySettingsView: View {
    @EnvironmentObject var app: AppModel
    @State private var newMemory = ""

    var body: some View {
        Form {
            if !app.settings.tools.memory {
                Section { Text("Memories are turned off in Tools, so Garth is not using these.").font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                ForEach(app.memories, id: \.self) { Text($0) }.onDelete { app.memories.remove(atOffsets: $0) }
                HStack {
                    TextField("Add something to remember", text: $newMemory)
                    Button("Add") { let m = newMemory.trimmingCharacters(in: .whitespaces); if !m.isEmpty, !app.memories.contains(m) { app.memories.append(m) }; newMemory = "" }
                        .disabled(newMemory.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: { Text("Shared with every chat. You can also say \"remember that…\" in a conversation. Swipe a line to remove it.") }
        }
        .navigationTitle("Memories").navigationBarTitleDisplayMode(.inline)
    }
}
