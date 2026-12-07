import XCTest

/// A narrow middle column puts the filter chips that do not fit behind a "…"
/// button, "+ Filter" among them, instead of cutting the row. Demo inbox.
final class FilterBarOverflowUITests: XCTestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testNarrowListPutsTheRestBehindMore() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane", "-readingPaneHidden", "NO",
                                "-sidebarHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        app.activate()
        let more = element(app, "filterBar.more")
        func dividers() -> [XCUIElement] {
            window.splitters.allElementsBoundByIndex.filter { $0.exists && $0.frame.width < 20 }
                .sorted { $0.frame.minX < $1.frame.minX }
        }
        let wide = XCTAttachment(screenshot: window.screenshot())
        wide.name = "filter-bar-default"; wide.lifetime = .keepAlways; add(wide)
        // Narrow the list: the sidebar divider to the left, the pane divider
        // to the right, as far as the columns allow.
        var found = dividers()
        XCTAssertEqual(found.count, 2, "the two dividers")
        let second = found[1].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        second.drag(to: second.withOffset(CGVector(dx: -400, dy: 0)))
        found = dividers()
        let first = found[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        first.drag(to: first.withOffset(CGVector(dx: 400, dy: 0)))
        XCTAssertTrue(more.waitForExistence(timeout: 5), "the row has a … button when the column is narrow")
        XCTAssertTrue(more.isHittable, "the … button is not cut by the row: \(more.frame)")
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = "filter-bar-narrow"; shot.lifetime = .keepAlways; add(shot)
        more.click()
        XCTAssertTrue(app.menuItems["Filter"].waitForExistence(timeout: 5), "+ Filter is in the … menu")
        app.menuItems["Filter"].click()
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5), "it opens the filter popover")
    }
}
