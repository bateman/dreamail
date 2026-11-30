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

    func testEachDividerChangesOnlyItsNeighbours() {
        let app = launch()
        let window = app.windows.firstMatch
        var found = dividers(app)
        guard found.count == 2 else {
            XCTFail("Expected 2 dividers in three-pane mode, found \(found.count): "
                    + app.windows.firstMatch.splitters.allElementsBoundByIndex.map { "\($0.frame)" }.joined(separator: ", "))
            return
        }
        // 2|3: the sidebar keeps its width.
        let sidebarBefore = found[0].frame.minX - window.frame.minX
        drag(found[1], by: -60)
        found = dividers(app)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].frame.minX - window.frame.minX, sidebarBefore, accuracy: 1,
                       "dragging 2|3 moved the sidebar")
        // 1|2: the reading pane keeps its width.
        let detailBefore = window.frame.maxX - found[1].frame.maxX
        drag(found[0], by: 40)
        found = dividers(app)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(window.frame.maxX - found[1].frame.maxX, detailBefore, accuracy: 1,
                       "dragging 1|2 moved the reading pane")
    }
}
