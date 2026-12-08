import XCTest
import AppKit

/// The search field is a toolbar item of the list column (`listSearchBox`),
/// right of the view's title, not in the sidebar; the mouse reaches it; the
/// toolbar never overflows at the window's minimum size; and the reading
/// pane's ">>" button is gone. Demo inbox.
final class ListSearchFieldUITests: XCTestCase {
    /// `paneHidden: nil` passes no `-readingPaneHidden`: a launch argument sits in
    /// the defaults' argument domain and overrides what the toggle writes.
    /// `threePaneMinWidth` lowers the three-pane threshold (UI tests only):
    /// the CI screen (1024 pt) is narrower than the real one (1080 pt).
    private func launch(paneHidden: Bool?, openStyle: String = "readingPane",
                        threePaneMinWidth: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        if let threePaneMinWidth {
            app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = String(threePaneMinWidth)
        }
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", openStyle]
        if let paneHidden { app.launchArguments += ["-readingPaneHidden", paneHidden ? "YES" : "NO"] }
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

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// The text field itself (focus lives here); `listSearchBox` is its box.
    private func textField(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue == 'Search'")).firstMatch
    }

    private func hasFocus(_ e: XCUIElement) -> Bool {
        (e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    /// Whether `element` starts in the toolbar's band. Measured against the
    /// toolbar, not the screen: a window lower on a taller screen (y 156 on
    /// a 14" Mac, 31 on CI) has its title below any fixed screen y.
    private func inToolbarBand(_ element: XCUIElement, _ app: XCUIApplication) -> Bool {
        element.exists && element.frame.minY < app.toolbars.firstMatch.frame.maxY
    }

    /// The view's title in the toolbar (a static text in the top band).
    private func titleElement(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.windows.firstMatch.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text))
            .allElementsBoundByIndex.first { inToolbarBand($0, app) }
            ?? app.windows.firstMatch.staticTexts[text]
    }

    private static var dumpedToolbar = false

    /// Every toolbar element with its frame: where the items really are.
    private func toolbarDump(_ app: XCUIApplication) -> String {
        app.toolbars.descendants(matching: .any).allElementsBoundByIndex
            .filter { $0.exists }
            .map { "\($0.elementType.rawValue)|\($0.identifier)|\($0.label)|\($0.frame)" }
            .joined(separator: ", ")
    }

    /// What the toolbar really holds, and that it is all there. Asserted
    /// positively: the field, the pane toggle and the focus button exist and
    /// are hittable (so nothing was clipped into an overflow menu), also
    /// "Search all of Gmail" while a search is committed, and Ask AI where the
    /// build shows it. Prints the toolbar once and the field's width.
    private func assertToolbarIntact(_ app: XCUIApplication, _ when: String, searching: Bool = false) {
        let box = element(app, "listSearchBox")
        XCTAssertTrue(box.appears(timeout: 5), "\(when): the field exists")
        if !Self.dumpedToolbar {
            Self.dumpedToolbar = true
            let all = app.toolbars.descendants(matching: .any).allElementsBoundByIndex
                .filter { $0.exists }
                .map { "\($0.elementType.rawValue)|\($0.identifier)|\($0.label)|\($0.frame)" }
            print("ListSearchField toolbar dump: \(all)")
        }
        let window = app.windows.firstMatch
        print("ListSearchField [\(when)]: window \(window.frame), field \(box.frame) (width \(box.frame.width))")
        XCTAssertTrue(box.isHittable, "\(when): the field is hittable (\(box.frame))")
        XCTAssertGreaterThanOrEqual(box.frame.width, ListHeaderMetrics.minWidth - 1,
                                    "\(when): the field is at least its minimum (\(box.frame))")
        let toggle = app.toolbars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Reading Pane'")).firstMatch
        XCTAssertTrue(toggle.exists && toggle.isHittable, "\(when): the pane toggle is in the toolbar and hittable")
        let focus = app.toolbars.buttons.matching(NSPredicate(format: "label == 'Focus Conversation' OR label == 'Exit Focus'")).firstMatch
        XCTAssertTrue(focus.exists && focus.isHittable, "\(when): the focus button is in the toolbar and hittable")
        if searching {
            // "Search all of Gmail" lives in the results bar, not the toolbar.
            let inToolbar = app.toolbars.buttons.matching(NSPredicate(format: "label CONTAINS 'Search all of Gmail' OR label CONTAINS 'Searching'")).firstMatch
            XCTAssertFalse(inToolbar.exists, "\(when): \"Search all of Gmail\" is not a toolbar item")
            let all = element(app, "searchAllGmail")
            XCTAssertTrue(all.exists && all.isHittable, "\(when): \"Search all of Gmail\" is in the results bar and hittable")
        }
        let askAI = app.buttons["askAIButton"]
        if askAI.exists { XCTAssertTrue(askAI.isHittable, "\(when): Ask AI is hittable") }
    }

    /// The field against the LIST COLUMN (its rows' x range), the title and the sidebar.
    private func assertFieldInListBar(_ app: XCUIApplication, _ when: String) {
        let field = element(app, "listSearchBox")
        let row = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(field.appears(timeout: 5), "\(when): the field exists")
        XCTAssertTrue(row.appears(timeout: 5))
        // The sidebar opens and closes with a slide: measure once the list
        // column holds still (a row read mid-slide at x 490.2, its place 268,
        // with AI and Calendar on). The same x on three reads in a row, as
        // SettingsWindowUITests reads "Add view".
        var lastX = CGFloat.nan, same = 0
        XCTAssertTrue(waitUntil {
            let x = row.frame.minX
            same = x == lastX ? same + 1 : 0
            lastX = x
            return same >= 2
        }, "\(when): the list column holds still")
        let column = row.frame   // the list column's x range
        XCTAssertGreaterThanOrEqual(field.frame.minX, column.minX, "\(when): not left of the list column (\(field.frame) vs \(column))")
        XCTAssertLessThanOrEqual(field.frame.maxX, app.windows.firstMatch.frame.maxX, "\(when): inside the window")
        XCTAssertLessThan(field.frame.maxY, row.frame.minY, "\(when): above the list rows")
        let title = titleElement(app, "Inbox")
        XCTAssertTrue(title.exists, "\(when): the title is shown")
        XCTAssertLessThanOrEqual(title.frame.maxX, field.frame.minX, "\(when): the field is right of the title (title \(title.frame), field \(field.frame))")
        XCTAssertGreaterThanOrEqual(field.frame.width, ListHeaderMetrics.minWidth - 1, "\(when): at least the minimum (\(field.frame))")
        XCTAssertLessThanOrEqual(field.frame.width, ListHeaderMetrics.maxWidth + 1, "\(when): at most the maximum (\(field.frame))")
        let sidebarRow = element(app, "sidebar.inbox")
        if sidebarRow.exists {
            XCTAssertGreaterThan(field.frame.minX, sidebarRow.frame.maxX, "\(when): right of the sidebar")
        }
        assertToolbarIntact(app, when)
    }

    /// A real toolbar item takes the mouse: a click focuses the field, it
    /// takes typing, its clear button appears and works, and the window does
    /// not move.
    private func assertMouseReach(_ app: XCUIApplication, _ when: String) {
        let window = app.windows.firstMatch
        let before = window.frame
        let text = textField(app)
        XCTAssertTrue(text.appears(timeout: 5), "\(when): text field")
        text.click()
        XCTAssertTrue(waitUntil { self.hasFocus(text) }, "\(when): a click focuses the field")
        print("ListSearchField [\(when)] toolbar before typing: \(toolbarDump(app))")
        app.typeText("ab")
        let typed = waitUntil { ((text.value as? String) ?? "") == "ab" }
        if !typed {
            print("ListSearchField [\(when)] toolbar after typing: \(toolbarDump(app)); focus \(hasFocus(text)); empty pane \(app.staticTexts["Select a conversation"].exists)")
        }
        XCTAssertTrue(typed, "\(when): it accepts typing (\(String(describing: text.value)))")
        let clear = element(app, "listSearchBox").buttons["Clear"].firstMatch
        XCTAssertTrue(clear.appears(timeout: 5), "\(when): the clear button appears")
        clear.click()
        XCTAssertTrue(waitUntil { ((text.value as? String) ?? "x").isEmpty }, "\(when): the clear button clears")
        XCTAssertEqual(window.frame, before, "\(when): the window did not move or resize")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    }

    /// Drags the window's bottom-right corner by `dx`: far to the left the
    /// window stops at its minimum size; to the right it grows.
    private func dragCorner(_ app: XCUIApplication, dx: CGFloat) {
        let window = app.windows.firstMatch
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        let target = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: dx, dy: -2))
        corner.drag(to: target)
    }

    private func shrinkToMinimum(_ app: XCUIApplication) {
        let window = app.windows.firstMatch
        dragCorner(app, dx: -700)
        XCTAssertTrue(waitUntil(timeout: 8) { window.frame.width <= 970 },
                      "the window shrank to its minimum width (now \(window.frame))")
    }

    func testFieldInTheListBar_paneOpen() {
        let app = launch(paneHidden: false)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 5), "sidebar shown")
        assertFieldInListBar(app, "pane open, sidebar expanded")
        assertMouseReach(app, "pane open, sidebar expanded")
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "sidebarStrip").appears(timeout: 5))
        assertFieldInListBar(app, "pane open, sidebar collapsed")
        assertMouseReach(app, "pane open, sidebar collapsed")
    }

    func testFieldInTheListBar_paneHidden() {
        let app = launch(paneHidden: true)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 5))
        assertFieldInListBar(app, "pane hidden, sidebar expanded")
        assertMouseReach(app, "pane hidden, sidebar expanded")
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "sidebarStrip").appears(timeout: 5))
        assertFieldInListBar(app, "pane hidden, sidebar collapsed")
        assertMouseReach(app, "pane hidden, sidebar collapsed")
    }

    /// At the window's minimum size, in the sidebar states the app has
    /// (expanded, strip): no overflow chevron and the field is hittable, with
    /// the pane open and hidden.
    /// A static text with this text in the top band: the list's title. Not
    /// the sidebar row of the same name (`titleElement` falls back to it).
    private func hasTopTitle(_ app: XCUIApplication, _ text: String) -> Bool {
        app.windows.firstMatch.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text))
            .allElementsBoundByIndex.contains { inToolbarBand($0, app) }
    }

    /// The sidebar row's accessibility value, "Selected" while it is highlighted.
    private func isHighlighted(_ row: XCUIElement) -> Bool {
        ((row.value as? String) ?? "") == "Selected"
    }

    /// Searching from Trash: the header drops the folder ("Trash"), Clear
    /// brings it back, and "Search all of Gmail" is in the results bar.
    func testSearchFromTrashDropsTheFolderTitle() {
        let app = launch(paneHidden: false)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        // The sidebar is collapsed to its icon strip by default: open it.
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        let trash = element(app, "sidebar.trash")
        XCTAssertTrue(trash.appears(timeout: 10))
        trash.click()
        XCTAssertTrue(waitUntil { self.hasTopTitle(app, "Trash") }, "Trash is titled before searching")
        XCTAssertTrue(waitUntil { self.isHighlighted(trash) }, "Trash is highlighted before searching")
        app.typeKey("/", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.hasFocus(self.textField(app)) })
        app.typeText("zzzznomatch")
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.hasTopTitle(app, "Search") }, "the title is \"Search\" while searching")
        XCTAssertFalse(hasTopTitle(app, "Trash"), "no \"Trash\" title while searching")
        XCTAssertTrue(waitUntil { !self.isHighlighted(trash) }, "no folder is highlighted in the sidebar while searching")
        XCTAssertTrue(element(app, "searchAllGmail").exists, "\"Search all of Gmail\" is in the results bar")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.hasTopTitle(app, "Trash") }, "Clear brings back \"Trash\"")
        XCTAssertTrue(waitUntil { self.isHighlighted(trash) }, "Clear brings back the highlight")
    }

    func testNoOverflowAtTheMinimumWindow() {
        let app = launch(paneHidden: false)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        shrinkToMinimum(app)
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "composeButton").appears(timeout: 5))
        assertToolbarIntact(app, "minimum window, sidebar expanded")
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(element(app, "sidebarStrip").appears(timeout: 5))
        assertToolbarIntact(app, "minimum window, sidebar collapsed")
        // A search in progress shows "Search all of Gmail" in the results bar.
        app.typeKey("/", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.hasFocus(self.textField(app)) })
        app.typeText("zzzznomatch")
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.element(app, "threadRow.you@example.com:t3").exists }, "the search is committed")
        assertToolbarIntact(app, "minimum window, searching", searching: true)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    }

    func testSlashFocusesSearchFiltersAndEscRestores() {
        let app = launch(paneHidden: true)
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10))
        let field = element(app, "listSearchBox")
        app.typeKey("/", modifierFlags: [])
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertTrue(waitUntil { self.hasFocus(self.textField(app)) }, "/ focuses the field")
        app.typeText("zzzznomatch")
        // The suggestions panel hangs under the field, at the column's leading
        // edge, over the field, inside the column.
        let panel = element(app, "searchResultsPanel")
        XCTAssertTrue(panel.appears(timeout: 5), "the results panel opens")
        print("ListSearchField panel \(panel.frame), field \(field.frame)")
        XCTAssertGreaterThanOrEqual(panel.frame.minY, field.frame.maxY - 1, "panel below the field")
        XCTAssertLessThanOrEqual(panel.frame.minX, field.frame.minX + 1, "panel starts at the column's leading edge, over the field")
        XCTAssertGreaterThanOrEqual(panel.frame.maxX, field.frame.maxX - 1, "panel spans the field")
        XCTAssertGreaterThanOrEqual(panel.frame.minX, t3.frame.minX - 1, "panel inside the list column")
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil { !t3.exists }, "the search filters the list")
        // Return committed the search and left the field: Esc drops it.
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(t3.appears(timeout: 5), "Esc restores the full list")
    }

    /// Compact layout (below 1080 pt; the window is shrunk to its minimum so
    /// the test always runs it): with a conversation open there is no list,
    /// `/` goes back to it and focuses (the pending focus on mount).
    func testSlashFromAConversationInTheCompactLayout() {
        let app = launch(paneHidden: false)
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10))
        shrinkToMinimum(app)
        XCTAssertTrue(t3.appears(timeout: 5))
        t3.click()
        XCTAssertTrue(app.buttons["compactBackButton"].appears(timeout: 5), "a conversation is open")
        XCTAssertFalse(element(app, "listSearchBox").exists, "no field beside an open conversation")
        app.typeKey("/", modifierFlags: [])
        let field = element(app, "listSearchBox")
        XCTAssertTrue(field.appears(timeout: 5), "the list is back")
        XCTAssertTrue(waitUntil { self.hasFocus(self.textField(app)) }, "/ focused the field")
    }

    /// A conversation filling the window (full-window style): `/` leaves it and
    /// focuses the field, as it does in the compact layout.
    func testSlashFromAFullWindowConversation() {
        let app = launch(paneHidden: nil, openStyle: "fullWindow")
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10), "the list")
        t3.click()
        XCTAssertTrue(app.buttons["exitFocusButton"].appears(timeout: 5), "a conversation fills the window")
        app.typeKey("/", modifierFlags: [])
        XCTAssertTrue(waitUntil { !app.buttons["exitFocusButton"].exists }, "/ left the conversation")
        XCTAssertTrue(element(app, "listSearchBox").appears(timeout: 5), "the list is back")
        XCTAssertTrue(waitUntil { self.hasFocus(self.textField(app)) }, "/ focused the field")
    }

    /// The field sits right after the view's title with no conversation open
    /// (the list fills the window), not at the window's far right.
    func testSingleFieldRightAfterTheTitle_listOnly() {
        let app = launch(paneHidden: true)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        let box = element(app, "listSearchBox")
        XCTAssertTrue(box.appears(timeout: 5))
        let title = titleElement(app, "Inbox")
        XCTAssertTrue(title.exists, "the title is shown")
        let window = app.windows.firstMatch
        let gap = box.frame.minX - title.frame.maxX
        print("ListSearchField listOnly: window \(window.frame.width), title \(title.frame), field \(box.frame), gap \(gap)")
        XCTAssertGreaterThanOrEqual(gap, 0, "field right of the title (title \(title.frame), field \(box.frame))")
        // The toolbar leaves a constant inset (about 90 pt) after the title.
        XCTAssertLessThanOrEqual(gap, 100, "field right after the title (title \(title.frame), field \(box.frame))")
        XCTAssertLessThan(box.frame.maxX, window.frame.maxX - 200,
                          "field not at the window's far right (field \(box.frame))")
        // Not centred in the free space: the gap does not follow the window's width.
        // Narrower window (it stops at its minimum, so on a small screen it may not shrink).
        let widthBefore = window.frame.width
        dragCorner(app, dx: -200)
        _ = waitUntil(timeout: 5) { window.frame.width < widthBefore - 20 }
        if window.frame.width < widthBefore - 20 {
            let title2 = titleElement(app, "Inbox")
            let box2 = element(app, "listSearchBox")
            XCTAssertTrue(box2.appears(timeout: 5))
            let gap2 = box2.frame.minX - title2.frame.maxX
            print("ListSearchField listOnly narrower: window \(window.frame.width), title \(title2.frame), field \(box2.frame), gap \(gap2)")
            XCTAssertLessThanOrEqual(abs(gap - gap2), 10,
                                     "the gap does not depend on the window's width (\(gap) at \(widthBefore), \(gap2) at \(window.frame.width))")
        } else {
            print("ListSearchField listOnly: the window did not shrink (\(widthBefore)); one width measured")
        }
    }

    /// The list/pane divider: the split view's splitter right of the list rows.
    private func listPaneDivider(_ app: XCUIApplication, row: XCUIElement) -> XCUIElement? {
        app.windows.firstMatch.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.height > 100 && $0.frame.midX > row.frame.midX }
            .min { $0.frame.minX < $1.frame.minX }
    }

    /// Three panes (the reading pane open beside the list): narrowing the
    /// list column by dragging the list/pane divider shrinks the field, which
    /// stays left of the divider at every width, never across it.
    func testFieldStaysInsideTheListColumn_threePanes() {
        let app = launch(paneHidden: false, threePaneMinWidth: 900)
        let row = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(row.appears(timeout: 10))
        let field = element(app, "listSearchBox")
        XCTAssertTrue(field.appears(timeout: 5))
        guard let first = listPaneDivider(app, row: row) else {
            let all = app.windows.firstMatch.splitters.allElementsBoundByIndex.map { "\($0.frame)" }
            return XCTFail("three panes: no list/pane divider (window \(app.windows.firstMatch.frame), row \(row.frame), splitters \(all))")
        }
        let title = titleElement(app, "Inbox")
        var previousWidth = CGFloat.infinity
        var lastX = first.frame.midX
        var widths = 0
        var sawShrink = false
        // Measured at the starting width, then after each drag to the left,
        // until the divider stops moving (the list column at its minimum).
        for step in 0..<10 {
            if step > 0 {
                guard let divider = listPaneDivider(app, row: row) else { return XCTFail("step \(step): divider gone") }
                let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.drag(to: start.withOffset(CGVector(dx: -80, dy: 0)))
                // The field follows the column a layout pass later.
                RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            }
            guard let divider = listPaneDivider(app, row: row) else { return XCTFail("step \(step): divider gone") }
            if step > 0, divider.frame.midX > lastX - 2 { break }
            lastX = divider.frame.midX
            widths += 1
            // Less room than its minimum: the field is hidden and takes no
            // width (or is not exposed at all), never across the divider.
            let f = field.exists ? field.frame : .zero
            if f.width <= 1 {
                print("ListSearchField threePanes [\(step)]: window \(app.windows.firstMatch.frame), divider \(divider.frame), row \(row.frame), title \(title.frame), field hidden (\(f))")
                if field.exists { XCTAssertFalse(field.isHittable, "step \(step): a hidden field is not hittable") }
                XCTAssertTrue(sawShrink, "step \(step): hidden only once the field has shrunk for lack of room")
                XCTAssertLessThan(previousWidth, ListHeaderMetrics.minWidth + 120,
                                  "step \(step): hidden only near the minimum (last width \(previousWidth))")
                previousWidth = 0
                continue
            }
            let room = divider.frame.minX - f.minX
            print("ListSearchField threePanes [\(step)]: window \(app.windows.firstMatch.frame), divider \(divider.frame), row \(row.frame), title \(title.frame), field \(f), room \(room)")
            XCTAssertLessThanOrEqual(f.maxX, divider.frame.minX,
                                     "step \(step): the field stays left of the list/pane divider (field \(f), divider \(divider.frame))")
            XCTAssertGreaterThanOrEqual(f.minX, row.frame.minX, "step \(step): not left of the list column")
            XCTAssertLessThanOrEqual(title.frame.maxX, f.minX, "step \(step): right of the title")
            XCTAssertLessThanOrEqual(f.width, previousWidth + 1, "step \(step): a narrower column never widens the field")
            XCTAssertGreaterThanOrEqual(f.width, ListHeaderMetrics.minWidth - 1, "step \(step): shown at least at its minimum (\(f))")
            // It takes the room it has, up to its ideal width: it shrinks with
            // the column, not before.
            XCTAssertGreaterThanOrEqual(f.width, min(ListHeaderMetrics.idealWidth, room - ListHeaderMetrics.trailingInset) - 3,
                                        "step \(step): the field uses the room left of the divider (field \(f), room \(room))")
            XCTAssertTrue(field.isHittable, "step \(step): the field is hittable")
            if room - ListHeaderMetrics.trailingInset < ListHeaderMetrics.idealWidth,
               f.width < ListHeaderMetrics.idealWidth - 1 { sawShrink = true }
            previousWidth = f.width
        }
        XCTAssertGreaterThanOrEqual(widths, 2, "the divider drag narrowed the list column at least once")
        // Some width left less room than the ideal: the field was seen shrinking.
        XCTAssertTrue(sawShrink, "the field shrank with the list column")
    }

    /// Drags the window by an empty point of its title bar (4 pt below the
    /// top, clear of every control there) by `dx`, `dy`, and checks that it
    /// moved: at least 200 pt sideways, and down by at least half of `dy`.
    /// The point is looked for from the side opposite the move, so the
    /// pointer stays on the screen.
    private func moveWindow(_ app: XCUIApplication, dx: CGFloat, dy: CGFloat, _ when: String) {
        let window = app.windows.firstMatch
        let before = window.frame
        let y = before.minY + 4
        let controls = window.descendants(matching: .any).allElementsBoundByIndex
            .filter { [.button, .textField, .searchField, .staticText, .popUpButton, .menuButton,
                       .checkBox, .segmentedControl].contains($0.elementType) && $0.exists }
            .map(\.frame).filter { $0.minY <= y + 6 && $0.maxY >= y - 6 }
        let xs = Array(stride(from: before.minX + 90, to: before.maxX - 20, by: 10))
        guard let x = (dx < 0 ? xs.reversed() : xs)
            .first(where: { x in !controls.contains { $0.insetBy(dx: -6, dy: 0).minX <= x && x <= $0.insetBy(dx: -6, dy: 0).maxX } }) else {
            return XCTFail("\(when): no empty point in the title bar (controls \(controls))")
        }
        let grip = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: x - before.minX, dy: 4))
        grip.drag(to: grip.withOffset(CGVector(dx: dx, dy: dy)))
        XCTAssertTrue(waitUntil(timeout: 5) { abs(window.frame.minX - before.minX) >= 200 },
                      "\(when): the window moved sideways by at least 200 pt (\(before) -> \(window.frame))")
        // The window does not follow the pointer all the way down: it lands
        // a varying distance short (146 and 139 pt of 200 on CI, December
        // 2026). Half the drag is still a real move away from the origin.
        XCTAssertTrue(waitUntil(timeout: 2) { window.frame.minY - before.minY >= dy / 2 },
                      "\(when): the window moved down (\(before) -> \(window.frame))")
        XCTAssertEqual(window.frame.size, before.size, "\(when): moved, not resized")
        // The field follows a layout pass later.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        print("ListSearchField moved [\(when)]: window \(before) -> \(window.frame)")
    }

    /// Three panes, the field against the list/pane divider: shown, hittable,
    /// inside the list column, at least its minimum.
    private func assertFieldInsideTheListColumn(_ app: XCUIApplication, _ when: String) {
        let row = element(app, "threadRow.you@example.com:t3")
        let field = element(app, "listSearchBox")
        XCTAssertTrue(field.appears(timeout: 5), "\(when): the field exists")
        guard let divider = listPaneDivider(app, row: row) else {
            return XCTFail("\(when): no list/pane divider (window \(app.windows.firstMatch.frame), row \(row.frame))")
        }
        let f = field.frame
        let title = titleElement(app, "Inbox")
        print("ListSearchField [\(when)]: window \(app.windows.firstMatch.frame), divider \(divider.frame), row \(row.frame), title \(title.frame), field \(f)")
        XCTAssertTrue(field.isHittable, "\(when): the field is hittable (\(f))")
        XCTAssertGreaterThanOrEqual(f.width, ListHeaderMetrics.minWidth - 1, "\(when): shown at least at its minimum (\(f))")
        XCTAssertGreaterThanOrEqual(f.minX, row.frame.minX, "\(when): not left of the list column (\(f) vs \(row.frame))")
        XCTAssertLessThanOrEqual(f.maxX, divider.frame.minX, "\(when): left of the list/pane divider (\(f) vs \(divider.frame))")
        XCTAssertLessThanOrEqual(title.frame.maxX, f.minX, "\(when): right of the title (title \(title.frame), field \(f))")
        // Three panes: the field reaches the list column's end (owner's
        // request), up to the fill cap.
        let room = divider.frame.minX - f.minX - ListHeaderMetrics.trailingInset
        XCTAssertGreaterThanOrEqual(f.width, min(ListHeaderMetrics.fillMaxWidth, room) - 4,
                                    "\(when): the field fills the list column (\(f), divider \(divider.frame))")
    }

    /// The pane toggle and the focus button sit in the reading pane's
    /// column, right of the list/pane divider, never in the list column
    /// before the field: with nothing selected (the owner's report: they
    /// went before the field) and with a conversation open.
    private func assertPaneButtonsInTheReadingPane(_ app: XCUIApplication, _ when: String) {
        let row = element(app, "threadRow.you@example.com:t3")
        let field = element(app, "listSearchBox")
        let toggle = app.toolbars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Reading Pane'")).firstMatch
        let focus = app.toolbars.buttons.matching(NSPredicate(format: "label == 'Focus Conversation' OR label == 'Exit Focus'")).firstMatch
        guard toggle.appears(timeout: 5), focus.appears(timeout: 5) else {
            // Where they went (an overflow menu, another label): the bar and
            // every button of the window's title bar.
            let bar = app.windows.firstMatch.buttons.allElementsBoundByIndex
                .filter { $0.frame.maxY < app.windows.firstMatch.frame.minY + 60 }
                .map { "\($0.identifier)|\($0.label)|\($0.frame)" }
            return XCTFail("\(when): pane toggle or focus button missing; toolbar: \(toolbarDump(app)); title-bar buttons: \(bar); window \(app.windows.firstMatch.frame)")
        }
        guard let divider = listPaneDivider(app, row: row) else {
            return XCTFail("\(when): no list/pane divider (window \(app.windows.firstMatch.frame))")
        }
        print("ListSearchField [\(when)]: window \(app.windows.firstMatch.frame), divider \(divider.frame), field \(field.frame), toggle \(toggle.frame), focus \(focus.frame)")
        print("ListSearchField [\(when)] toolbar: \(toolbarDump(app))")
        for (name, button) in [("pane toggle", toggle), ("focus button", focus)] {
            XCTAssertGreaterThanOrEqual(button.frame.minX, divider.frame.maxX,
                                        "\(when): \(name) in the reading pane's column (\(button.frame), divider \(divider.frame))")
            XCTAssertGreaterThan(button.frame.minX, field.frame.maxX,
                                 "\(when): \(name) right of the field (\(button.frame), field \(field.frame))")
            XCTAssertLessThanOrEqual(button.frame.minX, divider.frame.maxX + 160,
                                     "\(when): \(name) at the start of the reading pane's column (\(button.frame), divider \(divider.frame))")
        }
        XCTAssertTrue(toggle.isHittable, "\(when): the pane toggle is hittable")
    }

    /// The toolbar band between the field's right end and 24 pt past the
    /// list/pane divider, at the field's middle height: x of every pixel
    /// that stands out from the band's colour (a vertical line). Owner's
    /// report: a short line there, a few points right of the divider.
    private func bandMarks(_ app: XCUIApplication, _ when: String) throws -> (marks: [Double], divider: Double) {
        let window = app.windows.firstMatch
        let row = element(app, "threadRow.you@example.com:t3")
        let field = element(app, "listSearchBox")
        let divider = try XCTUnwrap(listPaneDivider(app, row: row), "\(when): divider")
        let frame = window.frame
        let cg = try XCTUnwrap(window.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let rep = NSBitmapImageRep(cgImage: cg)
        let scale = Double(cg.width) / Double(frame.width)
        let y = Int((field.frame.midY - frame.minY) * scale)
        let x0 = Int((field.frame.maxX + 2 - frame.minX) * scale)
        // Up to the pane toggle's capsule, which now starts a few points
        // after the divider (its glass edge is no line).
        let toggle = app.toolbars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Reading Pane'")).firstMatch
        let end = min(divider.frame.midX + 24, toggle.exists ? toggle.frame.minX - 10 : .infinity)
        let x1 = Int((end - frame.minX) * scale)
        func lum(_ x: Int) -> Double {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
            return Double(c.redComponent + c.greenComponent + c.blueComponent) * 255 / 3
        }
        let values = (x0...x1).map { lum($0) }
        let background = values.sorted()[values.count / 2]
        var marks: [Double] = []
        for (i, v) in values.enumerated() where abs(v - background) > 10 {
            marks.append(Double(x0 + i) / scale + frame.minX)
        }
        print("ListSearchField [\(when)] band: field ends \(field.frame.maxX), divider \(divider.frame.midX), background \(Int(background)), marks \(marks.map { String(format: "%.1f(%d)", $0, Int(values[Int(($0 - frame.minX) * scale) - x0])) })")
        return (marks, divider.frame.midX)
    }

    /// Any line in the toolbar band near the divider is on the divider.
    private func assertNoStrayLine(_ app: XCUIApplication, _ when: String) {
        guard let band = try? bandMarks(app, when) else { return XCTFail("\(when): band not read") }
        for x in band.marks {
            XCTAssertLessThanOrEqual(abs(x - band.divider), 1.5,
                                     "\(when): a line in the toolbar at \(x), off the divider at \(band.divider)")
        }
    }

    /// Three panes, nothing selected (the reading pane shows "Select a
    /// conversation"), then a conversation open: the field in the list
    /// column, filling it, and the pane buttons at the start of the reading
    /// pane's column.
    func testThreePanesNothingSelected_buttonsInTheReadingPane() {
        let app = launch(paneHidden: false, threePaneMinWidth: 900)
        let row = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(row.appears(timeout: 10))
        if !element(app, "sidebar.inbox").exists {
            app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        }
        let inbox = element(app, "sidebar.inbox"), starred = element(app, "sidebar.starred")
        XCTAssertTrue(starred.appears(timeout: 5), "the sidebar is shown")
        // Another mailbox and back: the selection is cleared, as for the
        // owner switching to Starred.
        starred.click()
        inbox.click()
        XCTAssertTrue(row.appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Select a conversation"].appears(timeout: 5),
                      "nothing selected: the reading pane is empty")
        // A reading pane wide enough for its toolbar: the window may start
        // at its minimum (964 pt) with the list column at its ideal width,
        // which leaves the pane about 90 pt (CI run 46244100921).
        if let divider = listPaneDivider(app, row: row) {
            let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.drag(to: start.withOffset(CGVector(dx: -200, dy: 0)))
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        assertFieldInsideTheListColumn(app, "three panes, nothing selected")
        assertPaneButtonsInTheReadingPane(app, "three panes, nothing selected")
        assertNoStrayLine(app, "three panes, nothing selected")
        let toggle = app.toolbars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Reading Pane'")).firstMatch
        let emptyToggleX = toggle.frame.minX
        assertMouseReach(app, "three panes, nothing selected")
        row.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch.appears(timeout: 5),
                      "a conversation is open")
        assertFieldInsideTheListColumn(app, "three panes, conversation open")
        assertPaneButtonsInTheReadingPane(app, "three panes, conversation open")
        assertNoStrayLine(app, "three panes, conversation open")
        assertMouseReach(app, "three panes, conversation open")
        let conversationToggleX = toggle.frame.minX
        // Before any conversation: the empty pane's buttons at its start
        // (default inset 16 pt), not centred (owner's report; CI had 786,
        // the middle of 693-964).
        let dividerMaxX = listPaneDivider(app, row: row)?.frame.maxX ?? 0
        XCTAssertLessThanOrEqual(emptyToggleX - dividerMaxX, 40,
                                 "nothing selected: the toggle at the reading pane's start (\(emptyToggleX), divider \(dividerMaxX))")
        // Nothing selected again, after a conversation: where it sat with it.
        starred.click()
        inbox.click()
        XCTAssertTrue(app.staticTexts["Select a conversation"].appears(timeout: 5),
                      "nothing selected again")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        print("ListSearchField [three panes, nothing selected again]: toolbar \(toolbarDump(app))")
        // Measured from the divider, not at an absolute x. Dragging the
        // list/pane divider keeps the sidebar's width (owner's rule,
        // `SplitDividerHolder`), so the -200 pt drag above leaves the list
        // at its 420 pt minimum and the reading pane at about 231 pt. An
        // open conversation asks the pane for about 236 pt, and the divider
        // moves 5 pt with it; before, the sidebar gave way instead.
        let againDividerMaxX = listPaneDivider(app, row: row)?.frame.maxX ?? 0
        XCTAssertEqual(toggle.frame.minX - againDividerMaxX, conversationToggleX - dividerMaxX, accuracy: 4,
                       "nothing selected again: the pane toggle where it sat with a conversation (\(toggle.frame.minX), divider \(againDividerMaxX); with it \(conversationToggleX), divider \(dividerMaxX))")
    }

    /// The window away from the screen's origin, as on the owner's Mac where
    /// #130's field never showed (cause not reproduced): a guard, not a
    /// proof. On CI the window starts at the origin. Three panes.
    func testFieldShownAfterTheWindowMoves_threePanes() {
        let app = launch(paneHidden: false, threePaneMinWidth: 900)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        assertFieldInsideTheListColumn(app, "three panes, at the origin")
        moveWindow(app, dx: 260, dy: 200, "three panes")
        assertFieldInsideTheListColumn(app, "three panes, moved")
        assertMouseReach(app, "three panes, moved")
    }

    /// The same with the list only (no reading pane), where the field stays
    /// right after the title and the pane buttons at the right end. Moved
    /// LEFT (a monitor at the left, negative x): moved right, the buttons at
    /// the window's right end left the 1024 pt CI screen (run 46202208472).
    func testFieldShownAfterTheWindowMoves_listOnly() {
        let app = launch(paneHidden: true)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        assertFieldInListBar(app, "list only, at the origin")
        moveWindow(app, dx: -260, dy: 200, "list only")
        assertFieldInListBar(app, "list only, moved")
        let box = element(app, "listSearchBox")
        let title = titleElement(app, "Inbox")
        let gap = box.frame.minX - title.frame.maxX
        XCTAssertGreaterThanOrEqual(gap, 0, "moved: field right of the title (title \(title.frame), field \(box.frame))")
        XCTAssertLessThanOrEqual(gap, 100, "moved: field right after the title (title \(title.frame), field \(box.frame))")
        XCTAssertGreaterThanOrEqual(box.frame.width, ListHeaderMetrics.idealWidth - 3,
                                    "moved: the list column is wide, the field keeps its ideal width (\(box.frame))")
        assertMouseReach(app, "list only, moved")
    }

    /// List only (no reading pane): the pane toggle and the focus button sit
    /// at the window's right end, right of the field, which stays right after
    /// the title.
    func testPaneButtonsAtTheRightEnd_listOnly() {
        let app = launch(paneHidden: true)
        XCTAssertTrue(element(app, "threadRow.you@example.com:t3").appears(timeout: 10))
        let box = element(app, "listSearchBox")
        XCTAssertTrue(box.appears(timeout: 5))
        let window = app.windows.firstMatch
        let title = titleElement(app, "Inbox")
        XCTAssertTrue(title.exists, "the title is shown")
        let toggle = app.toolbars.buttons.matching(NSPredicate(format: "label ENDSWITH 'Reading Pane'")).firstMatch
        let focus = app.toolbars.buttons.matching(NSPredicate(format: "label == 'Focus Conversation' OR label == 'Exit Focus'")).firstMatch
        XCTAssertTrue(toggle.appears(timeout: 5), "the pane toggle")
        XCTAssertTrue(focus.appears(timeout: 5), "the focus button")
        print("ListSearchField listOnly buttons: window \(window.frame), title \(title.frame), field \(box.frame), toggle \(toggle.frame), focus \(focus.frame)")
        let gap = box.frame.minX - title.frame.maxX
        XCTAssertGreaterThanOrEqual(gap, 0, "field right of the title (title \(title.frame), field \(box.frame))")
        XCTAssertLessThanOrEqual(gap, 100, "field right after the title (title \(title.frame), field \(box.frame))")
        for (name, button) in [("pane toggle", toggle), ("focus button", focus)] {
            XCTAssertGreaterThan(button.frame.minX, box.frame.maxX,
                                 "\(name) right of the field (\(button.frame) vs field \(box.frame))")
            XCTAssertGreaterThanOrEqual(button.frame.maxX, window.frame.maxX - 160,
                                        "\(name) at the window's right end (\(button.frame), window \(window.frame))")
            XCTAssertTrue(button.isHittable, "\(name) hittable")
        }
    }

    func testNoDoubleChevronAndPaneToggleStillWorks() {
        let app = launch(paneHidden: nil)
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10))
        let hide = app.buttons.matching(NSPredicate(format: "label == 'Hide Reading Pane'"))
        let show = app.buttons.matching(NSPredicate(format: "label == 'Show Reading Pane'"))
        // The toggle round trip on the list, from whichever state the defaults hold.
        XCTAssertTrue(waitUntil { hide.firstMatch.exists || show.firstMatch.exists }, "the toggle exists")
        let startedOpen = hide.firstMatch.exists
        (startedOpen ? hide : show).firstMatch.click()
        XCTAssertTrue((startedOpen ? show : hide).firstMatch.appears(timeout: 5),
                      "the toggle flips the pane")
        (startedOpen ? show : hide).firstMatch.click()
        XCTAssertTrue((startedOpen ? hide : show).firstMatch.appears(timeout: 5),
                      "the toggle flips it back")
        // Make sure the pane is open. Showing it with a thread selected opens
        // that conversation, and at this window width that replaces the list.
        if show.firstMatch.exists { show.firstMatch.click() }
        XCTAssertTrue(hide.firstMatch.appears(timeout: 5))
        // A conversation open: the old ">>" lived in its toolbar. Exactly one
        // "Hide Reading Pane" control remains: the window's toggle.
        if !element(app, "threadSubject").exists {
            XCTAssertTrue(t3.appears(timeout: 10), "the list is there to open a conversation from")
            t3.click()
        }
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5), "a conversation is open")
        XCTAssertTrue(hide.firstMatch.appears(timeout: 5))
        XCTAssertEqual(hide.count, 1, "one \"Hide Reading Pane\" control only: no >> button")
    }

    /// Gmail "No split": with the pane hidden a click opens the conversation
    /// full window, Esc goes back to the list, and the pane stays hidden.
    func testHiddenPaneOpensConversationFullWindowAndStaysHidden() {
        let app = launch(paneHidden: true)
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10))
        let show = app.buttons.matching(NSPredicate(format: "label == 'Show Reading Pane'"))
        let hide = app.buttons.matching(NSPredicate(format: "label == 'Hide Reading Pane'"))
        XCTAssertTrue(show.firstMatch.appears(timeout: 5), "pane starts hidden")
        t3.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5), "conversation opens")
        XCTAssertFalse(hide.firstMatch.exists, "opening did not reveal the pane")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(t3.appears(timeout: 5), "back on the list")
        XCTAssertTrue(waitUntil { !element(app, "threadSubject").exists }, "conversation closed")
        XCTAssertTrue(show.firstMatch.appears(timeout: 5), "pane still hidden")
        XCTAssertFalse(hide.firstMatch.exists)
        // Enter opens the selected conversation, `u` goes back; still hidden.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5), "Enter opens full window")
        XCTAssertFalse(hide.firstMatch.exists, "Enter did not reveal the pane")
        app.typeKey("u", modifierFlags: [])
        XCTAssertTrue(waitUntil { !element(app, "threadSubject").exists }, "u closes the conversation")
        XCTAssertTrue(show.firstMatch.appears(timeout: 5), "pane still hidden after u")
    }

    /// The full-window conversation has no toolbar (so no ⌥⌘0): back on the
    /// list, ⌥⌘0 shows the pane with the conversation just read inside it.
    func testShowingPaneAfterFullWindowConversationOpensItInThePane() {
        // No `-readingPaneHidden`: a launch argument would override the toggle.
        let app = launch(paneHidden: nil, threePaneMinWidth: 600)
        let t3 = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(t3.appears(timeout: 10))
        let show = app.buttons.matching(NSPredicate(format: "label == 'Show Reading Pane'"))
        let hide = app.buttons.matching(NSPredicate(format: "label == 'Hide Reading Pane'"))
        XCTAssertTrue(hide.firstMatch.appears(timeout: 5), "pane starts shown (default)")
        hide.firstMatch.click()
        XCTAssertTrue(show.firstMatch.appears(timeout: 5), "pane hidden")
        t3.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(t3.appears(timeout: 5), "back on the list")
        XCTAssertTrue(waitUntil { !element(app, "threadSubject").exists })
        XCTAssertTrue(show.firstMatch.appears(timeout: 5), "pane still hidden on the list")
        show.firstMatch.click()
        XCTAssertTrue(hide.firstMatch.appears(timeout: 5), "pane shown")
        XCTAssertTrue(t3.appears(timeout: 5), "list beside the pane")
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5), "conversation in the pane")
    }
}

/// The field's sizes, as the test sees them (kept equal to `ListHeaderLayout`).
private enum ListHeaderMetrics {
    static let fillMaxWidth: CGFloat = 720
    static let minWidth: CGFloat = 140
    static let idealWidth: CGFloat = 260
    static let maxWidth: CGFloat = 380
    static let trailingInset: CGFloat = 8
}
