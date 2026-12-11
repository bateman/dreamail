import XCTest

/// The search field completes as Gmail web's: grey inline text that Tab
/// takes, operator and label rows (a nested label by its own name), and
/// the chips under the field. Demo inbox, `small` labels (Clients/Northwind).
final class SearchAutocompleteUITests: XCTestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func field(_ app: XCUIApplication) -> XCUIElement {
        element(app, "listSearchBox").textFields.firstMatch
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_UI_TEST_WINDOW_WIDTH"] = "1024"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO", "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// `/`, then wait for the field's focus (it focuses asynchronously).
    private func focusSearch(_ app: XCUIApplication) {
        app.typeKey("/", modifierFlags: [])
        let deadline = Date().addingTimeInterval(5)
        while !((field(app).value(forKey: "hasKeyboardFocus") as? Bool) ?? false), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue((field(app).value(forKey: "hasKeyboardFocus") as? Bool) ?? false, "/ focuses the search field")
    }

    private func fieldValue(_ app: XCUIApplication) -> String { field(app).value as? String ?? "" }

    private func waitForValue(_ app: XCUIApplication, _ expected: String) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while fieldValue(app) != expected, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return fieldValue(app) == expected
    }

    func testTabTakesTheInlineCompletionAndANestedLabelIsSuggested() {
        let app = launch()
        focusSearch(app)
        app.typeText("is:unr")
        XCTAssertTrue(element(app, "searchSuggestion.operator.is:unread").appears(timeout: 5),
                      "the value is offered as a row")
        let inline = element(app, "searchInlineCompletion")
        XCTAssertTrue(inline.appears(timeout: 5), "the rest shows in grey in the field")
        XCTAssertEqual(inline.label, "ead")

        app.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        XCTAssertTrue(waitForValue(app, "is:unread"), "Tab takes the completion, got \(fieldValue(app))")
        XCTAssertTrue((field(app).value(forKey: "hasKeyboardFocus") as? Bool) ?? false, "the field keeps the focus")

        // Typing goes on after it; a sublabel is found without its parent.
        app.typeText(" northw")
        XCTAssertTrue(element(app, "searchSuggestion.operator.label:clients-northwind").appears(timeout: 5),
                      "Clients/Northwind is suggested for \"northw\"")
        XCTAssertEqual(fieldValue(app), "is:unread northw", "typing is not replaced")
    }

    func testChipAddsItsOperatorAndSearches() {
        let app = launch()
        focusSearch(app)
        app.typeText("invoice")
        let chip = element(app, "searchChip.has:attachment")
        XCTAssertTrue(chip.appears(timeout: 5), "the chips show under the field")
        XCTAssertTrue(element(app, "searchChip.newer_than:7d").exists)
        XCTAssertTrue(element(app, "searchChip.from:me").exists)
        chip.click()
        XCTAssertTrue(waitForValue(app, "invoice has:attachment"), "got \(fieldValue(app))")
        XCTAssertTrue(element(app, "searchResultsPanel").waitForNonExistence(timeout: 5),
                      "the chip runs the search and closes the panel")
    }
}
