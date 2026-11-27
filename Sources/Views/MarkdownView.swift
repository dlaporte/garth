import SwiftUI
import WebKit

enum Theme {
    static let accent = Color(red: 0.16, green: 0.62, blue: 0.44)
    static let accent2 = Color(red: 0.09, green: 0.42, blue: 0.47)
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let bubble = Color(.secondarySystemBackground)
}

/// A tappable list row: accent icon, ordinary text, the same as the toggle rows in Settings.
struct RowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title.foregroundStyle(Color.primary) } icon: { configuration.icon.foregroundStyle(Theme.accent) }
    }
}

enum MDBlock: Equatable {
    case paragraph(String)
    case heading(Int, String)
    case code(lang: String, text: String, closed: Bool)
    case list([MDItem])
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule
}

struct MDItem: Equatable { var marker: String; var indent: Int; var text: String }

enum MarkdownParser {
    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func listMarker(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.count
        let t = line.dropFirst(indent)
        if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") { return (indent, "•", String(t.dropFirst(2))) }
        let digits = t.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = t.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return (indent, digits + ".", String(rest.dropFirst(2))) }
        }
        return nil
    }

    static func parse(_ text: String) -> [MDBlock] {
        var blocks: [MDBlock] = []
        let lines = text.components(separatedBy: "\n")
        var para: [String] = []
        func flush() { if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] } }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                flush()
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var body: [String] = []
                var closed = false
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { closed = true; break }
                    body.append(lines[i]); i += 1
                }
                blocks.append(.code(lang: lang, text: body.joined(separator: "\n"), closed: closed))
            } else if t.isEmpty {
                flush()
            } else if t.hasPrefix("#"), let sp = t.firstIndex(of: " "), t[..<sp].allSatisfy({ $0 == "#" }), t[..<sp].count <= 6 {
                flush(); blocks.append(.heading(t[..<sp].count, String(t[t.index(after: sp)...])))
            } else if t.count >= 3, Set(t.replacingOccurrences(of: " ", with: "")).isSubset(of: ["-"]) || Set(t).isSubset(of: ["*"]) || Set(t).isSubset(of: ["_"]) {
                flush(); blocks.append(.rule)
            } else if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                i -= 1
                blocks.append(.quote(q.joined(separator: "\n")))
            } else if t.hasPrefix("|"), i + 1 < lines.count,
                      lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|"),
                      Set(lines[i + 1]).isSubset(of: ["|", "-", ":", " "]), lines[i + 1].contains("-") {
                flush()
                let header = cells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                i -= 1
                blocks.append(.table(header: header, rows: rows))
            } else if listMarker(line) != nil {
                flush()
                var items: [MDItem] = []
                while i < lines.count {
                    if let m = listMarker(lines[i]) { items.append(MDItem(marker: m.marker, indent: m.indent, text: m.text)) }
                    else if !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, lines[i].hasPrefix("  "), !items.isEmpty,
                            !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {      // a code block under an item is its own block
                        items[items.count - 1].text += "\n" + lines[i].trimmingCharacters(in: .whitespaces)
                    } else { break }
                    i += 1
                }
                i -= 1
                blocks.append(.list(items))
            } else {
                para.append(line)
            }
            i += 1
        }
        flush()
        return blocks
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct MarkdownView: View, Equatable {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, b in block(b) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: MDBlock) -> some View {
        switch b {
        case .paragraph(let s):
            Text(MarkdownParser.inline(s)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
            Text(MarkdownParser.inline(s)).font(level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, 2).fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let code, let closed):
            CodeBlock(lang: lang, code: code, closed: closed)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(it.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(MarkdownParser.inline(it.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.padding(.leading, CGFloat(min(it.indent, 8)) * 7)
                }
            }
        case .quote(let s):
            Text(MarkdownParser.inline(s)).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(Theme.accent.opacity(0.6)).frame(width: 3) }
                .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, c in Text(MarkdownParser.inline(c)).font(.subheadline.bold()) } }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        GridRow { ForEach(Array(r.enumerated()), id: \.offset) { _, c in Text(MarkdownParser.inline(c)).font(.subheadline) } }
                    }
                }.padding(12)
            }
            .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 12))
        case .rule:
            Divider()
        }
    }
}

