import XCTest

/// TEMPORARY probe (test/fix-divider-drag-flake), removed before review.
/// Is the first sidebar | list drag lost when its events reach the app in one
/// burst, because the main thread is busy when the mouse goes down? The app
/// blocks its main thread for DREAMAIL_PROBE_STALL_MS at the first mouse down
/// on the split (UI test builds only). Reports, never fails on the outcome:
/// the probe workflow counts the lines.
final class SplitDividerStallProbeUITests: XCTestCase {
    private func launch(stallMilliseconds: Int) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchEnvironment["DREAMAIL_PROBE_STALL_MS"] = "\(stallMilliseconds)"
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

    private func probe(_ app: XCUIApplication) -> String {
        let element = app.descendants(matching: .any).matching(identifier: "splitDividerProbe").firstMatch
        return element.exists ? (element.value as? String ?? "no value") : "no probe"
    }

    /// The first drag of divider 0. `anchoredToApp`: from a point of the
    /// window computed before the gesture, so XCUITest resolves only the
    /// window, not the splitter, between its idle wait and the mouse down.
    private func firstDrag(stallMilliseconds: Int, anchoredToApp: Bool = false) {
        let app = launch(stallMilliseconds: stallMilliseconds)
        let found = dividers(app)
        guard found.count == 2 else { return XCTFail("found \(found.count) dividers") }
        let before = found[0].frame.minX
        let start: XCUICoordinate
        if anchoredToApp {
            let frame = found[0].frame
            let window = app.windows.firstMatch
            let origin = window.frame.origin
            start = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.midY - origin.y))
        } else {
            start = found[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
        start.drag(to: start.withOffset(CGVector(dx: -30, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let after = dividers(app).first?.frame.minX ?? before
        let moved = abs(after - before) > 5 ? "MOVED" : "LOST"
        let kind = anchoredToApp ? "app" : "element"
        print("SplitDividerStallProbe stall=\(stallMilliseconds) \(kind) \(moved) \(before) -> \(after): \(probe(app))")
    }

    func testElementAnchoredFirstDrag() { firstDrag(stallMilliseconds: 0) }

    func testAppAnchoredFirstDrag() { firstDrag(stallMilliseconds: 0, anchoredToApp: true) }

    /// With the main thread blocked 300 ms at the mouse down: lost before
    /// (9 of 10, run 47333173705), whatever the anchor.
    func testAppAnchoredStalledFirstDrag() { firstDrag(stallMilliseconds: 300, anchoredToApp: true) }
}
