import XCTest

/// ⌃⌘S (View ▸ Hide / Show Sidebar) collapses and expands the sidebar, and
/// the menu title follows. Demo inbox.
final class SidebarToggleShortcutUITests: XCTestCase {
    func testControlCommandSTogglesTheSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t3").firstMatch.appears(timeout: 10))

        let compose = app.descendants(matching: .any).matching(identifier: "composeButton").firstMatch
        func wait(_ shown: Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while compose.exists != shown, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            return compose.exists == shown
        }

        // Start collapsed whatever an earlier suite left (← as in the other suites).
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(wait(false), "← collapses the sidebar")

        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(wait(true), "⌃⌘S shows the sidebar")

        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(wait(false), "⌃⌘S hides it again")
    }
}
