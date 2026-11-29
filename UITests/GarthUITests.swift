import XCTest

/// Smoke tests against the mock engine (simulator). They exercise navigation and every main screen.
final class GarthUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["GARTH_RESET"] = "1"
        app.launch()
    }

    private func send(_ text: String) {
        let field = app.textFields["Ask Garth"].exists ? app.textFields["Ask Garth"] : app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText(text)
        app.buttons["Send"].tap()
    }

    func testSendRenderRegenerate() {
        send("Explain ternary weights")
        XCTAssertTrue(app.staticTexts["Running in the simulator with a mock engine."].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Copy"].exists)                 // code block
        XCTAssertTrue(app.staticTexts["PTQ1_0"].exists)           // table
        app.buttons["Regenerate"].tap()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        send("And again")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
    }

    func testGaugeDetails() {
        app.terminate()
        app.launchEnvironment["GARTH_MOCK_MEM"] = "73"            // the mock engine has no memory reading of its own
        app.launch()
        send("Explain ternary weights")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        let memory = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Memory 73 percent'")).firstMatch
        XCTAssertTrue(memory.waitForExistence(timeout: 5))
        memory.tap()
        XCTAssertTrue(app.staticTexts["Memory"].waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        let context = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Context '")).firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        context.tap()
        XCTAssertTrue(app.staticTexts["Context window"].waitForExistence(timeout: 3))
    }

    func testStopMidReply() {
        send("Explain ternary weights")
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 5))
        app.buttons["Stop"].tap()
        XCTAssertTrue(app.buttons["Voice mode"].waitForExistence(timeout: 10))
    }

    func testCanvasPreview() {
        send("Build a tiny HTML tip calculator")
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 30))
        app.buttons["Preview"].tap()
        XCTAssertTrue(app.navigationBars["Canvas"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Tip calculator"].waitForExistence(timeout: 10))    // the page really rendered
        app.buttons["Code"].tap()
        app.buttons["Done"].tap()
    }

    func testThinkingAndTools() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Think'")).firstMatch.tap()
        app.buttons["Balanced"].tap()
        send("Please remind me to water the bonsai")
        XCTAssertTrue(app.staticTexts["Creating reminder"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts["Thought process"].firstMatch.exists)
    }

    func testChatListAndDelete() {
        send("First chat")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        app.buttons["Chats"].tap()
        let list = app.collectionViews["ChatList"]
        let cell = list.buttons["First chat"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        cell.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertFalse(list.buttons["First chat"].waitForExistence(timeout: 2))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()     // close the drawer without starting a chat
        XCTAssertFalse(app.staticTexts["First chat"].waitForExistence(timeout: 2))  // deleting the open chat leaves a fresh one
        XCTAssertTrue(app.buttons["Voice mode"].waitForExistence(timeout: 5))
    }

    func testChatReopensWithItsModel() {
        send("Bonsai chat")                                        // answered by the first model
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        app.buttons["Chats"].tap()
        app.buttons["DrawerNewChat"].tap()
        app.buttons["ModelSwitcher"].tap()
        app.buttons["Gemma 3 1B"].tap()
        send("Gemma chat")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        app.buttons["Chats"].tap()
        app.collectionViews["ChatList"].buttons["Bonsai chat"].tap()
        XCTAssertTrue(app.buttons["ModelSwitcher"].label.contains("Bonsai 2.5 27B"))
        app.buttons["Chats"].tap()
        app.collectionViews["ChatList"].buttons["Gemma chat"].tap()
        XCTAssertTrue(app.buttons["ModelSwitcher"].label.contains("Gemma 3 1B"))
    }

    func testModelsPageAndSwitcher() {
        XCTAssertTrue(app.buttons["ModelSwitcher"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ModelSwitcher"].label.contains("Bonsai 2.5 27B"))
        app.buttons["ModelSwitcher"].tap()
        app.buttons["Manage Models…"].tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Bonsai 2.5 27B"].exists)
        app.buttons["Options for Gemma 3 1B"].tap()                // per-model options
        XCTAssertTrue(app.navigationBars["Gemma 3 1B"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Context window"].exists)
        XCTAssertTrue(app.staticTexts["Temperature"].exists)       // sampling is set per model
        app.navigationBars["Gemma 3 1B"].buttons["Done"].tap()
        app.staticTexts["Gemma 3 1B"].tap()                       // use the second model
        app.navigationBars["Models"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["ModelSwitcher"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ModelSwitcher"].label.contains("Gemma 3 1B"))
        XCTAssertFalse(app.buttons["Tools"].exists)                // this model has no tool or thinking support
        send("Explain ternary weights")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'nutshell'")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Voice mode"].waitForExistence(timeout: 30))   // reply finished; the switcher is locked while writing
        app.buttons["ModelSwitcher"].tap()                         // and back from the title menu
        app.buttons["Bonsai 2.5 27B"].tap()
        XCTAssertTrue(app.buttons["ModelSwitcher"].label.contains("Bonsai 2.5 27B"))
    }

    func testSettings() {
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let list = app.collectionViews.element(boundBy: app.collectionViews.count - 1)
        // one set of instructions, in place of personas
        list.staticTexts["Instructions"].firstMatch.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText(" Always answer as a chef.")
        app.navigationBars["Instructions"].buttons.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Your own' OR value CONTAINS 'Your own'")).firstMatch.waitForExistence(timeout: 5))
        // memories have their own screen
        list.staticTexts["Memories"].firstMatch.tap()
        let add = app.textFields["Add something to remember"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap(); add.typeText("I like tea")
        app.buttons["Add"].tap()
        XCTAssertTrue(app.staticTexts["I like tea"].waitForExistence(timeout: 3))
        app.navigationBars["Memories"].buttons.firstMatch.tap()
        for _ in 0..<8 where !app.buttons["Delete all chats"].isHittable { list.swipeDown() }
        XCTAssertTrue(app.buttons["Delete all chats"].exists)
        // rows keep their normal height (the Chat titles row once grew to fill the screen)
        let titles = app.staticTexts["Chat titles"].frame, delete = app.buttons["Delete all chats"].frame
        XCTAssertFalse(titles.isEmpty || delete.isEmpty)
        XCTAssertLessThan(delete.minY - titles.maxY, 170)
        // tools have their own screen, grouped
        list.staticTexts["Tools"].firstMatch.tap()        // the chat screen behind has a Tools chip too
        XCTAssertTrue(app.staticTexts["Your information"].waitForExistence(timeout: 5) || app.staticTexts["YOUR INFORMATION"].exists)
        XCTAssertTrue(app.switches["Calendar"].exists)
        app.navigationBars["Tools"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
    }

    func testAskLinkFillsANewChatWithoutSending() {
        send("First chat")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        app.open(URL(string: "garth://ask?q=Second%20question")!)
        // a link only fills the message box; the user sends it
        XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Regenerate"].exists)
        app.buttons["Send"].tap()
        XCTAssertTrue(app.navigationBars["Second question"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["First chat"].exists)       // the old chat's message is not on this screen
        XCTAssertEqual(app.buttons.matching(identifier: "Regenerate").count, 1)
    }

    func testContextOverflowTrimsAndStillAnswers() {
        app.terminate()
        app.launchEnvironment["GARTH_MOCK_CTX"] = "900"
        app.launch()
        for i in 1...5 {
            send("Message number \(i)")
            XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30), "no reply to message \(i)")
        }
        XCTAssertTrue(app.descendants(matching: .any)["Older messages trimmed from context"].firstMatch.waitForExistence(timeout: 5))
    }

    func testEditResendAndRename() {
        send("Original question")
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        app.scrollViews.staticTexts["Original question"].firstMatch.press(forDuration: 1.2)
        app.buttons["Edit and Resend"].tap()
        let field = app.alerts["Edit message"].textFields.firstMatch.exists ? app.alerts["Edit message"].textFields.firstMatch : app.alerts["Edit message"].textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText(" edited")
        app.alerts["Edit message"].buttons["Resend"].tap()
        XCTAssertTrue(app.scrollViews.staticTexts["Original question edited"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.buttons.matching(identifier: "Regenerate").count, 1)

        app.buttons["Chats"].tap()
        let row = app.collectionViews["ChatList"].buttons["Original question"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1.2)
        app.buttons["Rename"].tap()
        let title = app.alerts["Rename chat"].textFields.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText(" v2")
        app.alerts["Rename chat"].buttons["Save"].tap()
        XCTAssertTrue(app.collectionViews["ChatList"].buttons["Original question v2"].waitForExistence(timeout: 5))
    }

    func testVoiceModeOpensAndCloses() {
        addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        app.buttons["Voice mode"].tap()
        let close = app.buttons["Close voice mode"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        for _ in 0..<4 where close.exists {
            if close.isHittable { close.tap() } else { app.tap() }
            if app.buttons["Voice mode"].waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(app.buttons["Voice mode"].waitForExistence(timeout: 5))
    }
}
