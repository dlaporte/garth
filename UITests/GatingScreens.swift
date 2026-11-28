import XCTest

/// Pictures of the model screens that warn or refuse, attached to the test result. They need Hugging Face, so this
/// only runs when asked:  TEST_RUNNER_GATING=1 xcodebuild ... test -only-testing:GarthUITests/GatingScreens
final class GatingScreens: XCTestCase {
    private func show(_ name: String, _ env: [String: String], wait: TimeInterval, tapDownload: Bool = false) {
        let app = XCUIApplication()
        app.launchEnvironment = env
        app.launch()
        Thread.sleep(forTimeInterval: wait)
        if tapDownload { app.buttons["Download"].firstMatch.tap(); Thread.sleep(forTimeInterval: 1.5) }      // the question, not a download
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    func testScreens() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["GATING"] == nil, "set TEST_RUNNER_GATING=1 to take these")
        show("discover", ["GARTH_SCREEN": "discover"], wait: 14)
        show("installed", ["GARTH_SCREEN": "models"], wait: 3)
        show("tested", ["GARTH_SCREEN": "discover", "GARTH_REPO": "unsloth/Qwen3-4B-Instruct-2507-GGUF"], wait: 8)
        show("untested", ["GARTH_SCREEN": "discover", "GARTH_REPO": "unsloth/Qwen3.5-9B-GGUF"], wait: 8)
        show("asks-first", ["GARTH_SCREEN": "discover", "GARTH_REPO": "unsloth/Qwen3.5-9B-GGUF"], wait: 8, tapDownload: true)
        show("unsupported", ["GARTH_SCREEN": "discover", "GARTH_REPO": "AtomicChat/Inkling-2-Mini-GGUF"], wait: 8)
    }
}
