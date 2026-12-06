import XCTest

/// Writing suggestions (PR A3) in a build with the AI switch on (`make
/// ui-test UI_AI=1`). The UI-test build answers with its fake model
/// (DemoLLM.suggestion): no provider, no network. The setting is the launch
/// argument.
final class InlineSuggestionsUITests: XCTestCase {
    private let typed = "Thanks for the update"
    // DemoLLM.suggestion (the app's, not linked into this target).
    private let suggestion = " and I will send you the details tomorrow."

    private func launchDemo(settingOn: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-ai.writingSuggestions", settingOn ? "YES" : "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// New message, caret at the start of the body (above the signature).
    private func openComposeBody(_ app: XCUIApplication) -> XCUIElement {
        let thread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(thread.appears(timeout: 10))
        app.typeKey("c", modifierFlags: [])
        let compose = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(compose.appears(timeout: 5))
        // The identifier can sit on the scroll view around the text view.
        let byId = app.textViews.matching(identifier: "compose.body").firstMatch
        let body = byId.exists ? byId : compose.textViews.firstMatch
        XCTAssertTrue(body.appears(timeout: 5))
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).click()
        app.typeKey(.upArrow, modifierFlags: .command)
        return body
    }

    private func marker(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "compose.inlineSuggestion").firstMatch
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPauseShowsSuggestionTabAcceptsTypingHides() {
        let app = launchDemo(settingOn: true)
        let body = openComposeBody(app)
        app.typeText(typed)

        let ghost = marker(app)
        let appeared = ghost.appears(timeout: 5)
        screenshot(app, "after the pause")
        XCTAssertTrue(appeared, "a suggestion appears after the pause")
        XCTAssertEqual(ghost.value as? String, suggestion)
        XCTAssertFalse((body.value as? String ?? "").contains(suggestion),
                       "the suggestion is drawn, not typed")
        screenshot(app, "suggestion shown")

        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) {
            (body.value as? String ?? "").contains(self.typed + self.suggestion)
        }, "Tab inserts the suggestion: \(body.value as? String ?? "")")
        XCTAssertTrue(ghost.waitForNonExistence(timeout: 2))
        screenshot(app, "suggestion accepted")

        // ⌘Z takes back the suggestion only, not the typing.
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(UITestWait.until(5) {
            let text = body.value as? String ?? ""
            return text.contains(self.typed) && !text.contains(self.suggestion)
        }, "undo removes only the suggestion: \(body.value as? String ?? "")")
        // The same text again: the suggestion comes back (cached) and is taken.
        XCTAssertTrue(marker(app).appears(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) {
            (body.value as? String ?? "").contains(self.typed + self.suggestion)
        })

        // A new word, a new suggestion; the next key hides it. A comma
        // ends no word, so no new suggestion replaces the hidden one.
        app.typeText(" Best")
        XCTAssertTrue(marker(app).appears(timeout: 5))
        app.typeText(",")
        XCTAssertTrue(marker(app).waitForNonExistence(timeout: 2), "typing hides the suggestion")
        screenshot(app, "suggestion hidden by typing")
        XCTAssertFalse((body.value as? String ?? "").contains("Best" + suggestion))
    }

    func testNothingAppearsWithTheSettingOff() {
        let app = launchDemo(settingOn: false)
        _ = openComposeBody(app)
        app.typeText(typed)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(marker(app).exists, "no suggestion with the setting off")
        screenshot(app, "setting off, no suggestion")
    }
}
