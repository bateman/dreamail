import XCTest

/// Dragging one divider of the three-pane layout changes only the two columns
/// beside it: 2|3 keeps the sidebar's width, 1|2 keeps the reading pane's.
/// A window resize afterwards still goes to the reading pane, as on main.
/// Demo inbox; the three-pane threshold is lowered for the 1024 pt CI screen.
final class SplitDividerUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        // Start from the default column widths, whatever an earlier test of
        // the run left (macOS 27 keeps them across launches).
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

    /// TEMP probe (test/fix-divider-drag-flake): the app's log of the split's
    /// resizes and of the mouse down/up around a drag.
    private func probe(_ app: XCUIApplication) -> String {
        let element = app.descendants(matching: .any).matching(identifier: "splitDividerProbe").firstMatch
        return element.exists ? (element.value as? String ?? "no value") : "no probe"
    }

    private func drag(_ divider: XCUIElement, by dx: CGFloat) {
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.drag(to: start.withOffset(CGVector(dx: dx, dy: 0)))
    }

    /// 1|2 must leave the reading pane alone; 2|3 must leave the sidebar alone.
    /// 1|2 goes first, 30 pt to the left (the list grows). 2|3 then goes far to
    /// the left: the list reaches its minimum, and without the fix the rest of
    /// the drag moves the sidebar (measured on the baseline).
    func testDividersChangeOnlyTheirNeighbours() {
        let app = launch()
        let window = app.windows.firstMatch
        let anchor = app.descendants(matching: .any).matching(identifier: "composeButton").firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 10), "the sidebar is open")
        // Room for the window resize at the end: a window as wide as the
        // screen cannot grow. Whether it starts so depends on the frame an
        // earlier test of the shard left; narrowing first (down to the app's
        // minimum at most) makes the test independent of that order.
        let rightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        rightEdge.drag(to: rightEdge.withOffset(CGVector(dx: -50, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        var found = dividers(app)
        guard found.count == 2 else {
            XCTFail("expected the sidebar | list and list | pane dividers, found \(found.count) (window \(window.frame)): "
                    + window.splitters.allElementsBoundByIndex.map { "\($0.frame)" }.joined(separator: ", "))
            return
        }
        func report(_ when: String) {
            let d = dividers(app).map { $0.frame }
            print("SplitDivider [\(when)]: window \(window.frame), dividers \(d), sidebar \(anchor.frame)")
        }
        report("before")
        // 1|2: the reading pane keeps its width.
        let paneBefore = window.frame.maxX - found[1].frame.maxX
        let firstBefore = found[0].frame.minX
        drag(found[0], by: -30)
        found = dividers(app)
        report("after 1|2 drag")
        XCTAssertEqual(found.count, 2)
        print("SplitDividerProbe [1|2]: \(probe(app))")
        XCTAssertNotEqual(found[0].frame.minX, firstBefore, accuracy: 5, "the 1|2 divider did not move; probe: \(probe(app))")
        XCTAssertEqual(window.frame.maxX - found[1].frame.maxX, paneBefore, accuracy: 1,
                       "dragging 1|2 moved the reading pane (\(paneBefore) -> \(window.frame.maxX - found[1].frame.maxX))")
        // 2|3: the sidebar keeps its width.
        let sidebarBefore = anchor.frame
        let dividerBefore = found[1].frame.minX
        drag(found[1], by: -200)
        found = dividers(app)
        report("after 2|3 drag")
        XCTAssertEqual(found.count, 2)
        XCTAssertNotEqual(found[1].frame.minX, dividerBefore, accuracy: 5, "the 2|3 divider did not move")
        XCTAssertEqual(anchor.frame.minX, sidebarBefore.minX, accuracy: 1, "dragging 2|3 moved the sidebar")
        XCTAssertEqual(anchor.frame.width, sidebarBefore.width, accuracy: 1, "dragging 2|3 resized the sidebar")
        // A window resize after the drags: the priorities are back, so the
        // reading pane takes the change, as on main, and the sidebar and the
        // list keep their widths.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        // First make room to grow: the window can open at the screen's full
        // visible width (as on some runners), where the edge drag below
        // could not widen it. Narrowed to its minimum (900 + the rail),
        // it has room to grow again on the runner screens seen so far.
        let shrinkEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        shrinkEdge.drag(to: shrinkEdge.withOffset(CGVector(dx: -150, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        found = dividers(app)
        report("after window shrink")
        XCTAssertEqual(found.count, 2)
        guard found.count == 2 else { return }
        let frameBefore = window.frame
        let sidebarAtResize = anchor.frame
        let dividersAtResize = found.map { $0.frame.minX }
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -1, dy: 0))
        edge.drag(to: edge.withOffset(CGVector(dx: 50, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        found = dividers(app)
        report("after window resize")
        let grown = window.frame.width - frameBefore.width
        XCTAssertGreaterThan(grown, 10, "the window grew from its right edge (\(frameBefore) -> \(window.frame))")
        XCTAssertEqual(found.count, 2)
        guard found.count == 2 else { return }
        XCTAssertEqual(anchor.frame.minX, sidebarAtResize.minX, accuracy: 1, "the window resize moved the sidebar")
        XCTAssertEqual(found[0].frame.minX, dividersAtResize[0], accuracy: 1, "the window resize resized the sidebar")
        XCTAssertEqual(found[1].frame.minX, dividersAtResize[1], accuracy: 1,
                       "the window resize moved the list | pane divider: the reading pane did not take the change")
    }
}
