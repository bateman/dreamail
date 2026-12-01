import XCTest

/// The Calendar side panel (DEC-111). Needs a build with
/// `DREAMAIL_CALENDAR=YES`: it runs only in CI's Calendar UI job
/// (`make ui-test UI_CALENDAR=1`), never in the default shards, which build
/// with the switch off (.github/scripts/ui-shards.py leaves this folder out).
///
/// - The toggle stays at the window's top-right, the last toolbar item, in
///   every layout, with the panel open and closed.
/// - Opening and closing never change the layout mode or the sidebar's width;
///   the list and the conversation give the width in proportion and get it
///   back on close.
/// - With the panel open, each divider still moves only its neighbours.
/// - The panel's own edge resizes it, and the width persists.
///
/// Demo inbox; the three-pane threshold is lowered for the 1,024 pt CI screen,
/// and so is the conversation's minimum beside the panel (360 pt), or the
/// panel could only overlay there.
final class CalendarPanelUITests: XCTestCase {
    private func launch(env: [String: String] = [:], args: [String] = [],
                        keepDefaults: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        if keepDefaults { app.launchEnvironment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] = "1" }
        for (key, value) in env { app.launchEnvironment[key] = value }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"] + args
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func button(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch
    }

    private func panel(_ app: XCUIApplication) -> XCUIElement { element(app, "calendarPanel") }

