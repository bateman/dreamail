import XCTest

/// Gmail's "Mark a conversation as read" in the reading pane: new mail that
/// arrives in the conversation on screen is marked read after the same delay
/// as an open, and the setting changes that behaviour ("Never" leaves it
/// unread). Demo inbox: `DREAMAIL_DEMO_ARRIVAL=t3` delivers a new unread
/// message into t3 (read in the demo) five seconds after it is opened. The
/// three-pane threshold is lowered for the 1024 pt CI screen, so t3 shows
/// in the reading pane beside the list.
final class MarkReadOnOpenUITests: XCTestCase {
    private func launch(markReadDelay: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchEnvironment["DREAMAIL_DEMO_ARRIVAL"] = "t3"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO",
                                "-markReadDelay", markReadDelay]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func row(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(id)").firstMatch
    }

    /// Opens t3 and waits for the arrival: the row then counts two messages.
    private func openT3AndWaitForArrival(_ app: XCUIApplication) -> XCUIElement {
        let t3 = row(app, "t3")
        XCTAssertTrue(t3.appears(timeout: 10), "demo inbox should load")
        XCTAssertTrue(t3.label.hasPrefix("Read"), "t3 starts read: \(t3.label)")
        t3.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch
            .appears(timeout: 5), "t3 opens in the reading pane")
        XCTAssertTrue(UITestWait.until(15) { t3.label.contains("2 messages") },
                      "the new message joins t3: \(t3.label)")
        return t3
    }

    /// Default (Gmail's 3 seconds): the new message is marked read while the
    /// conversation stays on screen.
    func testNewMessageInTheOpenConversationBecomesRead() {
        let app = launch(markReadDelay: "threeSeconds")
        let t3 = openT3AndWaitForArrival(app)
        XCTAssertTrue(UITestWait.until(10) { t3.label.hasPrefix("Read") },
                      "the arrival is marked read after the delay: \(t3.label)")
    }

    /// "Never": neither the open nor the arrival marks anything read.
    func testNeverLeavesTheArrivalAndTheOpenUnread() {
        let app = launch(markReadDelay: "never")
        let t3 = openT3AndWaitForArrival(app)
        XCTAssertTrue(UITestWait.until(5) { t3.label.hasPrefix("Unread") },
                      "the arrival is unread: \(t3.label)")
        // Longer than any delay the setting offers.
        RunLoop.current.run(until: Date().addingTimeInterval(4.5))
        XCTAssertTrue(t3.label.hasPrefix("Unread"), "Never keeps it unread: \(t3.label)")

        let t1 = row(app, "t1")
        XCTAssertTrue(t1.label.hasPrefix("Unread"), "t1 starts unread: \(t1.label)")
        t1.click()
        RunLoop.current.run(until: Date().addingTimeInterval(4.5))
        XCTAssertTrue(t1.label.hasPrefix("Unread"), "opening does not mark it read: \(t1.label)")
    }
}
