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
                        openStyle: String = "readingPane",
                        keepDefaults: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        // Default column widths at every launch (macOS 27 keeps them), but
        // for a relaunch that checks what the last one left.
        if keepDefaults { app.launchEnvironment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] = "1" }
        for (key, value) in env { app.launchEnvironment[key] = value }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", openStyle] + args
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

    /// "pushed" or "overlay" (the panel's placement element).
    private func placement(_ app: XCUIApplication) -> String {
        let element = element(app, "calendarPanelPlacement")
        return element.exists ? element.label : ""
    }

    private func quitAndWait(_ app: XCUIApplication) {
        // ⌘Q, not terminate(): the app's quit hooks must run.
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(UITestWait.until(10) { app.state == .notRunning }, "the app quit")
    }

    private func dividers(_ app: XCUIApplication) -> [XCUIElement] {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    private func drag(_ start: XCUICoordinate, by dx: CGFloat) {
        start.drag(to: start.withOffset(CGVector(dx: dx, dy: 0)))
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
            // What the app decided from (UI tests only), for the CI log.
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            let probe = element(app, "calendarPanelProbe")
            print("CalendarPanel probe: \(probe.exists ? probe.label : "none")")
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
        // One snapshot of the window's tree, not elements bound by index: a
        // layout still settling (the centre peek's card) added or removed
        // buttons between the query and the read, and index 40 was gone.
        var snapshot: XCUIElementSnapshot?
        XCTAssertTrue(UITestWait.until(5) {
            snapshot = try? window.snapshot()
            return snapshot != nil
        }, "\(when): the window's accessibility tree", file: file, line: line)
        let windowFrame = window.frame
        let right = (snapshot.map(Self.buttons(in:)) ?? []).filter {
            $0.frame.minX >= frame.maxX - 1 && $0.frame.midY > frame.minY && $0.frame.midY < frame.maxY
                // On screen in the window, as `isHittable` checked.
                && $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.maxX <= windowFrame.maxX + 1
        }
        XCTAssertTrue(right.isEmpty, "\(when): the last toolbar item, but "
                      + right.map { "\($0.identifier)/\($0.label)" }.joined(separator: ", ")
                      + " is to its right", file: file, line: line)
        return frame
    }

    /// Every button in a snapshot's tree.
    private static func buttons(in root: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
        var found: [XCUIElementSnapshot] = []
        var stack = [root]
        while let next = stack.popLast() {
            if next.elementType == .button { found.append(next) }
            stack += next.children
        }
        return found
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
    /// 20 pt, the list made wide enough that it gives its full share.
    private func launchThreePanes() -> XCUIApplication? {
        // The panel's minimum lowered to its pre-DEC-129 260 pt: the CI
        // screen leaves list and conversation about 720 pt, short of
        // 420 + 20 + 340, and these tests are about pushing.
        let app = launch(env: ["DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "20",
                               "DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "260"],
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
        XCTAssertEqual(placement(app), "pushed")
        // Same mode: still three panes, the sidebar untouched.
        XCTAssertEqual(open.sidebarMinX, before.sidebarMinX, accuracy: 1, "opening moved the sidebar")
        XCTAssertEqual(open.sidebarWidth, before.sidebarWidth, accuracy: 1, "opening resized the sidebar")
        XCTAssertEqual(open.divider0, before.divider0, accuracy: 1, "opening moved the sidebar | list divider")
        // Pushed: the list gave part of the width.
        XCTAssertLessThan(open.divider1, before.divider1 - 20, "the list gave nothing: \(before) -> \(open)")
        XCTAssertGreaterThanOrEqual(open.list, 420 - 1, "the list went below its minimum")
        // In proportion: the conversation beside the panel and the list keep
        // their ratio, unless one of them reached its minimum (420 pt, or
        // 20 pt here), where the other gives the rest. The CI window's width
        // decides which; the rule itself is in CalendarPanelLayoutTests.
        let conversation = panelFrame.minX - open.columnMinX
        XCTAssertGreaterThanOrEqual(conversation, 20 - 2, "the conversation went below its minimum")
        if open.list > 421, conversation > 22 {
            XCTAssertEqual(open.list / conversation, before.list / before.pane, accuracy: 0.03,
                           "list and conversation lost their proportion: \(before), \(open), panel \(panelFrame)")
        }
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
        // The baseline is a round trip with the panel closed: what the split
        // view itself does to the columns on the way back.
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(app.buttons["exitFocusButton"].appears(timeout: 5), "focus")
        app.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(UITestWait.until(5) { self.dividers(app).count == 2 }, "back to three panes")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let before = columns(app, "before") else { return }
        toggle(app, open: true)
        XCTAssertEqual(placement(app), "pushed")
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
        XCTAssertTrue(UITestWait.until(3) { self.placement(app) == "overlay" },
                      "the squeezed panel did not turn into an overlay: \(placement(app))")
        XCTAssertGreaterThan(panel(app).frame.minX, after.columnMinX, "the panel lies over the reading pane")
    }

    /// A window shrink under a pushed panel turns it into an overlay without
    /// touching the sidebar; closing still gives the list its width back.
    func testWindowShrinkTurnsThePanelIntoAnOverlayAndCloseRestoresTheList() {
        guard let app = launchThreePanes(), let before = columns(app, "before") else { return }
        toggle(app, open: true)
        XCTAssertEqual(placement(app), "pushed")
        guard let open = columns(app, "open") else { return }
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -1, dy: 0))
        // Shrink the conversation beside the panel (minimum 20 pt) to nothing:
        // its width depends on the screen (CI 1024 pt: 36 pt; a 1200-pt
        // window: 177 pt, where a fixed 120-pt drag left it pushed). At least
        // 120 pt: on CI the window fills the screen and an edge drag of 50
        // or 57 pt left it unresized (SplitDividerUITests' "before" frame,
        // train 43), while 120 and 150 pt shrank it.
        let conversation = open.pane - panel(app).frame.width
        drag(edge, by: -max(120, conversation + 20))
        XCTAssertTrue(UITestWait.until(3) { self.placement(app) == "overlay" },
                      "the shrink did not turn the panel into an overlay: \(placement(app))")
        guard let shrunk = columns(app, "shrunk") else { return }
        XCTAssertEqual(shrunk.sidebarMinX, open.sidebarMinX, accuracy: 1, "the shrink moved the sidebar")
        XCTAssertEqual(shrunk.sidebarWidth, open.sidebarWidth, accuracy: 1, "the shrink resized the sidebar")
        XCTAssertEqual(shrunk.list, open.list, accuracy: 1, "the shrink resized the list")
        toggle(app, open: false)
        guard let closed = columns(app, "closed") else { return }
        XCTAssertEqual(closed.list, before.list, accuracy: 2, "the list did not get its width back")
        XCTAssertEqual(closed.sidebarWidth, before.sidebarWidth, accuracy: 1)
    }

    /// Quit with the panel pushed and relaunch: it opens again, and closing
    /// leaves the list as wide as a launch with the panel closed had it.
    func testRelaunchDoesNotTakeTheWidthTwice() {
        guard let first = launchThreePanes() else { return }
        quitAndWait(first)
        let env = ["DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "20", "DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "260"]
        let args = ["-readingPaneHidden", "NO", "-sidebarHidden", "NO", "-calendarPanelWidth", "260"]
        // Whatever the split view keeps across launches, with no panel.
        let second = launch(env: env, args: args, keepDefaults: true)
        XCTAssertTrue(element(second, "composeButton").appears(timeout: 10), "the sidebar is open")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let baseline = columns(second, "baseline") else { return }
        toggle(second, open: true)
        XCTAssertEqual(placement(second), "pushed")
        quitAndWait(second)
        let third = launch(env: env, args: args, keepDefaults: true)
        XCTAssertTrue(panel(third).appears(timeout: 10), "the panel reopened")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        toggle(third, open: false)
        guard let after = columns(third, "after") else { return }
        XCTAssertEqual(after.list, baseline.list, accuracy: 2,
                       "the relaunch took the list's width twice (\(baseline.list) -> \(after.list))")
        XCTAssertEqual(after.sidebarWidth, baseline.sidebarWidth, accuracy: 1)
    }

    /// Centre peek: the toggle stays on the list's toolbar, at the top-right,
    /// under the card.
    func testButtonStaysAtTopRightWithTheCentrePeek() {
        let app = launch(args: ["-readingPaneHidden", "NO"], openStyle: "centerPeek")
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        assertButtonStill(app, "centre peek, list")
        row.click()
        XCTAssertTrue(app.buttons["exitFocusButton"].appears(timeout: 5), "the peek card is open")
        // The card animates in: wait until it stops moving.
        let card = app.buttons["exitFocusButton"]
        var last = card.frame
        XCTAssertTrue(UITestWait.until(5) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            defer { last = card.frame }
            return card.frame == last
        }, "the peek card settled")
        assertButtonStill(app, "centre peek, card open")
        XCTAssertEqual(app.buttons.matching(identifier: "calendarPanelButton").count, 1,
                       "one Calendar toggle, not one per toolbar")
    }

    /// Side-by-side compose: the toggle at the top-right, the panel visible
    /// beside the card, not under it.
    func testButtonAndPanelWithSideBySideCompose() {
        let app = launch(args: ["-readingPaneHidden", "NO"])
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
        let reply = app.buttons.matching(NSPredicate(format: "label == 'Reply'")).firstMatch
        XCTAssertTrue(reply.appears(timeout: 5))
        reply.click()
        app.typeKey("\r", modifierFlags: [.command, .shift])
        let split = element(app, "composeSplit")
        XCTAssertTrue(split.appears(timeout: 8), "side-by-side compose")
        assertButtonStill(app, "side-by-side compose")
        toggle(app, open: true)
        XCTAssertTrue(panel(app).isHittable, "the panel is under the compose card")
        XCTAssertGreaterThanOrEqual(panel(app).frame.minX, split.frame.maxX - 1,
                                    "the compose card overlaps the panel (\(split.frame), \(panel(app).frame))")
        toggle(app, open: false)
    }

    /// List only, the panel pushed: the search field stays in the list's
    /// toolbar. The room kept for the window's trailing buttons lies over
    /// the panel, not the list: taken off the list, it hid the field.
    func testSearchFieldStaysBesideAPushedPanelWithTheListOnly() {
        let app = launch(env: ["DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "260"],
                         args: ["-readingPaneHidden", "YES", "-calendarPanelWidth", "260"])
        let field = element(app, "listSearchBox")
        XCTAssertTrue(field.appears(timeout: 10), "the search field before opening")
        toggle(app, open: true)
        XCTAssertEqual(placement(app), "pushed")
        XCTAssertTrue(UITestWait.until(5) { field.exists && field.isHittable },
                      "the search field beside the pushed panel")
        XCTAssertGreaterThanOrEqual(field.frame.width, 139, "at least its minimum (\(field.frame))")
        XCTAssertLessThanOrEqual(field.frame.maxX, panel(app).frame.minX,
                                 "left of the panel (field \(field.frame), panel \(panel(app).frame))")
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

    /// When the list and the pane cannot give 340 pt above their minimums
    /// (forced: a 2,000 pt conversation minimum), the panel overlays and
    /// nothing is resized, opening or closing.
    func testOverlayWhenTheColumnsCannotGiveTheWidth() {
        let app = launch(env: ["DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "2000"],
                         args: ["-readingPaneHidden", "NO", "-sidebarHidden", "NO"])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 10), "the sidebar is open")
        guard let before = columns(app, "before") else { return }
        toggle(app, open: true)
        XCTAssertEqual(placement(app), "overlay")
        guard let open = columns(app, "open") else { return }
        XCTAssertEqual(open.sidebarWidth, before.sidebarWidth, accuracy: 1, "opening resized the sidebar")
        XCTAssertEqual(open.divider0, before.divider0, accuracy: 1)
        XCTAssertEqual(open.divider1, before.divider1, accuracy: 1, "an overlay must resize nothing")
        XCTAssertGreaterThan(panel(app).frame.minX, open.columnMinX, "over the reading pane")
        // The real 340 pt minimum (no override here): the overlay leaves 40
        // pt of the column, but never goes below the editor's 340 pt while
        // the column has them (DEC-129).
        let column = app.windows.firstMatch.frame.maxX - open.columnMinX
        if column >= 340 + 40 {
            XCTAssertLessThanOrEqual(panel(app).frame.width, column - 39, "the overlay covers the whole column")
            XCTAssertGreaterThanOrEqual(panel(app).frame.width, 339, "the overlay keeps 340 pt (column \(column))")
        } else if column >= 340 {
            XCTAssertEqual(panel(app).frame.width, 340, accuracy: 1, "340 pt over a \(column) pt column")
        } else {
            XCTAssertLessThanOrEqual(panel(app).frame.width, column - 39, "the overlay covers the whole column")
        }
        toggle(app, open: false)
        guard let closed = columns(app, "closed") else { return }
        XCTAssertEqual(closed.divider1, before.divider1, accuracy: 1, "closing an overlay resized the columns")
        XCTAssertEqual(closed.sidebarWidth, before.sidebarWidth, accuracy: 1)
    }
}
