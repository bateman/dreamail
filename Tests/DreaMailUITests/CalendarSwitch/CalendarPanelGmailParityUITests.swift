import XCTest
import AppKit

/// What the user sees of three Gmail behaviours in the Calendar panel
/// (DEC-132), on the demo's calendars (the fake transport keeps writes in
/// memory for the app's run, never the network). Needs
/// `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only. Each test keeps a
/// screenshot (demo data only) for the pull request.
///
/// - The right-click menu of an event draws an icon before every title.
///   XCUITest does not say whether a menu item has an image, so the test
///   reads the item's pixels: a mark of a glyph's width, then the title,
///   every title starting in one column. Without icons the titles start at
///   the item's edge and "Open" is one mark.
/// - A double click on an empty slot opens the editor in the panel, as
///   "+", and no popover.
/// - "Custom…" in the Repeat menu opens "Custom recurrence"; every 2 weeks
///   on Monday and Wednesday, after 5 occurrences, reads back in the menu
///   in words, and opens the dialog again on the same choices.
final class CalendarPanelGmailParityUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_SECOND_ACCOUNT"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-showUnifiedInbox", "YES"]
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

    private func events(_ app: XCUIApplication, titled title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "calendarEvent")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }

    private func waitFor(_ app: XCUIApplication, _ title: String, count: Int) -> Bool {
        UITestWait.until(10) { self.events(app, titled: title).count == count }
    }

    private func text(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    private func openPanel(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the demo day is in")
        // The second account's calendars come in a moment later and narrow
        // the columns: a click aimed before then lands on a neighbour.
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "the team calendar is in")
        XCTAssertTrue(waitFor(app, "Lunch & learn", count: 1))
    }

    /// A screenshot kept with the result bundle, for the pull request.
    private func keep(_ name: String, _ element: XCUIElement) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Right-click menu

    /// Each run of ink across `item`, in points from its left edge. A
    /// column has ink when its middle rows are not one flat colour (a
    /// glyph or a letter; a highlight or a plain background is flat);
    /// marks closer than `gap` are one run, as the letters of a word.
    private func inkRuns(_ item: XCUIElement, gap: CGFloat = 2.5) -> [ClosedRange<CGFloat>] {
        guard let cg = item.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0, cg.height > 3 else { return [] }
        let w = cg.width, h = cg.height
        let scale = CGFloat(w) / max(item.frame.width, 1)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        let rows = (h / 4)..<(h - h / 4)
        let inked: [Bool] = (0..<w).map { x in
            var low = 255, high = 0
            for y in rows {
                let i = (y * w + x) * 4
                let luminance = (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10
                low = min(low, luminance)
                high = max(high, luminance)
            }
            return high - low > 70
        }
        let maxGap = max(Int(gap * scale), 1)
        var runs: [ClosedRange<CGFloat>] = []
        var x = 0
        while x < w {
            guard inked[x] else { x += 1; continue }
            var end = x
            var probe = x + 1
            while probe < w, probe - end <= maxGap {
                if inked[probe] { end = probe }
                probe += 1
            }
            runs.append(CGFloat(x) / scale...CGFloat(end + 1) / scale)
            x = probe
        }
        // A mark on the item's left edge is the menu's border, not a glyph:
        // the first item's frame takes in the menu's rounded top corner, and
        // on some runners that edge was inked at x = 0, so "Open" read as
        // that edge, then its icon as the title (main, run 47454361930:
        // marks at 0, 17, 36; the other items at 17, 36).
        return runs.filter { $0.lowerBound >= 2 }
    }

    /// An invitation on the primary calendar: Open, Edit event, Remove
    /// from calendar, then Yes, No, Maybe (`CalendarEventMenuItem`).
    func testTheEventMenuHasAnIconOnEveryItem() {
        let app = launch()
        openPanel(app)
        let review = events(app, titled: "Design review").firstMatch
        review.rightClick()
        let names = ["Open", "Edit event", "Remove from calendar", "Yes", "No", "Maybe"]
        XCTAssertTrue(app.menuItems["Open"].appears(timeout: 5), "the event's menu")
        let menu = app.menus.containing(.menuItem, identifier: "calendarEventMenu.Open").firstMatch
        keep("Event right-click menu", menu.exists ? menu : app.windows.firstMatch)
        var titleStarts: [String: CGFloat] = [:]
        for name in names {
            let item = app.menuItems[name]
            XCTAssertTrue(item.exists, "\(name) is in the menu")
            let runs = inkRuns(item)
            XCTAssertGreaterThanOrEqual(runs.count, 2, "\(name): an icon, then the title; marks at \(runs)")
            guard runs.count >= 2 else { continue }
            XCTAssertLessThanOrEqual(runs[0].upperBound - runs[0].lowerBound, 24,
                                     "\(name): the first mark is a glyph, not a word; marks at \(runs)")
            titleStarts[name] = runs[1].lowerBound
        }
        if let first = titleStarts.values.min(), let last = titleStarts.values.max() {
            XCTAssertLessThanOrEqual(last - first, 2, "every title starts after the icon column: \(titleStarts)")
        }
        XCTAssertEqual(titleStarts.count, names.count, "every item measured")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Double click

    /// Another day opens at 8:00; 12:00–13:00 is empty in the demo and in
    /// the middle of the visible hours.
    func testADoubleClickOnAnEmptySlotOpensTheEditorInThePanel() {
        let app = launch()
        openPanel(app)
        element(app, "calendarPanelNext").click()
        let grid = element(app, "calendarPanelGrid")
        XCTAssertTrue(grid.appears(timeout: 5))
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the next demo day")
        grid.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 120, dy: 12.25 * 48)).doubleClick()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5),
                      "the editor in the panel; selection trail: " + element(app, "calendarPanelSelectionProbe").label)
        XCTAssertTrue(element(app, "calendarEventEditor").exists)
        XCTAssertEqual(app.popovers.count, 0, "no popover")
        XCTAssertEqual(app.sheets.count, 0, "nor the large editor")
        XCTAssertFalse(element(app, "calendarPanelGrid").exists, "in place of the day, as \"+\"")
        XCTAssertTrue(element(app, "calendarEditorExpand").exists, "↗, Gmail's \"More options\"")
        keep("Double click on an empty slot", element(app, "calendarPanel"))
        element(app, "calendarEditorClose").click()
        XCTAssertTrue(UITestWait.until(5) { self.element(app, "calendarPanelGrid").exists }, "the day is back")
    }

    // MARK: Custom recurrence

    private func pickCustom(_ app: XCUIApplication) {
        element(app, "calendarEditorRepeat").click()
        let custom = app.menuItems["Custom…"]
        XCTAssertTrue(custom.appears(timeout: 5), "Custom… is in the Repeat menu")
        custom.click()
        XCTAssertTrue(element(app, "calendarRecurrenceDialog").appears(timeout: 5), "Custom recurrence")
    }

    private func replace(_ app: XCUIApplication, _ id: String, with value: String) {
        let field = element(app, id)
        XCTAssertTrue(field.appears(timeout: 5), id)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(value)
    }

    private func isOn(_ app: XCUIApplication, _ id: String) -> Bool {
        text(element(app, id)) == "on"
    }

    func testCustomRecurrenceEveryTwoWeeksOnMondayAndWednesdayFiveTimes() {
        let app = launch()
        openPanel(app)
        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5), "the editor in the panel")
        let title = element(app, "calendarEditorTitle")
        title.click()
        title.typeText("Custom check")

        // Gmail's list, named after the start, then Custom….
        let repeatMenu = element(app, "calendarEditorRepeat")
        XCTAssertEqual(text(repeatMenu), "Does not repeat")
        repeatMenu.click()
        XCTAssertTrue(app.menuItems["Does not repeat"].appears(timeout: 5))
        for name in ["Daily", "Every weekday (Monday to Friday)", "Custom…"] {
            XCTAssertTrue(app.menuItems[name].exists, name)
        }
        for prefix in ["Weekly on ", "Monthly on the ", "Annually on "] {
            XCTAssertEqual(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@ OR label BEGINSWITH %@",
                                                                prefix, prefix)).count, 1,
                           prefix)
        }
        app.menuItems["Custom…"].click()
        XCTAssertTrue(element(app, "calendarRecurrenceDialog").appears(timeout: 5), "Custom recurrence")

        replace(app, "calendarRecurrenceInterval", with: "2")
        XCTAssertTrue(UITestWait.until(5) { self.text(self.element(app, "calendarRecurrenceUnit")) == "weeks" },
                      "every 2 weeks: \(text(element(app, "calendarRecurrenceUnit")))")
        // The start's weekday is on to begin with: Monday and Wednesday on
        // first (the last day left cannot go), then every other day off.
        for code in ["MO", "WE"] where !isOn(app, "calendarRecurrenceDay.\(code)") {
            element(app, "calendarRecurrenceDay.\(code)").click()
        }
        for code in ["TU", "TH", "FR", "SA", "SU"] where isOn(app, "calendarRecurrenceDay.\(code)") {
            element(app, "calendarRecurrenceDay.\(code)").click()
        }
        for code in ["MO", "TU", "WE", "TH", "FR", "SA", "SU"] {
            XCTAssertEqual(isOn(app, "calendarRecurrenceDay.\(code)"), ["MO", "WE"].contains(code), code)
        }
        element(app, "calendarRecurrenceEndsAfter").click()
        XCTAssertTrue(isOn(app, "calendarRecurrenceEndsAfter"))
        replace(app, "calendarRecurrenceCount", with: "5")
        keep("Custom recurrence dialog", element(app, "calendarRecurrenceDialog"))
        element(app, "calendarRecurrenceDone").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarRecurrenceDialog").exists }, "Done")

        XCTAssertTrue(UITestWait.until(5) {
            self.text(repeatMenu) == "Every 2 weeks on Monday, Wednesday, 5 times"
        }, "the rule in words: \(text(repeatMenu))")
        keep("Repeat menu after Custom recurrence", element(app, "calendarPanel"))

        // Again: the dialog opens on the rule; Cancel keeps it.
        pickCustom(app)
        XCTAssertEqual(text(element(app, "calendarRecurrenceInterval")), "2")
        XCTAssertTrue(isOn(app, "calendarRecurrenceDay.MO"))
        XCTAssertTrue(isOn(app, "calendarRecurrenceDay.WE"))
        XCTAssertFalse(isOn(app, "calendarRecurrenceDay.TU"))
        XCTAssertTrue(isOn(app, "calendarRecurrenceEndsAfter"))
        XCTAssertEqual(text(element(app, "calendarRecurrenceCount")), "5")
        element(app, "calendarRecurrenceCancel").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarRecurrenceDialog").exists }, "Cancel")
        XCTAssertEqual(text(repeatMenu), "Every 2 weeks on Monday, Wednesday, 5 times", "Cancel changes nothing")

        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled }, "Save is enabled")
        save.click()
        XCTAssertTrue(UITestWait.until(10) { !self.element(app, "calendarPanelEditor").exists }, "saved")
        XCTAssertFalse(element(app, "calendarPanelWriteMessage").exists, "no error")
    }
}
