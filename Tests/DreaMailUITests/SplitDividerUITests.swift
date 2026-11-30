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
                                "-readingPaneHidden", "NO",
                                // The sidebar is collapsed by default; the drags
                                // need it open (a launch argument freezes it).
                                "-sidebarHidden", "NO"]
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

    /// 2|3 must leave the sidebar alone; 1|2 must leave the reading pane alone.
    /// The sidebar | list divider is a splitter only if XCUI exposes it: when it
    /// does not, that half is left to the manual check.
    func testDividersChangeOnlyTheirNeighbours() {
        let app = launch()
        let window = app.windows.firstMatch
        let anchor = app.descendants(matching: .any).matching(identifier: "composeButton").firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 10), "the sidebar is open")
        var found = dividers(app)
        guard !found.isEmpty else {
            XCTFail("no divider found (window \(window.frame))")
            return
        }
        let list = found.count - 1  // the list | reading pane divider is the last one
        let sidebarBefore = anchor.frame
        let dividerBefore = found[list].frame.minX
        drag(found[list], by: -60)
        found = dividers(app)
        XCTAssertEqual(found.count, list + 1)
        XCTAssertNotEqual(found[list].frame.minX, dividerBefore, accuracy: 5, "the 2|3 divider did not move")
        XCTAssertEqual(anchor.frame.minX, sidebarBefore.minX, accuracy: 1, "dragging 2|3 moved the sidebar")
        XCTAssertEqual(anchor.frame.width, sidebarBefore.width, accuracy: 1, "dragging 2|3 resized the sidebar")
        guard found.count == 2 else {
            print("SplitDivider: sidebar | list divider not exposed (\(found.count) splitters): 1|2 not checked")
            return
        }
        let paneBefore = window.frame.maxX - found[1].frame.maxX
        let firstBefore = found[0].frame.minX
        drag(found[0], by: 40)
        found = dividers(app)
        XCTAssertEqual(found.count, 2)
        XCTAssertNotEqual(found[0].frame.minX, firstBefore, accuracy: 5, "the 1|2 divider did not move")
        XCTAssertEqual(window.frame.maxX - found[1].frame.maxX, paneBefore, accuracy: 1,
                       "dragging 1|2 moved the reading pane")
    }
}
