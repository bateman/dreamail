import XCTest

/// The Calendar panel's header date picker, the event colour menu and the
/// toggle button's look (PR "calendar-panel-date-picker"). Needs
/// `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only.
///
/// - The date picker opens, a day in another month moves the panel there,
///   Escape closes it.
/// - The colour menu lists the palette (the dots' colours are not checked
///   here: C-128).
/// - The Calendar button exists and says "on" while the panel is open; a
///   screenshot of the title bar sits in the CI artifacts, to compare it with
///   the sidebar and reading-pane buttons.
final class CalendarPanelDatePickerUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"]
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

    private func openPanel(_ app: XCUIApplication) {
        button(app).click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
    }

    private func value(_ element: XCUIElement) -> String {
        element.value as? String ?? ""
    }

    func testPickingADayInAnotherMonthMovesThePanel() {
        let app = launch()
        openPanel(app)
        let calendar = Calendar.current
        let date = element(app, "calendarPanelDate")
        XCTAssertTrue(date.appears(timeout: 5), "the date button")
        date.click()
        XCTAssertTrue(element(app, "calendarPickerGrid").appears(timeout: 5), "the month grid opened")

        // The 15th of next month, whatever today is.
        let month = calendar.dateInterval(of: .month, for: Date())!.start
        let next = calendar.date(byAdding: .month, value: 1, to: month)!
        let target = calendar.date(byAdding: .day, value: 14, to: next)!
        element(app, "calendarPickerNextMonth").click()
        let parts = calendar.dateComponents([.year, .month, .day], from: target)
        let id = String(format: "calendarPickerDay.%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        let day = element(app, id)
        XCTAssertTrue(day.appears(timeout: 5), "the day is in the grid")
        day.click()

        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPickerGrid").exists },
                      "picking a day closes the picker")
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        XCTAssertTrue(UITestWait.until(5) { date.label == formatter.string(from: target) },
                      "the panel shows the picked day: \(date.label)")
        // Today brings it back.
        element(app, "calendarPanelToday").click()
        XCTAssertTrue(UITestWait.until(5) { date.label == formatter.string(from: Date()) })
    }

    func testEscapeClosesThePicker() {
        let app = launch()
        openPanel(app)
        element(app, "calendarPanelDate").click()
        XCTAssertTrue(element(app, "calendarPickerGrid").appears(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPickerGrid").exists },
                      "Escape closed the picker")
        XCTAssertTrue(element(app, "calendarPanel").exists, "the panel stays")
    }

    func testArrowKeysMoveTheDay() {
        let app = launch()
        openPanel(app)
        let date = element(app, "calendarPanelDate")
        element(app, "calendarPanelDate").click()
        XCTAssertTrue(element(app, "calendarPickerGrid").appears(timeout: 5))
        // One day to the right, Return: tomorrow.
        // To the picker's own element, as a real keyboard reaches the key
        // window (the popover), not the main window `app.typeKey` aims at.
        let grid = element(app, "calendarPickerGrid")
        grid.typeKey(.rightArrow, modifierFlags: [])
        grid.typeKey(.return, modifierFlags: [])
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        let moved = UITestWait.until(5) { date.label == formatter.string(from: tomorrow) }
        // What the key path saw (first responder, key window, keyDown).
        let probe = element(app, "calendarPickerProbe")
        let trail = probe.exists ? probe.label : "(no probe)"
        let attachment = XCTAttachment(string: trail)
        attachment.name = "date picker key trail"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(moved, "the arrow moved one day: \(date.label); key trail: \(trail)")
    }

    func testColourMenuListsThePalette() {
        let app = launch()
        openPanel(app)
        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarEventEditor").appears(timeout: 5), "the editor")
        let colour = element(app, "calendarEditorColour")
        XCTAssertTrue(colour.appears(timeout: 5), "the colour menu")
        colour.click()
        for name in ["Calendar colour", "Tomato", "Banana"] {
            XCTAssertTrue(app.menuItems[name].appears(timeout: 5), "\(name) is in the menu")
        }
        app.typeKey(.escape, modifierFlags: [])
    }

    func testCalendarButtonShowsTheOnState() {
        let app = launch()
        let toggle = button(app)
        XCTAssertTrue(toggle.appears(timeout: 10), "the Calendar button")
        XCTAssertEqual(value(toggle), "off")
        XCTContext.runActivity(named: "Title bar, panel closed") { _ in attachTitleBar(app, "closed") }
        toggle.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5))
        XCTAssertTrue(UITestWait.until(5) { self.value(toggle) == "on" }, "on while the panel is open")
        XCTContext.runActivity(named: "Title bar, panel open") { _ in attachTitleBar(app, "open") }
        toggle.click()
        XCTAssertTrue(UITestWait.until(5) { self.value(toggle) == "off" }, "off again")
    }

    /// The window's top 60 pt, at full width: the sidebar toggle, the reading
    /// pane toggle and the Calendar button side by side, for the owner to
    /// compare in the CI artifacts. Kept always.
    private func attachTitleBar(_ app: XCUIApplication, _ state: String) {
        let window = app.windows.firstMatch
        let shot = window.screenshot()
        let image = shot.image
        var rect = CGRect(x: 0, y: 0, width: image.size.width, height: image.size.height)
        if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            let scale = CGFloat(cg.width) / max(window.frame.width, 1)
            let strip = CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: min(60 * scale, CGFloat(cg.height)))
            if let crop = cg.cropping(to: strip) {
                let attachment = XCTAttachment(image: NSImage(cgImage: crop, size: .zero))
                attachment.name = "title bar, panel \(state)"
                attachment.lifetime = .keepAlways
                add(attachment)
                return
            }
        }
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "window, panel \(state)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
