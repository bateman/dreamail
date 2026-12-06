import XCTest

/// Demo t15 holds an invitation and its update (DEC-156): the older card
/// can no longer be answered and says why, the newer one can.
final class SupersededInviteUITests: XCTestCase {
    private let account = "you@example.com"

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane",
                                // Stored overrides must not move `;`.
                                "-keyBindings", ""]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// t15 is the oldest Inbox conversation: scroll the list down to it, open it.
    private func openT15(_ app: XCUIApplication) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        XCTAssertTrue(element("threadRow.\(account):t1", in: app).appears(timeout: 10))
        let row = element("threadRow.\(account):t15", in: app)
        guard let overList = app.threadListPoint() else {
            XCTFail("no thread row on screen"); return
        }
        var tries = 0
        while !(row.exists && row.isHittable), tries < 20 {
            overList.scroll(byDeltaX: 0, deltaY: -300)
            tries += 1
        }
        XCTAssertTrue(row.exists && row.isHittable, "the t15 row is on screen")
        row.click()
    }

    func testOlderInvitationCardIsDisabledWithItsNotice() {
        let app = launch()
        openT15(app)
        // The older message opens collapsed: `;` opens every message, so
        // both cards show.
        let collapsed = app.buttons.matching(identifier: "messageRowExpand")
        XCTAssertTrue(collapsed.firstMatch.appears(timeout: 10))
        app.typeKey(";", modifierFlags: [])
        XCTAssertTrue(UITestWait.until(8) { collapsed.count == 0 }, "every message is open")

        let accepts = app.buttons.matching(identifier: "calendarRSVP.ACCEPTED")
        XCTAssertTrue(UITestWait.until(10) { accepts.count == 2 },
                      "two invitation cards, found \(accepts.count)")
        let notice = element("calendarInviteSuperseded", in: app)
        XCTAssertTrue(notice.appears(timeout: 10), "the older card says why")
        XCTAssertTrue(notice.label.contains("This invitation has been updated"), notice.label)

        let ordered = accepts.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        guard ordered.count == 2 else {
            let tree = XCTAttachment(string: app.windows.firstMatch.debugDescription)
            tree.name = "Window hierarchy"
            tree.lifetime = .keepAlways
            add(tree)
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            shot.name = "Window"
            shot.lifetime = .keepAlways
            add(shot)
            return
        }
        XCTAssertTrue(UITestWait.until(5) { !ordered[0].isEnabled },
                      "the older card's Accept is disabled")
        XCTAssertTrue(ordered[1].isEnabled, "the newer card's Accept is enabled")
        XCTAssertLessThan(notice.frame.minY, ordered[1].frame.minY,
                          "the notice belongs to the older card")
        for status in ["DECLINED", "TENTATIVE"] {
            let buttons = app.buttons.matching(identifier: "calendarRSVP.\(status)")
                .allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(buttons.map(\.isEnabled), [false, true], status)
        }

        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Superseded invitation (demo t15)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
