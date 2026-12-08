import XCTest

/// The sidebar and list widths set by dragging the dividers come back after
/// a relaunch. The first launch clears the saved widths
/// (`UITestLaunchDefaults`); the relaunch asks to keep them.
final class SplitColumnsRestoreUITests: XCTestCase {
    private func launch(keepDefaults: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        if keepDefaults { app.launchEnvironment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] = "1" }
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-accentColor", "", "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO", "-sidebarHidden", "NO"]
        app.launch()
        return app
    }

    private func dividers(_ window: XCUIElement) -> [XCUIElement] {
        window.splitters.allElementsBoundByIndex.filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    /// Divider x positions relative to the window's left edge.
    private func positions(_ window: XCUIElement) -> [CGFloat] {
        dividers(window).map { $0.frame.midX - window.frame.minX }
    }

    func testDraggedColumnWidthsSurviveARelaunch() {
        let first = launch()
        addTeardownBlock { first.terminate() }
        let window = first.windows.firstMatch
        XCTAssertTrue(window.appears(timeout: 10))
        first.activate()
        let initial = positions(window)
        XCTAssertEqual(initial.count, 2, "the two dividers")

        func drag(_ index: Int, by dx: CGFloat) {
            let c = dividers(window)[index].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            c.drag(to: c.withOffset(CGVector(dx: dx, dy: 0)))
        }
        drag(1, by: -60)
        drag(0, by: 50)
        let after = positions(window)
        XCTAssertEqual(after.count, 2)
        XCTAssertGreaterThan(after[0], initial[0] + 20, "divider 0 moved: \(initial) -> \(after)")
        XCTAssertLessThan(after[1] - after[0], initial[1] - initial[0] - 20,
                          "divider 1 moved: \(initial) -> \(after)")
        let frame = window.frame
        first.terminate()

        let second = launch(keepDefaults: true)
        addTeardownBlock { second.terminate() }
        let reopened = second.windows.firstMatch
        XCTAssertTrue(reopened.appears(timeout: 10))
        XCTAssertEqual(reopened.frame.width, frame.width, accuracy: 2, "same window")
        let restored = positions(reopened)
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored[0], after[0], accuracy: 2, "sidebar width: \(after) -> \(restored)")
        XCTAssertEqual(restored[1], after[1], accuracy: 2, "list width: \(after) -> \(restored)")
    }
}
