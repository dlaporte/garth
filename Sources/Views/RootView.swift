import SwiftUI

/// The chat is the home screen. History, search and settings live in a drawer that slides in from the left.
struct RootView: View {
    @EnvironmentObject var app: AppModel
    @State private var current: ConversationMeta?
    @State private var drawerOpen = ProcessInfo.processInfo.environment["GARTH_SCREEN"] == "drawer"
    @State private var drag: CGFloat = 0
    @State private var showSettings = ProcessInfo.processInfo.environment["GARTH_SCREEN"] == "settings"
    @State private var showModels = ["models", "discover"].contains(ProcessInfo.processInfo.environment["GARTH_SCREEN"] ?? "")

    var body: some View {
        GeometryReader { geo in
            let width = min(340, geo.size.width * 0.86)
            let shown = max(0, min(1, (drawerOpen ? 1 : 0) + drag / width))
            ZStack(alignment: .leading) {
                NavigationStack {
                    if let meta = current {
                        ChatView(session: app.session(for: meta), onMenu: { setDrawer(true) })
                            .id(meta.id)
                    }
                }
                .accessibilityHidden(drawerOpen)

                // leading-edge strip: swipe right to open the drawer
                Color.clear.frame(width: 16).contentShape(Rectangle()).padding(.top, 110).padding(.bottom, 130)
                    .gesture(dragGesture(width: width)).allowsHitTesting(!drawerOpen)

                Color.black.opacity(0.38 * shown).ignoresSafeArea()
                    .allowsHitTesting(drawerOpen)
                    .onTapGesture { setDrawer(false) }
                    .gesture(dragGesture(width: width))
                    .accessibilityHidden(true)

                Sidebar(current: current?.id, select: { open($0) }, newChat: { open(app.newChat(persona: $0)) },
                        newTemporary: { let m = app.newChat(); app.session(for: m).temporary = true; open(m) },
                        settings: { showSettings = true })
                    .frame(width: width)
                    .background(Color(.systemBackground).ignoresSafeArea())
                    .offset(x: -width * (1 - shown))
                    .accessibilityHidden(!drawerOpen)
            }
        }
        .tint(Theme.accent)
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showModels) { ModelsView() }
        .onAppear { if current == nil { let m = app.newChat(); current = m; app.deleteEmptyChats(except: m.id) } }
        .onReceive(NotificationCenter.default.publisher(for: .garthNewChat)) { _ in open(app.newChat()) }
        .onChange(of: app.pendingAsk) { _, q in if q != nil { open(app.newChat()) } }
        .onChange(of: app.chats.map(\.id)) { _, ids in
            if let c = current, !ids.contains(c.id) { current = app.newChat(); app.deleteEmptyChats(except: current?.id) }
        }
    }

    private func open(_ meta: ConversationMeta) {
        current = meta
        app.deleteEmptyChats(except: meta.id)
        setDrawer(false)
    }

    private func setDrawer(_ open: Bool) {
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { drawerOpen = open; drag = 0 }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag = drawerOpen ? min(0, $0.translation.width) : max(0, $0.translation.width) }
            .onEnded { v in
                let far = abs(v.translation.width) > width * 0.3 || abs(v.predictedEndTranslation.width) > width * 0.6
                setDrawer(far ? !drawerOpen : drawerOpen)
            }
    }
}

private struct Sidebar: View {
    @State private var showModels = false
    @EnvironmentObject var app: AppModel
    let current: UUID?
    let select: (ConversationMeta) -> Void
    let newChat: (UUID?) -> Void
    let newTemporary: () -> Void
    let settings: () -> Void
    @State private var search = ""
    @State private var renaming: ConversationMeta?
    @State private var renameText = ""

