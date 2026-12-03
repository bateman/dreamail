import XCTest

/// DEC-124: scrolling to the end of the Inbox loads older conversations from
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
        // The reading pane hidden: the window keeps the full sidebar.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "YES",
                                "-sidebarHidden", "NO",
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
        // Each conversation once. The last reload can move the list: bring
        // the last row back first.
        XCTAssertTrue(scroll(app, until: row(app, last)))
        let rows = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(last)").allElementsBoundByIndex
        let outer = rows.filter { r in !rows.contains { $0.frame != r.frame && $0.frame.contains(r.frame) } }
        XCTAssertEqual(Set(outer.map { "\($0.frame)" }).count, 1)
    }

    /// As Gmail web: a click on the current folder brings the list back to
    /// its first row; the older pages stay loaded.
    func testClickOnCurrentFolderScrollsBackToTheTop() {
        let app = launch()
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'"))
        XCTAssertTrue(rows.firstMatch.appears(timeout: 10))
        let window = app.windows.firstMatch.frame
        // On screen: inside the window (a scrolled-out row keeps an
        // accessibility element, framed outside the visible list).
        func onScreen(_ e: XCUIElement) -> Bool {
            e.exists && !e.frame.isEmpty && window.contains(e.frame)
        }
        guard let top = rows.allElementsBoundByIndex.filter(onScreen)
            .min(by: { $0.frame.minY < $1.frame.minY }) else { return XCTFail("no row on screen") }
        let first = app.descendants(matching: .any).matching(identifier: top.identifier).firstMatch
        // Scroll over the list at the first row's place: the row itself
        // leaves the screen.
        let win = app.windows.firstMatch
        let listPoint = win.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: top.frame.midX - window.minX,
                                 dy: top.frame.midY - window.minY + 40))
        // The demo pages load without scrolling (the rows exist off screen),
        // so scroll until the last older row is really in view.
        let last = row(app, "older\(OlderMailPage.size * 2 - 1)")
        XCTAssertTrue(UITestWait.until(90) {
            if onScreen(last) { return true }
            listPoint.scroll(byDeltaX: 0, deltaY: -2_000)
            return onScreen(last)
        }, "the last older row never came into view")
        XCTAssertFalse(onScreen(first), "the first row is still on screen after scrolling to the end")
        let inbox = app.descendants(matching: .any).matching(identifier: "sidebar.inbox").firstMatch
        guard inbox.appears(timeout: 5) else { return XCTFail("no sidebar Inbox row") }
        inbox.click()
        if !UITestWait.until(10, { onScreen(first) }) {
            // Tells a lost click from a lost scroll: `g i` takes the same path.
            app.typeKey("g", modifierFlags: [])
            app.typeKey("i", modifierFlags: [])
            let keys = UITestWait.until(10) { onScreen(first) }
            XCTFail("the first row is not visible after a click on the current folder; "
                    + "after g i: \(keys ? "visible" : "not visible either")")
        }
        XCTAssertTrue(scroll(app, until: last), "the loaded older pages are gone after going back to the top")
    }
}

/// `OlderMail.pageSize`, which the UI test target does not compile.
private enum OlderMailPage {
    static let size = 50
}
