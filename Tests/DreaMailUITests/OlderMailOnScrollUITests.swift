import XCTest

/// DEC-124: scrolling to the end of the Inbox loads older conversations from
/// Gmail, past the sync window. The demo serves two fictional older pages
/// (`DREAMAIL_DEMO_OLDER=1`, `DemoSeed.olderPage`), dated 120 days ago and
/// older; no network.
final class OlderMailOnScrollUITests: XCTestCase {
    /// A fixed point over the thread list, taken at launch while the first
    /// row is on screen. The wheel goes here, never to a row: a row scrolled
    /// out of view has a zero frame and no hit point.
    private var listPoint: XCUICoordinate!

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
        let window = app.windows.firstMatch
        let anyRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
        XCTAssertTrue(anyRow.appears(timeout: 10))
        XCTAssertTrue(UITestWait.until(5) { anyRow.isHittable }, "the first row is on screen")
        let rowFrame = anyRow.frame
        listPoint = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: rowFrame.midX - window.frame.minX,
                                 dy: rowFrame.midY - window.frame.minY + 40))
        return app
    }

    private func row(_ app: XCUIApplication, _ thread: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(thread)").firstMatch
    }

    /// Scrolls the thread list down until `element` exists.
    private func scroll(_ app: XCUIApplication, until element: XCUIElement) -> Bool {
        UITestWait.until(60) {
            if element.exists { return true }
            listPoint.scroll(byDeltaX: 0, deltaY: -2_000)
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
        // Each conversation once: one row (its outermost element) for the
        // last one. The last reload can move the list and drop the row from
        // the tree for a moment: bring it back and count again; a duplicate
        // still counts two.
        var count = 0
        XCTAssertTrue(UITestWait.until(20) {
            let rows = app.descendants(matching: .any)
                .matching(identifier: "threadRow.you@example.com:\(last)").allElementsBoundByIndex
            // Each frame is read once: a row still moving would otherwise
            // "contain" its own earlier frame and drop out of the count.
            let frames = rows.map(\.frame)
            let outer = frames.filter { f in !frames.contains { $0 != f && $0.contains(f) } }
            count = Set(outer.map { "\($0)" }).count
            if count == 0 { _ = self.scroll(app, until: self.row(app, last)) }
            return count == 1
        }, "\(last) shown \(count) times")
    }

    /// As Gmail web: a click on the current folder brings the list back to
    /// its first row; the older pages stay loaded. Read from the list's
    /// vertical scroll bar (0 at the top): a few queries, where checking
    /// rows one by one is slow with 150 of them.
    func testClickOnCurrentFolderScrollsBackToTheTop() {
        let app = launch()
        let window = app.windows.firstMatch
        let listX = listPoint.screenPoint.x
        XCTAssertTrue(scroll(app, until: row(app, "older\(OlderMailPage.size * 2 - 1)")),
                      "the older pages did not load")
        // The thread list's bar: vertical, right of the rows' middle.
        func listBar() -> XCUIElement? {
            window.scrollBars.allElementsBoundByIndex
                .filter { $0.frame.height > $0.frame.width && $0.frame.minX > listX }
                .max { $0.frame.height < $1.frame.height }
        }
        func position() -> Double? {
            guard let bar = listBar() else { return nil }
            if let n = bar.value as? NSNumber { return n.doubleValue }
            return (bar.value as? String).flatMap(Double.init)
        }
        XCTAssertTrue(UITestWait.until(60) {
            if let p = position(), p > 0.95 { return true }
            listPoint.scroll(byDeltaX: 0, deltaY: -5_000)
            return (position() ?? 0) > 0.95
        }, "the list did not reach its end; bar \(String(describing: position())), "
            + "bars \(window.scrollBars.allElementsBoundByIndex.map(\.frame))")
        let inbox = app.descendants(matching: .any).matching(identifier: "sidebar.inbox").firstMatch
        guard inbox.appears(timeout: 5) else { return XCTFail("no sidebar Inbox row") }
        inbox.click()
        if !UITestWait.until(10, { (position() ?? 1) < 0.02 }) {
            // Who moved the list after the scroll to the top: the app's
            // breadcrumbs (UI tests only), the scroll entries and their stacks.
            let log = NSPasteboard(name: NSPasteboard.Name("io.github.bateman.dreamail.uitest.breadcrumbs"))
                .string(forType: .string) ?? "(no breadcrumbs)"
            let entries = log.components(separatedBy: "=== ")
                .filter { $0.hasPrefix("list ") || $0.hasPrefix("sidebar press") || $0.hasPrefix("sidebar reselect") }
            let first = entries.lastIndex { $0.hasPrefix("sidebar press") } ?? 0
            let tail = "\(entries.count) entries\n=== "
                + entries.dropFirst(first).prefix(6).joined(separator: "=== ")
            XCTFail("the list is not back at the top after a click on the current folder "
                    + "(bar \(String(describing: position()))). Breadcrumbs:\n\(tail.prefix(6_000))")
        }
        XCTAssertTrue(scroll(app, until: row(app, "older\(OlderMailPage.size * 2 - 1)")),
                      "the loaded older pages are gone after going back to the top")
    }
}

/// `OlderMail.pageSize`, which the UI test target does not compile.
private enum OlderMailPage {
    static let size = 50
}
