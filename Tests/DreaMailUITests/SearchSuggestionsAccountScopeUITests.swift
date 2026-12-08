import XCTest

/// The search dropdown suggests contacts and mail of the account in view
/// only; the unified view suggests every account's. Demo inbox: the mailbox
/// is "you@example.com"'s (Priya writes there), the second account is empty.
final class SearchSuggestionsAccountScopeUITests: XCTestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// ⌘A: the query is `text` alone even when the field kept the last one
    /// and its focus. CI run 48045283454: the Esc before an account switch
    /// took 5.1 s to synthesize and never reached the app, so the next `/`
    /// was typed into the still-focused field ("priya/priya", no contact).
    /// The field focuses asynchronously: ⌘A waits for it, or it would go to the list.
    private func search(_ app: XCUIApplication, _ text: String) {
        app.typeKey("/", modifierFlags: [])
        let field = element(app, "listSearchBox").textFields.firstMatch
        let deadline = Date().addingTimeInterval(5)
        while !((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false, "/ focuses the search field")
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_SECOND_ACCOUNT"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO", "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// A saved Google contact is matched by name only ("sam saved" is not in
    /// its address): the other account must not show it either.
    func testNameMatchStaysInTheAccountInView() {
        let app = launch()
        element(app, "accountRail.account.zoe@example.com").click()
        search(app, "sam saved")
        XCTAssertTrue(app.staticTexts["No contacts or threads match"].appears(timeout: 5))
        XCTAssertFalse(app.staticTexts["CONTACTS"].exists)
    }

    func testSuggestionsFollowTheAccountInView() {
        let app = launch()

        // The empty account: nothing of the other one's.
        let zoe = element(app, "accountRail.account.zoe@example.com")
        XCTAssertTrue(zoe.appears(timeout: 10))
        zoe.click()
        search(app, "priya")
        XCTAssertTrue(app.staticTexts["No contacts or threads match"].appears(timeout: 5),
                      "the other account's contact and mail must not be suggested")
        XCTAssertFalse(app.staticTexts["CONTACTS"].exists)

        // Back to the account that has them, then every account.
        app.typeKey(.escape, modifierFlags: [])
        element(app, "accountRail.account.you@example.com").click()
        search(app, "priya")
        XCTAssertTrue(app.staticTexts["CONTACTS"].appears(timeout: 5), "the account's own contact is suggested")
        app.typeKey(.escape, modifierFlags: [])
        element(app, "accountRail.all").click()
        search(app, "priya")
        XCTAssertTrue(app.staticTexts["CONTACTS"].appears(timeout: 5), "the unified view suggests all")
    }
}
