import XCTest

/// The sidebar view is remembered per account: A on Sent, then B starts on
/// its Inbox; back to A shows Sent again, back to B its Inbox. Demo inbox
/// with a second, empty account (`DREAMAIL_DEMO_SECOND_ACCOUNT`); the
/// sidebar starts collapsed, so the views are read on the icon strip.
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
    }
}