    private func dividers(_ app: XCUIApplication) -> [XCUIElement] {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    private func drag(_ start: XCUICoordinate, by dx: CGFloat) {
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    private func drag(_ divider: XCUIElement, by dx: CGFloat) {
        drag(divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), by: dx)
    }

    private func toggle(_ app: XCUIApplication, open: Bool, byKey: Bool = false) {
        if byKey {
            app.typeKey("k", modifierFlags: [.command, .option])
        } else {
            button(app).click()
        }
        if open {
            XCTAssertTrue(panel(app).appears(timeout: 5), "the panel opened")
        } else {
            XCTAssertTrue(UITestWait.until(5) { !self.panel(app).exists }, "the panel closed")
        }
        // The panel places itself on the next turns (and moves divider 1).
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    // MARK: The button

    /// At the window's top-right, and no toolbar button to its right.
    private func assertAtTopRight(_ app: XCUIApplication, _ when: String,
                                  file: StaticString = #filePath, line: UInt = #line) -> CGRect {
        let window = app.windows.firstMatch
        let toggle = button(app)
        XCTAssertTrue(toggle.appears(timeout: 5), "\(when): the Calendar button is there", file: file, line: line)
        let frame = toggle.frame
        XCTAssertLessThan(window.frame.maxX - frame.maxX, 60,
                          "\(when): at the window's right edge (\(frame), window \(window.frame))",
                          file: file, line: line)
        XCTAssertLessThan(frame.minY - window.frame.minY, 60,
                          "\(when): in the toolbar (\(frame), window \(window.frame))", file: file, line: line)
        let right = window.buttons.allElementsBoundByIndex.filter {
            $0.frame.minX >= frame.maxX - 1 && $0.frame.midY > frame.minY
                && $0.frame.midY < frame.maxY && $0.exists && $0.isHittable
        }
        XCTAssertTrue(right.isEmpty, "\(when): the last toolbar item, but "
                      + right.map { "\($0.identifier)/\($0.label)" }.joined(separator: ", ")
                      + " is to its right", file: file, line: line)
        return frame
    }

    /// Opening and closing leave the button where it is.
    private func assertButtonStill(_ app: XCUIApplication, _ when: String) {
        let closed = assertAtTopRight(app, "\(when), closed")
        toggle(app, open: true)
        let opened = assertAtTopRight(app, "\(when), open")
        XCTAssertEqual(opened.minX, closed.minX, accuracy: 1, "\(when): opening moved the button")
        XCTAssertEqual(opened.minY, closed.minY, accuracy: 1, "\(when): opening moved the button")
        toggle(app, open: false)
        let again = assertAtTopRight(app, "\(when), closed again")
        XCTAssertEqual(again.minX, closed.minX, accuracy: 1, "\(when): closing moved the button")
    }

    func testButtonStaysAtTopRightInThreePanesAndFocus() {
        let app = launch(args: ["-readingPaneHidden", "NO"])
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        XCTContext.runActivity(named: "Three panes") { _ in assertButtonStill(app, "three panes") }
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
        XCTContext.runActivity(named: "Three panes, a conversation open") { _ in
            assertButtonStill(app, "three panes with a conversation")
        }
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(app.buttons["exitFocusButton"].appears(timeout: 5), "focus")
        XCTContext.runActivity(named: "Focus") { _ in assertButtonStill(app, "focus") }
    }

    func testButtonStaysAtTopRightWithTheListOnly() {
        let app = launch(args: ["-readingPaneHidden", "YES"])
        XCTAssertTrue(element(app, "threadRow.you@example.com:t1").appears(timeout: 10))
        assertButtonStill(app, "list only")
    }

    func testButtonStaysAtTopRightInCompactLayout() {
        // A threshold no CI screen reaches: compact whenever a conversation
        // is open.
        let app = launch(env: ["DREAMAIL_THREE_PANE_MIN_WIDTH": "4000"],
                         args: ["-readingPaneHidden", "NO"])
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.appears(timeout: 3) { back.click() }
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        assertButtonStill(app, "compact, list")
        row.click()
        XCTAssertTrue(back.appears(timeout: 5), "compact: the conversation replaces the list")
        assertButtonStill(app, "compact, conversation")
        // Opening keeps the compact layout.
        toggle(app, open: true)
        XCTAssertTrue(back.exists, "opening the panel left the compact layout")
        toggle(app, open: false)
    }

    // MARK: Widths

    private struct Columns {
        var sidebarMinX: CGFloat
        var sidebarWidth: CGFloat
        var divider0: CGFloat
        var divider1: CGFloat
        /// Where the reading pane's column starts.
        var columnMinX: CGFloat
        var list: CGFloat
        var pane: CGFloat
    }

    private func columns(_ app: XCUIApplication, _ when: String) -> Columns? {
        let found = dividers(app)
        guard found.count == 2 else {
            XCTFail("\(when): expected two dividers (three panes), found \(found.count)")
            return nil
        }
        let anchor = element(app, "composeButton")
        let window = app.windows.firstMatch
        return Columns(sidebarMinX: anchor.frame.minX, sidebarWidth: anchor.frame.width,
                       divider0: found[0].frame.minX, divider1: found[1].frame.minX,
                       columnMinX: found[1].frame.maxX,
                       list: found[1].frame.minX - found[0].frame.maxX,
                       pane: window.frame.maxX - found[1].frame.maxX)
    }

    /// Three panes with the sidebar open and the conversation's minimum at
    /// 100 pt, the list made wide enough that it gives its full share.
    private func launchThreePanes() -> XCUIApplication? {
        let app = launch(env: ["DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "100"],
                         args: ["-readingPaneHidden", "NO", "-sidebarHidden", "NO",
                                "-calendarPanelWidth", "260"])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 10), "the sidebar is open")
        guard let before = columns(app, "launch") else { return nil }
        // 72 % list: 260 pt then come 72 % from the list without taking it
        // below its 420 pt minimum (list + pane is about 900 pt on CI).
        let total = before.list + before.pane
        drag(dividers(app)[1], by: (0.72 * total - before.list).rounded())
        return app
    }

    func testOpeningAndClosingKeepTheSidebarAndTheLayout() {
        guard let app = launchThreePanes(), let before = columns(app, "before") else { return }
        let buttonBefore = button(app).frame
        toggle(app, open: true, byKey: true)
        guard let open = columns(app, "open") else { return }
        let panelFrame = panel(app).frame
        // Same mode: still three panes, the sidebar untouched.
        XCTAssertEqual(open.sidebarMinX, before.sidebarMinX, accuracy: 1, "opening moved the sidebar")
        XCTAssertEqual(open.sidebarWidth, before.sidebarWidth, accuracy: 1, "opening resized the sidebar")
        XCTAssertEqual(open.divider0, before.divider0, accuracy: 1, "opening moved the sidebar | list divider")
        // Pushed: the list gave part of the width.
        XCTAssertLessThan(open.divider1, before.divider1 - 20, "the list gave nothing: \(before) -> \(open)")
        XCTAssertGreaterThanOrEqual(open.list, 420 - 1, "the list went below its minimum")
        // In proportion: the conversation beside the panel and the list keep
        // their ratio.
        let conversation = panelFrame.minX - open.columnMinX
        XCTAssertGreaterThan(conversation, 0)
        XCTAssertEqual(open.list / conversation, before.list / before.pane, accuracy: 0.03,
                       "list and conversation lost their proportion: \(before), \(open), panel \(panelFrame)")
        XCTAssertEqual(button(app).frame.minX, buttonBefore.minX, accuracy: 1, "the button moved")
        // Closing gives each its width back.
        toggle(app, open: false, byKey: true)
        guard let closed = columns(app, "closed") else { return }
        XCTAssertEqual(closed.sidebarMinX, before.sidebarMinX, accuracy: 1, "closing moved the sidebar")
        XCTAssertEqual(closed.sidebarWidth, before.sidebarWidth, accuracy: 1, "closing resized the sidebar")
        XCTAssertEqual(closed.divider0, before.divider0, accuracy: 1)
        XCTAssertEqual(closed.list, before.list, accuracy: 2, "the list did not get its width back")
        XCTAssertEqual(closed.pane, before.pane, accuracy: 2, "the pane did not get its width back")
    }

    /// C-100 with the panel open: 1|2 keeps the reading pane's column (and
    /// the panel), 2|3 keeps the sidebar.
    func testDividersStillMoveOnlyTheirNeighboursWithThePanelOpen() {
        guard let app = launchThreePanes() else { return }
        toggle(app, open: true)
        guard let open = columns(app, "open") else { return }
        let panelWidth = panel(app).frame.width
        drag(dividers(app)[0], by: -30)
        guard let afterFirst = columns(app, "after 1|2") else { return }
        XCTAssertNotEqual(afterFirst.divider0, open.divider0, accuracy: 5, "the 1|2 divider did not move")
        XCTAssertEqual(afterFirst.pane, open.pane, accuracy: 1, "dragging 1|2 moved the reading pane")
        XCTAssertEqual(panel(app).frame.width, panelWidth, accuracy: 1, "dragging 1|2 resized the panel")
        drag(dividers(app)[1], by: -40)
        guard let afterSecond = columns(app, "after 2|3") else { return }
        XCTAssertEqual(afterSecond.sidebarMinX, afterFirst.sidebarMinX, accuracy: 1, "dragging 2|3 moved the sidebar")
        XCTAssertEqual(afterSecond.sidebarWidth, afterFirst.sidebarWidth, accuracy: 1,
                       "dragging 2|3 resized the sidebar")
        XCTAssertTrue(panel(app).exists, "the panel is still open")
    }

    /// Leaving three panes with the panel pushed (focus and back) gives the
    /// list its width back: after closing, the list is as wide as before.
    func testFocusRoundTripKeepsTheListWidth() {
        guard let app = launchThreePanes() else { return }
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        guard let before = columns(app, "before") else { return }
        toggle(app, open: true)
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(app.buttons["exitFocusButton"].appears(timeout: 5), "focus")
        XCTAssertTrue(panel(app).appears(timeout: 5), "the panel stays open in focus")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(UITestWait.until(5) { self.dividers(app).count == 2 }, "back to three panes")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        toggle(app, open: false)
        guard let after = columns(app, "after") else { return }
        XCTAssertEqual(after.sidebarWidth, before.sidebarWidth, accuracy: 1, "the round trip resized the sidebar")
        XCTAssertEqual(after.list, before.list, accuracy: 2, "the round trip left the list narrower")
    }

    /// Divider 1 dragged right under a pushed panel squeezes the
    /// conversation: the panel turns into an overlay, the sidebar stays.
    func testDraggingTheListWiderTurnsThePanelIntoAnOverlay() {
        guard let app = launchThreePanes() else { return }
        toggle(app, open: true)
        guard let open = columns(app, "open") else { return }
        drag(dividers(app)[1], by: 160)
        guard let after = columns(app, "after") else { return }
        XCTAssertEqual(after.sidebarMinX, open.sidebarMinX, accuracy: 1, "the drag moved the sidebar")
        XCTAssertEqual(after.sidebarWidth, open.sidebarWidth, accuracy: 1, "the drag resized the sidebar")
        XCTAssertTrue(panel(app).exists, "the panel is still open")
        XCTAssertGreaterThan(panel(app).frame.minX, after.columnMinX, "the panel lies over the reading pane")
    }

    /// The panel's leading edge widens it; the sidebar stays; the width is
    /// kept across close, reopen and relaunch.
    func testPanelEdgeResizesAndTheWidthPersists() {
        // List only with the sidebar collapsed to its icon strip: the list
        // column has room for the panel and 40 pt more above its 420 pt.
        let app = launch(args: ["-readingPaneHidden", "YES"])
        let strip = element(app, "sidebarStrip")
        XCTAssertTrue(strip.appears(timeout: 10), "the sidebar is collapsed")
        toggle(app, open: true)
        let sidebar = strip.frame
        let before = panel(app).frame
        let edge = panel(app).coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 2, dy: 0))
        drag(edge, by: -40)
        XCTAssertEqual(panel(app).frame.width, before.width + 40, accuracy: 3,
                       "the edge drag did not widen the panel (\(before) -> \(panel(app).frame))")
        XCTAssertEqual(strip.frame.minX, sidebar.minX, accuracy: 1, "resizing the panel moved the sidebar")
        XCTAssertEqual(strip.frame.width, sidebar.width, accuracy: 1, "resizing the panel resized the sidebar")
        let width = panel(app).frame.width
        toggle(app, open: false)
        toggle(app, open: true)
        XCTAssertEqual(panel(app).frame.width, width, accuracy: 1, "reopened at another width")
        // Open state and width survive a relaunch.
        app.terminate()
        let again = launch(args: ["-readingPaneHidden", "YES"], keepDefaults: true)
        XCTAssertTrue(panel(again).appears(timeout: 10), "the panel reopened after relaunch")
        XCTAssertTrue(UITestWait.until(5) { abs(self.panel(again).frame.width - width) < 1.5 },
                      "the width did not persist (\(width) -> \(panel(again).frame.width))")
        toggle(again, open: false)
    }

    /// With the stock 360 pt conversation minimum, the CI screen leaves the
    /// list and the pane less than 260 pt to give: the panel overlays and
    /// nothing is resized. (Where they can give it, it pushes, and divider 1
    /// moves: the test checks whichever the measured room calls for.)
    func testOverlayWhenTheColumnsCannotGiveTheWidth() {
        let app = launch(args: ["-readingPaneHidden", "NO", "-sidebarHidden", "NO"])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 10), "the sidebar is open")
        guard let before = columns(app, "before") else { return }
        let room = max(0, before.list - 420) + max(0, before.pane - 360)
        toggle(app, open: true)
        guard let open = columns(app, "open") else { return }
        XCTAssertEqual(open.sidebarWidth, before.sidebarWidth, accuracy: 1, "opening resized the sidebar")
        XCTAssertEqual(open.divider0, before.divider0, accuracy: 1)
        if room < 260 {
            XCTAssertEqual(open.divider1, before.divider1, accuracy: 1, "an overlay must resize nothing")
            XCTAssertGreaterThan(panel(app).frame.minX, open.divider1, "over the reading pane")
        } else {
            XCTAssertLessThanOrEqual(open.divider1, before.divider1 + 1)
        }
        toggle(app, open: false)
        guard let closed = columns(app, "closed") else { return }
        XCTAssertEqual(closed.divider1, before.divider1, accuracy: 2)
        XCTAssertEqual(closed.sidebarWidth, before.sidebarWidth, accuracy: 1)
    }
}
