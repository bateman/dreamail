import XCTest

/// Ask AI's title-bar circle and ⌥⌘M, in a build with the AI switch on (CI's
/// Chat job): it sits at the title bar's right end, left of Calendar's
/// circle when that switch is on too, no longer in the left group.
final class AskAIPanelUITests: XCTestCase {
    func testAskAIShortcutTogglesItsButton() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let ask = app.buttons["askAIButton"].firstMatch
        XCTAssertTrue(ask.appears(timeout: 10), "Ask AI's circle is in the title bar")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(ask.frame.minX, window.midX, "Ask AI is on the title bar's right side")
        let cal = app.buttons["calendarPanelButton"].firstMatch
        if cal.exists {
            XCTAssertLessThan(ask.frame.maxX, cal.frame.minX + 1, "Ask AI is left of Calendar")
            XCTAssertEqual(ask.frame.midY, cal.frame.midY, accuracy: 2)
        }
        XCTAssertEqual(ask.value as? String, "off")
        app.typeKey("m", modifierFlags: [.command, .option])
        XCTAssertTrue(UITestWait.until(5) { ask.value as? String == "on" }, "⌥⌘M opens Ask AI")
        app.menuBars.menuBarItems["View"].click()
        XCTAssertTrue(app.menuBars.menuItems["Ask AI"].exists, "View ▸ Ask AI")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("m", modifierFlags: [.command, .option])
        XCTAssertTrue(UITestWait.until(5) { ask.value as? String == "off" }, "⌥⌘M closes Ask AI")
    }
}
