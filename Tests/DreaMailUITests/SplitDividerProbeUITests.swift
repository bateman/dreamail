import XCTest

/// TEMPORARY probe, removed before review: is the first drag of a divider
/// after launch lost when it reaches the split view as a single quick step?
/// (SplitDividerUITests:76 and ChatPanelUITests:242 on CI, December 2026:
/// a 30 pt drag in 60 ms left the sidebar | list divider where it was.)
/// A: the quick drag is the first divider drag of the launch.
/// B: the same quick drag after a slow drag of the other divider.
final class SplitDividerProbeUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO",
                                "-sidebarHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "composeButton").firstMatch
            .waitForExistence(timeout: 10), "the sidebar is open")
        return app
    }

    private func dividers(_ app: XCUIApplication) -> [XCUIElement] {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    /// Mouse down, then one fast move and release: a single drag step.
    private func quickDrag(_ divider: XCUIElement, by dx: CGFloat) {
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                    withVelocity: XCUIGestureVelocity(10000), thenHoldForDuration: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    private func slowDrag(_ divider: XCUIElement, by dx: CGFloat) {
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                    withVelocity: XCUIGestureVelocity(100), thenHoldForDuration: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    func testA_QuickFirstDragOfTheSidebarDivider() {
        let app = launch()
        let found = dividers(app)
        guard found.count == 2 else { return XCTFail("found \(found.count) dividers") }
        let before = found[0].frame.minX
        quickDrag(found[0], by: -30)
        let after = dividers(app).first?.frame.minX ?? before
        print("SplitDividerProbe A: \(before) -> \(after)")
        XCTAssertNotEqual(after, before, accuracy: 5, "A: the first, quick drag moved the divider")
    }

    /// Control: the same first drag of divider 0, slow, held before release.
    func testC_SlowFirstDragOfTheSidebarDivider() {
        let app = launch()
        let found = dividers(app)
        guard found.count == 2 else { return XCTFail("found \(found.count) dividers") }
        let before = found[0].frame.minX
        slowDrag(found[0], by: -30)
        let after = dividers(app).first?.frame.minX ?? before
        print("SplitDividerProbe C: \(before) -> \(after)")
        XCTAssertNotEqual(after, before, accuracy: 5, "C: the first, slow drag moved the divider")
    }

    /// The drag SplitDividerUITests makes (XCUICoordinate.drag(to:), 500 pt/s,
    /// no hold), as the first drag of divider 0.
    func testD_TestStyleFirstDragOfTheSidebarDivider() {
        let app = launch()
        let found = dividers(app)
        guard found.count == 2 else { return XCTFail("found \(found.count) dividers") }
        let before = found[0].frame.minX
        let start = found[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.drag(to: start.withOffset(CGVector(dx: -30, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let after = dividers(app).first?.frame.minX ?? before
        print("SplitDividerProbe D: \(before) -> \(after)")
        XCTAssertNotEqual(after, before, accuracy: 5, "D: the test-style first drag moved the divider")
    }
}