    private var filtered: [ConversationMeta] {
        let all = app.sortedChats.filter { !$0.preview.isEmpty }
        guard !search.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.preview.localizedCaseInsensitiveContains(search) }
    }

    /// Pinned first, then by how recently each chat was used.
    private var groups: [(String, [ConversationMeta])] {
        let cal = Calendar.current, now = Date()
        func bucket(_ m: ConversationMeta) -> String {
            if m.pinned { return "Pinned" }
            if cal.isDateInToday(m.updated) { return "Today" }
            if cal.isDateInYesterday(m.updated) { return "Yesterday" }
            if let d = cal.dateComponents([.day], from: m.updated, to: now).day, d < 7 { return "Previous 7 Days" }
            if let d = cal.dateComponents([.day], from: m.updated, to: now).day, d < 30 { return "Previous 30 Days" }
            return "Older"
        }
        var out: [(String, [ConversationMeta])] = []
        for m in filtered {
            let b = bucket(m)
            if out.last?.0 == b { out[out.count - 1].1.append(m) } else { out.append((b, [m])) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                GarthMark(size: 36)
                Text("Garth").font(.title2.bold())
                Spacer()
            }.padding(.horizontal, 16).padding(.top, 10)

            HStack(spacing: 10) {
                Menu {
                    Section("New chat as") {
                        ForEach(app.personas) { p in Button { newChat(p.id) } label: { Label(p.name, systemImage: p.symbol) } }
                    }
                    Button { newTemporary() } label: { Label("Temporary Chat (not saved)", systemImage: "eye.slash") }
                } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.accent)
                        .frame(width: 40, height: 40).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                } primaryAction: { newChat(nil) }
                .accessibilityLabel("New chat").accessibilityIdentifier("DrawerNewChat")

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search chats", text: $search).autocorrectionDisabled()
                    if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.tertiary) }
                }
                .padding(.horizontal, 12).frame(height: 40)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal, 16).padding(.top, 14)

            List {
                ForEach(groups, id: \.0) { g in
                    Section { ForEach(g.1) { row($0) } } header: {
                        Text(g.0).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(nil)
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.immediately)
            .accessibilityIdentifier("ChatList")
            .overlay {
                if filtered.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: search.isEmpty ? "leaf" : "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                        Text(search.isEmpty ? "Your chats will appear here." : "No matches").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            HStack(spacing: 0) {
                Button(action: settings) {
                    HStack(spacing: 10) {
                        Image(systemName: "gearshape.fill").foregroundStyle(.secondary)
                        Text("Settings").foregroundStyle(.primary)
                    }.padding(.leading, 18).padding(.vertical, 14).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Settings")
                Spacer()
                Button { showModels = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill")
                        Text("Models")
                    }.font(.subheadline).foregroundStyle(Theme.accent).padding(.trailing, 18).padding(.vertical, 14).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Models")
            }
            .sheet(isPresented: $showModels) { ModelsView() }
        }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let r = renaming { app.rename(r, to: renameText) } }
        }
    }

    private func row(_ meta: ConversationMeta) -> some View {
        Button { select(meta) } label: {
            HStack(spacing: 8) {
                Text(meta.title).lineLimit(1).foregroundStyle(.primary)
                Spacer(minLength: 0)
                if meta.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary) }
            }.padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowBackground(RoundedRectangle(cornerRadius: 10).fill(meta.id == current ? Theme.accent.opacity(0.16) : .clear).padding(.horizontal, 8))
        .contextMenu {
            Button { renameText = meta.title; renaming = meta } label: { Label("Rename", systemImage: "pencil") }
            ShareLink(item: app.session(for: meta).exportMarkdown()) { Label("Share", systemImage: "square.and.arrow.up") }
            Button { togglePin(meta) } label: { Label(meta.pinned ? "Unpin" : "Pin", systemImage: "pin") }
            Button(role: .destructive) { app.delete(meta) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) { Button(role: .destructive) { app.delete(meta) } label: { Label("Delete", systemImage: "trash") } }
        .swipeActions(edge: .leading) { Button { togglePin(meta) } label: { Label(meta.pinned ? "Unpin" : "Pin", systemImage: "pin") }.tint(.orange) }
    }

    private func togglePin(_ meta: ConversationMeta) {
        var m = meta; m.pinned.toggle(); app.update(m); app.session(for: m).meta.pinned = m.pinned
    }
}
