import XCTest

/// Dragging one divider of the three-pane layout changes only the two columns
/// beside it: 2|3 keeps the sidebar's width, 1|2 keeps the reading pane's.
/// Demo inbox; the three-pane threshold is lowered for the 1024 pt CI screen.
final class SplitDividerUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        return app
    }

    private func dividers(_ app: XCUIApplication) -> [XCUIElement] {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    private func drag(_ divider: XCUIElement, by dx: CGFloat) {
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.2,
                    thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)))
    }

    /// XCUI exposes only the list | reading pane divider (2|3) as a splitter on
    /// CI; the sidebar | list one (1|2) is not reachable, so it is checked by hand.
    func testListPaneDividerKeepsSidebarWidth() {
        let app = launch()
        let sidebarAnchor = app.descendants(matching: .any).matching(identifier: "composeButton").firstMatch
        XCTAssertTrue(sidebarAnchor.waitForExistence(timeout: 5))
        let found = dividers(app)
        guard found.count == 1 else {
            XCTFail("Expected the list | pane divider, found \(found.count): "
                    + app.windows.firstMatch.splitters.allElementsBoundByIndex.map { "\($0.frame)" }.joined(separator: ", "))
            return
        }
        let dividerBefore = found[0].frame.minX
        let sidebarBefore = sidebarAnchor.frame
        drag(found[0], by: -60)
        let moved = dividers(app)
        XCTAssertEqual(moved.count, 1)
        XCTAssertNotEqual(moved[0].frame.minX, dividerBefore, accuracy: 5, "the divider did not move")
        XCTAssertEqual(sidebarAnchor.frame.minX, sidebarBefore.minX, accuracy: 1, "dragging 2|3 moved the sidebar")
        XCTAssertEqual(sidebarAnchor.frame.width, sidebarBefore.width, accuracy: 1, "dragging 2|3 resized the sidebar")
    }
}
