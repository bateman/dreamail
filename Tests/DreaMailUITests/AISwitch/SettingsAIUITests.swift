import XCTest

/// Settings → AI in a build with the AI switch on: the "Use Ollama" switch,
/// no price editor (DEC-166, DEC-167), and the MCP port shown once.
final class SettingsAIUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOllamaSwitchHidesTheOllamaRowsAndNoPricesAreShown() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let gear = app.descendants(matching: .any).matching(identifier: "accountRail.settings").firstMatch
        XCTAssertTrue(gear.appears(timeout: 10))
        gear.click()
        let settings = app.windows.matching(NSPredicate(format: "title CONTAINS 'Settings'")).firstMatch
        XCTAssertTrue(settings.appears(timeout: 5))
        let pane = settings.descendants(matching: .any).matching(identifier: "settings.pane.ai").firstMatch
        XCTAssertTrue(pane.appears(timeout: 5))
        pane.click()

        let toggle = settings.descendants(matching: .any).matching(identifier: "settings.aiUseOllama").firstMatch
        XCTAssertTrue(toggle.appears(timeout: 5))
        // The first check decides the start value from this Mac's Ollama:
        // bring the switch on first, then turn it off.
        // By identifier: the grouped form shows the title as its own text.
        let ollamaURL = settings.textFields.matching(identifier: "settings.ollamaURL").firstMatch
        if !ollamaURL.appears(timeout: 3) { toggle.click() }
        XCTAssertTrue(ollamaURL.appears(timeout: 5), "Ollama on: its settings show")
        XCTAssertFalse(settings.staticTexts["Model prices"].exists)
        shot(app, settings, "AI, Ollama on")

        toggle.click()
        XCTAssertTrue(settings.staticTexts["Off: DreaMail sends nothing to Ollama and lists no local model. Auto-sort and on-Mac summaries need a local model."]
            .appears(timeout: 5))
        XCTAssertFalse(ollamaURL.exists)
        XCTAssertFalse(settings.staticTexts["Ollama (local)"].exists)
        shot(app, settings, "AI, Ollama off")

        // MCP, at the bottom: the port value once, no title beside it.
        settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -5000)
        let port = settings.staticTexts.matching(NSPredicate(format: "value == '41888' OR label == '41888'"))
        XCTAssertEqual(port.count, 0, "the port number is not also a label")
        shot(app, settings, "AI, MCP")
    }
}