struct CodeBlock: View {
    let lang: String
    let code: String
    let closed: Bool
    @State private var copied = false
    @State private var preview = false

    var previewable: Bool {
        guard closed else { return false }
        let head = code.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).lowercased()
        return ["html", "svg", "xml"].contains(lang) && (head.contains("<svg") || head.contains("<html") || head.contains("<!doctype") || head.contains("<body") || head.contains("<div") || lang == "html")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(lang.isEmpty ? "code" : lang).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                if previewable {
                    Button { preview = true } label: { Label("Preview", systemImage: "play.rectangle") }
                }
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
            }
            .font(.caption).labelStyle(.titleAndIcon).padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(.tertiarySystemBackground))
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding(12)
            }
            if previewable {
                Button { preview = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.rectangle.fill").font(.title3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Open in Canvas").font(.subheadline.weight(.semibold))
                            Text("Run this page inside Garth").font(.caption2).opacity(0.85)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity).background(Theme.gradient)
                }.buttonStyle(.plain).accessibilityLabel("Open in Canvas")
            }
        }
        .background(Theme.bubble)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .fullScreenCover(isPresented: $preview) { CanvasView(code: code, isSVG: lang == "svg" || code.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<svg")) }
    }
}

/// Renders HTML or SVG the model wrote. No base URL, so the page has nothing local to reach, and no network
/// unless the web tools are switched on (see `WebPreview`).
struct CanvasView: View {
    let code: String
    let isSVG: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showCode = false

    var html: String {
        isSVG ? "<!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'><style>html,body{margin:0;height:100%;display:flex;align-items:center;justify-content:center;background:#fff}svg{max-width:96vw;max-height:96vh;height:auto}</style></head><body>\(code)</body></html>"
        : (code.lowercased().contains("<meta name=\"viewport\"") || code.lowercased().contains("<meta name='viewport'") ? code
           : "<meta name='viewport' content='width=device-width,initial-scale=1'>" + code)
    }

    /// The page as a file, so it can be saved to Files or sent to another device and opened in a browser.
    var fileURL: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(isSVG ? "garth-canvas.svg" : "garth-canvas.html")
        try? (isSVG ? code : html).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    var body: some View {
        NavigationStack {
            Group {
                if showCode { ScrollView { Text(code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading) } }
                else { WebPreview(html: html).ignoresSafeArea(edges: .bottom) }
            }
            .navigationTitle("Canvas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    Picker("", selection: $showCode) { Text("Preview").tag(false); Text("Code").tag(true) }.pickerStyle(.segmented).frame(width: 180)
                }
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: fileURL).accessibilityLabel("Share page") }
            }
        }
    }
}

struct WebPreview: UIViewRepresentable {
    let html: String
    /// Pages the model writes get the network only when the user has the web tools switched on.
    var allowNetwork = AppModel.shared.settings.tools.web

    func makeCoordinator() -> Navigation { Navigation() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: cfg)
        // a page that sets no background expects a browser's white one, whatever the app's appearance
        v.backgroundColor = .white; v.scrollView.backgroundColor = .white; v.underPageBackgroundColor = .white
        v.overrideUserInterfaceStyle = .light
        v.navigationDelegate = context.coordinator
        if allowNetwork { v.loadHTMLString(html, baseURL: nil); return v }
        // one rule per scheme: WebKit's rule patterns have no "or"
        let rules = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "garth-offline-2", encodedContentRuleList: rules) { list, error in
            DispatchQueue.main.async {
                // without the block in place the page is not shown at all
                guard let list else { engineLog("canvas: the network block could not be built (\(String(describing: error)))"); return }
                v.configuration.userContentController.add(list)
                v.loadHTMLString(html, baseURL: nil)
            }
        }
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {}

    final class Navigation: NSObject, WKNavigationDelegate {
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .linkActivated ? .cancel : .allow)     // a tapped link would replace the preview with no way back
        }
    }
}
