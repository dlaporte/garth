import XCTest

/// Takes the App Store screenshots in the simulator. It only runs when a folder is given:
///   TEST_RUNNER_SHOTS_DIR=/some/folder xcodebuild ... test -only-testing:GarthUITests/StoreScreenshots
/// The chat text is a reply the real model gave on an iPhone, replayed through the mock engine.
final class StoreScreenshots: XCTestCase {
    private static let pasta = "Here's a quick, crowd-pleasing option:\n\n## Garlic & Parmesan Pasta (20 min)\n\n**Ingredients (serves 2)**\n- 8 oz (225 g) spaghetti or linguine\n- 3 tbsp olive oil\n- 4 cloves garlic, thinly sliced\n- Pinch of red pepper flakes (optional)\n- 1/4 cup freshly grated Parmesan\n- Fresh parsley, chopped\n- Salt and black pepper\n\n**Steps**\n1. Boil pasta in well-salted water until al dente. Reserve ~1 cup of the starchy cooking water before draining.\n2. While pasta cooks, warm olive oil in a large pan over medium heat. Add garlic and red pepper flakes; cook 1–2 minutes until fragrant (don't let it brown).\n3. Toss drained pasta into the pan with the Parmesan and a splash of reserved pasta water. Stir until glossy and coated. Add more pasta water as needed to loosen.\n4. Season with salt and pepper, finish with parsley. Serve immediately.\n\n**Tips**\n- For extra protein, stir in sautéed chicken or shrimp at the end.\n- A squeeze of lemon brightens it up nicely."

    private var dir: String? { ProcessInfo.processInfo.environment["SHOTS_DIR"] }

    private func launch(_ env: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["GARTH_RESET": "1", "GARTH_MOCK_MEM": "73"].merging(env) { _, new in new }
        app.launch()
        return app
    }

    private func shot(_ name: String) throws {
        Thread.sleep(forTimeInterval: 1.2)          // let animations settle
        let url = URL(fileURLWithPath: dir!).appendingPathComponent(name + ".png")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }

    private func send(_ app: XCUIApplication, _ text: String) {
        let field = app.textFields["Ask Garth"].exists ? app.textFields["Ask Garth"] : app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText(text)
        app.buttons["Send"].tap()
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 40))
    }

    func testScreenshots() throws {
        try XCTSkipIf(dir == nil, "set TEST_RUNNER_SHOTS_DIR to take screenshots")

        // 1. a conversation
        var app = launch(["GARTH_MOCK_REPLY": Self.pasta, "GARTH_ASK": "Suggest a simple weeknight pasta recipe."])
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 40))
        app.swipeDown(); app.swipeDown()            // back to the top, so the question is in view
        try shot("1-chat")

        // 2. a tool at work
        app = launch(["GARTH_MOCK_REPLY": "Done. I added a reminder to water the bonsai.", "GARTH_ASK": "Please remind me to water the bonsai"])
        XCTAssertTrue(app.staticTexts["Creating reminder"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Regenerate"].waitForExistence(timeout: 40))
        try shot("2-tools")

        // 3. a page the model wrote
        app = launch(["GARTH_ASK": "Build a tiny HTML tip calculator"])
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 30))
        app.buttons["Preview"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Tip calculator"].waitForExistence(timeout: 10))
        app.webViews.buttons["20%"].tap()
        try shot("3-canvas")

        // 4. models on the phone, and one model's settings
        app = launch(["GARTH_SCREEN": "models"])
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 10))
        try shot("4-models")
        app.buttons["Options for Bonsai 2.5 27B"].tap()
        XCTAssertTrue(app.staticTexts["Temperature"].waitForExistence(timeout: 5))
        try shot("5-model-settings")

        // 6. the chat list
        app = launch(["GARTH_MOCK_REPLY": Self.pasta])
        for q in ["Plan a three-day trip to Lisbon", "What should I pack for a weekend hike?", "Suggest a simple weeknight pasta recipe."] {
            send(app, q)
            if q != "Suggest a simple weeknight pasta recipe." { app.buttons["Chats"].tap(); app.buttons["DrawerNewChat"].tap() }
        }
        app.buttons["Chats"].tap()
        XCTAssertTrue(app.collectionViews["ChatList"].waitForExistence(timeout: 5))
        try shot("6-chats")
    }
}
