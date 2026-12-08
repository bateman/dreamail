import XCTest

/// The sidebar and list widths set by dragging the dividers come back after
/// a relaunch. The first launch clears the saved widths
/// (`UITestLaunchDefaults`); the relaunch asks to keep them.
final class SplitColumnsRestoreUITests: XCTestCase {
    private func launch(keepDefaults: Bool = false, dropAppKitFrames: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        if keepDefaults { app.launchEnvironment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] = "1" }
        // An empty value hides AppKit's saved subview frames for this launch.
        if dropAppKitFrames {
            app.launchArguments += ["-NSSplitView Subview Frames main-AppWindow-1, SidebarNavigationSplitView", "()"]
        }
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        // The three-pane threshold is lowered for the 1024 pt CI screen.
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
                                "-accentColor", "", "-threadOpenStyle", "readingPane",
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

    /// Polls until three reads 0.3 s apart agree (a drag or a launch settles).
    private func settled(_ window: XCUIElement) -> [CGFloat] {
        var last = positions(window), stable = 0
        let deadline = Date().addingTimeInterval(8)
        while stable < 3 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let now = positions(window)
            stable = now.count == 2 && now == last ? stable + 1 : 0
            last = now
        }
        return last
    }

    /// AppKit's own autosave of the split view's frames brought the list back
    /// only sometimes (CI run 48045283454: 500 pt saved, 420 pt back): the app
    /// keeps the widths itself, so they survive without it too.
    func testDraggedColumnWidthsSurviveARelaunchWithoutAppKitsFrames() {
        dragAndRelaunch(dropAppKitFrames: true)
    }

    func testDraggedColumnWidthsSurviveARelaunch() {
        dragAndRelaunch(dropAppKitFrames: false)
    }

    private func dragAndRelaunch(dropAppKitFrames: Bool) {
        continueAfterFailure = false
        let first = launch()
        addTeardownBlock { first.terminate() }
        let window = first.windows.firstMatch
        XCTAssertTrue(window.appears(timeout: 10))
        first.activate()
        // The window at its smallest, as on the 1024 pt CI screen: the drags
        // below leave room in every column (sidebar 200-400, list min 420).
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        corner.withOffset(CGVector(dx: -2, dy: -2)).drag(to: corner.withOffset(CGVector(dx: -600, dy: -2)))
        let initial = settled(window)
        XCTAssertEqual(initial.count, 2, "the two dividers")

        // A drag the system delivers late moves nothing (the known divider
        // input lag): one more try, as the drag itself is not what is tested.
        func drag(_ index: Int, by dx: CGFloat) {
            let before = settled(window)
            for _ in 0..<2 {
                let c = dividers(window)[index].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                c.drag(to: c.withOffset(CGVector(dx: dx, dy: 0)))
                if abs(settled(window)[index] - before[index]) >= 5 { return }
            }
        }
        drag(1, by: -30)
        _ = settled(window)
        drag(0, by: 30)
        let after = settled(window)
        XCTAssertEqual(after.count, 2)
        XCTAssertGreaterThan(after[0], initial[0] + 10, "divider 0 moved: \(initial) -> \(after)")
        XCTAssertLessThan(after[1] - after[0], initial[1] - initial[0] - 10,
                          "divider 1 moved: \(initial) -> \(after)")
        let frame = window.frame
        first.terminate()

        let second = launch(keepDefaults: true, dropAppKitFrames: dropAppKitFrames)
        addTeardownBlock { second.terminate() }
        let reopened = second.windows.firstMatch
        XCTAssertTrue(reopened.appears(timeout: 10))
        XCTAssertEqual(reopened.frame.width, frame.width, accuracy: 2, "same window")
        let restored = settled(reopened)
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored[0], after[0], accuracy: 2, "sidebar width: \(after) -> \(restored)")
        XCTAssertEqual(restored[1], after[1], accuracy: 2, "list width: \(after) -> \(restored)")
    }
}
