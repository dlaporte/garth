import SwiftUI
import AppIntents

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { Task { @MainActor in AppDelegate.handle(item) } }
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }

    func application(_ app: UIApplication, handleEventsForBackgroundURLSession id: String, completionHandler: @escaping () -> Void) {
        Downloader.shared.backgroundCompletion = completionHandler
        Downloader.shared.resume()
    }

    @MainActor static func handle(_ item: UIApplicationShortcutItem) {
        if item.type.hasSuffix("voice") { AppModel.shared.pendingVoice = true }
        else { AppModel.shared.pendingAsk = nil; NotificationCenter.default.post(name: .qwensaiNewChat, object: nil) }
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in AppDelegate.handle(item); completionHandler(true) }
    }
}

extension Notification.Name { static let qwensaiNewChat = Notification.Name("qwensaiNewChat") }

@main
struct QwensaiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .onOpenURL { url in
                    // qwensai://ask?q=...
                    if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value, !q.isEmpty { app.pendingAsk = q }
                }
        }
        .onChange(of: phase) { _, p in
            // GPU work is not allowed in the background, so wind generation down cleanly.
            if p == .background { app.stopAll(); Dictation.shared.stop() }
            if p == .active { EngineService.shared.refreshFiles(); app.prewarm() }
        }
    }
}

struct AskQwensaiIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Qwensai"
    static var description = IntentDescription("Opens Qwensai and asks a question in a new chat.")
    static var openAppWhenRun = true
    @Parameter(title: "Question") var question: String

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.pendingAsk = question
        return .result()
    }
}

struct VoiceQwensaiIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to Qwensai"
    static var description = IntentDescription("Opens Qwensai in hands-free voice mode.")
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.pendingVoice = true
        return .result()
    }
}

struct QwensaiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskQwensaiIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"], shortTitle: "Ask Qwensai", systemImageName: "leaf.fill")
        AppShortcut(intent: VoiceQwensaiIntent(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Voice Mode", systemImageName: "waveform")
    }
}
