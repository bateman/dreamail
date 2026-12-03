import XCTest

/// DEC-122: scrolling to the end of the Inbox loads older conversations from
/// Gmail, past the sync window. The demo serves two fictional older pages
/// (`DREAMAIL_DEMO_OLDER=1`, `DemoSeed.olderPage`), dated 120 days ago and
/// older; no network.
final class OlderMailOnScrollUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_DEMO_OLDER"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-groupBy", "date"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func row(_ app: XCUIApplication, _ thread: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(thread)").firstMatch
    }

    /// Scrolls the thread list down until `element` exists.
    private func scroll(_ app: XCUIApplication, until element: XCUIElement) -> Bool {
        let anyRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
        guard anyRow.appears(timeout: 10) else { return false }
        return UITestWait.until(60) {
            if element.exists { return true }
            anyRow.scroll(byDeltaX: 0, deltaY: -2_000)
            return element.exists
        }
    }

    func testScrollingToTheEndLoadsOlderPagesThenStops() {
        let app = launch()
        // First page: conversations past the 90-day window appear.
        XCTAssertTrue(scroll(app, until: row(app, "older0")),
                      "the first older page did not load at the end of the Inbox")
        // Scrolling on reaches the second page, then Gmail has no more.
        let last = "older\(OlderMailPage.size * 2 - 1)"
        XCTAssertTrue(scroll(app, until: row(app, last)),
                      "the second older page did not load")
        let footer = app.descendants(matching: .any)
            .matching(identifier: "threadListOlderFooter").firstMatch
        XCTAssertTrue(UITestWait.until(10) { !footer.exists },
                      "the footer stays after Gmail has nothing older")
        // Each conversation once.
        let rows = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(last)").allElementsBoundByIndex
        let outer = rows.filter { r in !rows.contains { $0.frame != r.frame && $0.frame.contains(r.frame) } }
        XCTAssertEqual(Set(outer.map { "\($0.frame)" }).count, 1)
    }
}

/// `OlderMail.pageSize`, which the UI test target does not compile.
private enum OlderMailPage {
    static let size = 50
}
