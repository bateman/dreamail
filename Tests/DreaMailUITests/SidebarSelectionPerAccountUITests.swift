import XCTest

/// The sidebar view is remembered per account: A on Sent, then B starts on
/// its Inbox; back to A shows Sent again, back to B its Inbox; then the
/// same with A on a label (a missing label would fall back to the Inbox).
/// Demo inbox with a second, empty account (`DREAMAIL_DEMO_SECOND_ACCOUNT`).
/// The sidebar starts collapsed: system views are read on the icon strip,
/// the label on the list it shows.
final class SidebarSelectionPerAccountUITests: XCTestCase {
    private func element(_ root: XCUIElement, _ id: String) -> XCUIElement {
        root.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testEachAccountComesBackToItsOwnView() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_SECOND_ACCOUNT"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-showUnifiedInbox", "YES"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let a = element(app, "accountRail.account.you@example.com")
        let b = element(app, "accountRail.account.zoe@example.com")
        let inbox = element(app, "sidebarStrip.inbox")
        let sent = element(app, "sidebarStrip.sent")
        XCTAssertTrue(a.appears(timeout: 10) && b.exists, "two accounts in the rail")

        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected }, "A is on screen")
        XCTAssertTrue(sent.appears(timeout: 5), "the icon strip lists Sent")
        sent.click()
        XCTAssertTrue(UITestWait.until(5) { sent.isSelected }, "A is on Sent")

        b.click()
        XCTAssertTrue(UITestWait.until(5) { b.isSelected }, "B is on screen")
        XCTAssertTrue(UITestWait.until(5) { inbox.isSelected && !sent.isSelected },
                      "B starts on its Inbox, not on A's Sent")

        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected })
        XCTAssertTrue(UITestWait.until(5) { sent.isSelected && !inbox.isSelected },
                      "A comes back to Sent")

        b.click()
        XCTAssertTrue(UITestWait.until(5) { b.isSelected })
        XCTAssertTrue(UITestWait.until(5) { inbox.isSelected && !sent.isSelected },
                      "B comes back to its Inbox")

        // A label (the real lookup of the remembered label): A on "Work",
        // B, back to A lists "Work" again (t1 only, not the Inbox's t3).
        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected && sent.isSelected })
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        let work = element(app, "sidebar.label.you@example.com.Label_work")
        XCTAssertTrue(work.appears(timeout: 5), "the sidebar lists A's labels")
        work.click()
        let labeled = element(app, "threadRow.you@example.com:t1")
        let unlabeled = element(app, "threadRow.you@example.com:t3")
        XCTAssertTrue(labeled.appears(timeout: 5) && UITestWait.until(5) { !unlabeled.exists },
                      "A is on Work")
        b.click()
        XCTAssertTrue(UITestWait.until(5) { b.isSelected && !labeled.exists }, "B is on screen")
        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected })
        XCTAssertTrue(labeled.appears(timeout: 5) && UITestWait.until(5) { !unlabeled.exists },
                      "A comes back to Work")
    }

    /// A selects a thread, B, back to A: the same row is selected and the
    /// conversation is on screen.
    func testSelectedThreadComesBackWithTheAccount() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_SECOND_ACCOUNT"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-showUnifiedInbox", "YES"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let a = element(app, "accountRail.account.you@example.com")
        let b = element(app, "accountRail.account.zoe@example.com")
        XCTAssertTrue(a.appears(timeout: 10) && b.exists, "two accounts in the rail")
        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected })

        // In the narrow default window the conversation replaces the list, so
        // the thread is read from its subject, not from the row.
        let subject = app.staticTexts.matching(identifier: "threadSubject").firstMatch
        let row = element(app, "threadRow.you@example.com:t2")
        XCTAssertTrue(row.appears(timeout: 5))
        row.click()
        XCTAssertTrue(subject.appears(timeout: 5), "t2 is shown")
        // Selectable text exposes its string as `value`, not `label`.
        func text() -> String { (subject.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? subject.label }
        let opened = text()
        XCTAssertFalse(opened.isEmpty, "the subject is readable (value: \(String(describing: subject.value)))")

        b.click()
        XCTAssertTrue(UITestWait.until(5) { b.isSelected && !subject.exists },
                      "B is on screen with no conversation")
        a.click()
        XCTAssertTrue(UITestWait.until(5) { a.isSelected })
        XCTAssertTrue(subject.appears(timeout: 5), "A shows its conversation again")
        XCTAssertEqual(text(), opened, "the same one")
    }
}
