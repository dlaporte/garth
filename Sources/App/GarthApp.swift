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
        else { AppModel.shared.pendingAsk = nil; NotificationCenter.default.post(name: .garthNewChat, object: nil) }
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in AppDelegate.handle(item); completionHandler(true) }
    }
}

extension Notification.Name { static let garthNewChat = Notification.Name("garthNewChat") }

@main
struct GarthApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .onOpenURL { url in
                    // garth://ask?q=... puts the question in the message box. It is not sent: any web page or QR code
                    // can open this link, and a sent question runs with the user's tools switched on.
                    if url.host == "ask", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value, !q.isEmpty { app.pendingDraft = q }
                }
        }
        .onChange(of: phase) { _, p in
            // GPU work is not allowed in the background, so wind generation down cleanly.
            if p == .background { app.stopAll(); Dictation.shared.stop(); ModelLibrary.loadEnded() }
            if p != .active { ModelLibrary.sessionLive(nil) }       // off screen, iOS may end the app for reasons that are not this model's
            if p == .active { EngineService.shared.refreshFiles(); app.prewarm(); EngineService.shared.markLive(); Task { await app.titleDrafts() } }
        }
    }
}

struct AskGarthIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Garth"
    static var description = IntentDescription("Opens Garth and asks a question in a new chat.")
    static var openAppWhenRun = true
    @Parameter(title: "Question") var question: String

    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.pendingAsk = question
        return .result()
    }
}

struct VoiceGarthIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to Garth"
    static var description = IntentDescription("Opens Garth in hands-free voice mode.")
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        AppModel.shared.pendingVoice = true
        return .result()
    }
}

struct GarthShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskGarthIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"], shortTitle: "Ask Garth", systemImageName: "leaf.fill")
        AppShortcut(intent: VoiceGarthIntent(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Voice Mode", systemImageName: "waveform")
    }
}
