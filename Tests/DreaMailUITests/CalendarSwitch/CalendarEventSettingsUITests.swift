import XCTest

/// Busy / Free, visibility and notifications in the Calendar panel's
/// editor (DEC-131), on the demo's calendars (the fake transport keeps
/// writes in memory for the app's run, never the network). Needs
/// `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only.
///
/// - A new event starts from its calendar's notifications (the demo's: a
///   popup 30 minutes before), Busy and Default visibility.
/// - The "?" next to the visibility menu is there (it opens Google's help
///   in the browser, checked on the source).
/// - Free, Private and a changed notification list are saved and come
///   back when the event is edited again.
final class CalendarEventSettingsUITests: XCTestCase {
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

    private func text(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    /// The panel's fields scroll under Cancel and Save, which stay at the
    /// bottom: a field below them is not under the pointer (on CI the "?"
    /// sat at y 675–688 of a window ending at 688, and its click hit the
    /// panel). The editor scrolls until the field is wholly above the
    /// buttons.
    private func reveal(_ app: XCUIApplication, _ id: String) {
        let target = element(app, id)
        XCTAssertTrue(target.appears(timeout: 5), id)
        let save = element(app, "calendarEditorSave")
        let editor = element(app, "calendarEventEditor")
        func clear() -> Bool { target.frame.maxY <= save.frame.minY - 8 && target.frame.minY > editor.frame.minY }
        var delta: CGFloat = -60
        for _ in 0..<12 where !clear() {
            // Up when it is under the buttons, down when above the fields.
            let wantsUp = target.frame.maxY > save.frame.minY - 8
            let before = target.frame.minY
            editor.scroll(byDeltaX: 0, deltaY: delta)
            let after = target.frame.minY
            // The other way when this one did not move it where it must go.
            if wantsUp ? after >= before : after <= before { delta = -delta }
        }
        XCTAssertTrue(clear(), "\(id) above Cancel and Save: \(target.frame) vs \(save.frame)")
    }

    /// A pop-up menu's choice.
    private func choose(_ app: XCUIApplication, _ id: String, _ item: String) {
        reveal(app, id)
        let menu = element(app, id)
        menu.click()
        let entry = app.menuItems[item]
        XCTAssertTrue(entry.appears(timeout: 5), "\(item) in \(id)")
        entry.click()
        XCTAssertTrue(UITestWait.until(5) { self.text(menu) == item }, "\(id) shows \(item): \(text(menu))")
        // The menu fades out after the pick. A click on CI right after it
        // (Remove, in two failed runs, with no scroll between) was
        // synthesized and did nothing: wait until the menu is gone.
        XCTAssertTrue(UITestWait.until(5) { !entry.exists }, "\(item) menu closed")
    }

    func testBusyVisibilityAndNotificationsAreSavedAndReadBack() {
        let app = launch()
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(UITestWait.until(10) { self.events(app, titled: "Design review").count == 1 },
                      "the demo day is in")

        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5), "the editor in the panel")

        // Google's defaults: Busy, Default visibility, the calendar's own
        // notification.
        XCTAssertEqual(text(element(app, "calendarEditorBusy")), "Busy")
        XCTAssertEqual(text(element(app, "calendarEditorVisibility")), "Default visibility")
        let firstCount = element(app, "calendarEditorNotificationCount.0")
        XCTAssertTrue(firstCount.appears(timeout: 5), "the calendar's notification")
        XCTAssertEqual(text(firstCount), "30")
        XCTAssertEqual(text(element(app, "calendarEditorNotificationUnit.0")), "minutes")
        XCTAssertFalse(element(app, "calendarEditorNotification.1").exists, "one, as the calendar has")

        // The "?": a link to Google's help (its action and tooltip are
        // checked on the source, CalendarEventSettingsTests; the browser
        // is not opened here).
        reveal(app, "calendarEditorVisibilityHelp")
        XCTAssertTrue(element(app, "calendarEditorVisibilityHelp").exists, "the \"?\"")

        // Back up to the title, scrolled away for the "?".
        reveal(app, "calendarEditorTitle")
        let title = element(app, "calendarEditorTitle")
        title.click()
        title.typeText("Focus block")
        choose(app, "calendarEditorBusy", "Free")
        choose(app, "calendarEditorVisibility", "Private")

        // The rows: a second one added, the first one's unit changed, then
        // the second removed.
        reveal(app, "calendarEditorAddNotification")
        element(app, "calendarEditorAddNotification").click()
        XCTAssertTrue(element(app, "calendarEditorNotification.1").appears(timeout: 5), "added")
        XCTAssertEqual(text(element(app, "calendarEditorNotificationCount.1")), "30", "Google's half an hour")
        choose(app, "calendarEditorNotificationUnit.0", "hours")
        reveal(app, "calendarEditorNotificationRemove.1")
        element(app, "calendarEditorNotificationRemove.1").click()
        var removed = UITestWait.until(5) { !self.element(app, "calendarEditorNotification.1").exists }
        if !removed {
            // On CI the first click after the unit menu closed was lost three
            // times: the menu was gone and the row untouched (screenshot of
            // run 47644783443). Keep the evidence, then click once more.
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "remove-not-applied"
            shot.lifetime = .keepAlways
            add(shot)
            element(app, "calendarEditorNotificationRemove.1").click()
            removed = UITestWait.until(5) { !self.element(app, "calendarEditorNotification.1").exists }
        }
        XCTAssertTrue(removed, "removed")

        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled })
        save.click()
        XCTAssertFalse(element(app, "calendarGuestPrompt").exists, "no guest, no question")
        let saved = events(app, titled: "Focus block").firstMatch
        XCTAssertTrue(saved.appears(timeout: 10), "saved")
        XCTAssertFalse(element(app, "calendarPanelWriteMessage").exists, "no error")

        // Edited again: what was saved.
        saved.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5), "its details")
        element(app, "calendarPopoverEdit").click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5), "edited in the panel")
        XCTAssertEqual(text(element(app, "calendarEditorBusy")), "Free")
        XCTAssertEqual(text(element(app, "calendarEditorVisibility")), "Private")
        XCTAssertEqual(text(element(app, "calendarEditorNotificationCount.0")), "30")
        XCTAssertEqual(text(element(app, "calendarEditorNotificationUnit.0")), "hours")
        XCTAssertFalse(element(app, "calendarEditorNotification.1").exists)
        element(app, "calendarEditorClose").click()
        XCTAssertFalse(element(app, "calendarDiscardConfirm").exists, "nothing changed: no question")
    }
}
