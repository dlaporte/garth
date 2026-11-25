import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @State private var path: [ConversationMeta] = []
    @State private var search = ""
    @State private var renaming: ConversationMeta?
    @State private var renameText = ""
    @State private var showSettings = ProcessInfo.processInfo.environment["QWENSAI_SCREEN"] == "settings"

    var filtered: [ConversationMeta] {
        let all = app.sortedChats.filter { !$0.preview.isEmpty || $0.id == path.last?.id }
        guard !search.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.preview.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                let pinned = filtered.filter(\.pinned), rest = filtered.filter { !$0.pinned }
                if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { row($0) } } }
                Section(pinned.isEmpty ? "" : "Recent") { ForEach(rest) { row($0) } }
            }
            .overlay {
                if filtered.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "No chats yet" : "No matches", systemImage: "leaf",
                                           description: Text(search.isEmpty ? "Start a conversation with the button below." : "Try a different search."))
                }
            }
            .searchable(text: $search, prompt: "Search chats")
            .navigationTitle("Qwensai")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings") }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(app.personas) { p in Button { open(app.newChat(persona: p.id)) } label: { Label(p.name, systemImage: p.symbol) } }
                    } label: { Image(systemName: "square.and.pencil") } primaryAction: { open(app.newChat()) }.accessibilityLabel("New chat")
                }
            }
            .navigationDestination(for: ConversationMeta.self) { meta in
                ChatView(session: app.session(for: meta)).id(meta.id)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { if let r = renaming { app.rename(r, to: renameText) } }
            }
        }
        .tint(Theme.accent)
        .onAppear { if path.isEmpty { app.deleteEmptyChats(); open(app.newChat()) } }
        .onReceive(NotificationCenter.default.publisher(for: .qwensaiNewChat)) { _ in open(app.newChat()) }
        .onChange(of: app.pendingAsk) { _, q in if q != nil { open(app.newChat()) } }
        .onChange(of: app.pendingVoice) { _, v in if v && path.isEmpty { open(app.newChat()) } }
    }

    private func open(_ meta: ConversationMeta) { path = [meta] }

    private func row(_ meta: ConversationMeta) -> some View {
        NavigationLink(value: meta) {
            HStack(spacing: 12) {
                Image(systemName: app.persona(meta.personaID).symbol).foregroundStyle(.white).font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34).background(Theme.gradient, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(meta.title).font(.headline).lineLimit(1)
                        Spacer()
                        Text(meta.updated, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
                    }
                    Text(meta.preview.isEmpty ? "Empty chat" : meta.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }.padding(.vertical, 3)
        }
        .contextMenu {
            Button { renameText = meta.title; renaming = meta } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { app.delete(meta) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) { Button(role: .destructive) { app.delete(meta) } label: { Label("Delete", systemImage: "trash") } }
        .swipeActions(edge: .leading) {
            Button { var m = meta; m.pinned.toggle(); app.update(m); app.session(for: m).meta.pinned = m.pinned } label: { Label(meta.pinned ? "Unpin" : "Pin", systemImage: "pin") }.tint(.orange)
        }
    }
}
