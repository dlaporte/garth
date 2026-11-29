import XCTest

/// Pictures of the model screens that warn or refuse, and of the chat gauges, attached to the test result. They need
/// Hugging Face and real models, so this only runs when asked, on an iPhone:
///   TEST_RUNNER_GATING=1 xcodebuild ... test -only-testing:GarthUITests/GatingScreens
final class GatingScreens: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ env: [String: String], wait: TimeInterval) {
        app.launchEnvironment = env
        app.launch()
        Thread.sleep(forTimeInterval: wait)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    func testScreens() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["GATING"] == nil, "set TEST_RUNNER_GATING=1 to take these")
        continueAfterFailure = true

        launch(["GARTH_SCREEN": "discover"], wait: 14); shot("discover")
        launch(["GARTH_SCREEN": "discover", "GARTH_REPO": "unsloth/Qwen3-4B-Instruct-2507-GGUF"], wait: 8); shot("tested")
        launch(["GARTH_SCREEN": "discover", "GARTH_REPO": "AtomicChat/Inkling-2-Mini-GGUF"], wait: 8); shot("unsupported")

        // an untested file must ask first; the question is pictured and declined, so nothing is downloaded
        launch(["GARTH_SCREEN": "discover", "GARTH_REPO": "unsloth/Qwen3.5-9B-GGUF"], wait: 8); shot("untested")
        app.buttons["Download"].firstMatch.tap()
        let anyway = app.buttons["Download anyway"]
        if anyway.waitForExistence(timeout: 4) {
            shot("asks-first")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()        // the question has no Cancel button; a tap outside declines
        } else {
            XCTFail("no question before an untested download")
            if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Cancel"].firstMatch.tap() }     // stop the download it started
        }

        // a photo refused for lack of memory (the reading is staged)
        launch(["GARTH_MOCK_MEM": "98", "GARTH_ASK": "Say hi.", "GARTH_TEMP": "1"], wait: 25)
        let add = app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Attach', 'Add attachment'}")).firstMatch
        if add.waitForExistence(timeout: 3) { add.tap() } else { app.buttons.element(boundBy: 0).tap() }
        let take = app.buttons["Take Photo"]
        if take.waitForExistence(timeout: 3) { take.tap(); Thread.sleep(forTimeInterval: 1.5); shot("photo-refused"); if app.buttons["OK"].waitForExistence(timeout: 2) { app.buttons["OK"].tap() } }
        else { shot("photo-refused-menu-missing") }

        // installed models, one model's options and its context window choices
        launch(["GARTH_SCREEN": "models", "GARTH_STALE": "nemotron"], wait: 4); shot("installed")
        app.swipeUp(); shot("installed-storage")
        launch(["GARTH_SCREEN": "models"], wait: 4)
        let options = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Options for Bonsai'")).firstMatch
        if options.waitForExistence(timeout: 5) {
            options.tap(); Thread.sleep(forTimeInterval: 1.5)
            app.swipeUp(); shot("options")
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Context window'")).firstMatch
            if picker.waitForExistence(timeout: 3) { picker.tap(); Thread.sleep(forTimeInterval: 1); shot("context-choices") }
        } else { XCTFail("no options button for Bonsai") }

        // the question after an unexpected close with a large window
        launch(["GARTH_CLOSED": "bonsai"], wait: 4); shot("closed-question")
        let keep = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep'")).firstMatch
        if keep.waitForExistence(timeout: 2) { keep.tap() }

        // the gauges and what a tap on each shows
        launch(["GARTH_ASK": "Say hi.", "GARTH_TEMP": "1"], wait: 45); shot("chat")
        let memory = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Memory '")).firstMatch
        if memory.waitForExistence(timeout: 5) { memory.tap(); Thread.sleep(forTimeInterval: 1); shot("memory-detail"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }
        let context = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Context '")).firstMatch
        if context.waitForExistence(timeout: 5) { context.tap(); Thread.sleep(forTimeInterval: 1); shot("context-detail") }
    }
}
