import AppKit
import XCTest

/// The View menu names each panel with a fixed title and ⌥⌘P toggles Contacts. Calendar and Ask AI
/// exist only in a build with their switch on (CI's smoke shards have both
/// off): each is asserted present when its switch is on and absent when off.
/// ⌥⌘M and Ask AI's place run with the AI switch on, in AISwitch/AskAIPanelUITests.
final class PanelShortcutsUITests: XCTestCase {
    /// The app's Info.plist, read from the build products next to this
    /// bundle: the same keys `AIFeatures` and `CalendarFeatures` read.
    private static let appInfo: [String: Any]? = {
        // …/Products/<config>/DreaMailUITests-Runner.app/Contents/PlugIns/DreaMailUITests.xctest
        var products = Bundle(for: PanelShortcutsUITests.self).bundleURL
        for _ in 0..<4 { products.deleteLastPathComponent() }
        let apps = (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? []
        return apps.lazy.filter { $0.pathExtension == "app" }
            .compactMap { Bundle(url: $0)?.infoDictionary }
            .first { $0["DreaMailAIFeatures"] != nil }
    }()

    private func built(_ key: String) throws -> Bool {
        let info = try XCTUnwrap(Self.appInfo, "the app's Info.plist next to the test bundle")
        let raw = (info[key] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return ["yes", "true", "1"].contains(raw)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    func testContactsShortcutTogglesThePanel() {
        let app = launch()
        let panel = app.descendants(matching: .any)["contactsPanel"]
        app.typeKey("p", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.appears(timeout: 5), "⌥⌘P opens Contacts")
        app.typeKey("p", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "⌥⌘P closes Contacts")
    }

    func testViewMenuHasFixedPanelTitles() throws {
        let calendar = try built("DreaMailCalendar"), ai = try built("DreaMailAIFeatures")
        let app = launch()
        // The title-bar circles: each one there exactly when its switch is.
        XCTAssertEqual(app.buttons["calendarPanelButton"].firstMatch.appears(timeout: 10), calendar,
                       "Calendar's button iff the Calendar switch is on")
        XCTAssertEqual(app.buttons["askAIButton"].firstMatch.appears(timeout: 2), ai,
                       "Ask AI's button iff the AI switch is on")
        app.menuBars.menuBarItems["View"].click()
        for (title, shown) in [("Calendar", calendar), ("Ask AI", ai), ("Contacts", true)] {
            XCTAssertEqual(app.menuBars.menuItems[title].exists, shown, "View ▸ \(title)")
        }
        XCTAssertFalse(app.menuBars.menuItems["Show Calendar"].exists)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "view-menu"
        a.lifetime = .keepAlways
        add(a)
        app.typeKey(.escape, modifierFlags: [])
    }
}
