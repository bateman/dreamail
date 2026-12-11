import XCTest

/// "Account Settings…" opens Settings → Accounts, whose box offers the
/// label, the "Send as" name and a label color per account (system color
/// picker, organizer swatches, Default) with a preview of the ringed
/// avatar, always enabled; a pick applies at once and survives reopening. The
/// rail names the account avatar by its label. Demo inbox only: its
/// one account carries a "Personal" label and sends as "Alex Rivera".
final class AccountLabelColorUITests: XCTestCase {
    private let account = "you@example.com"

    func testSettingsPicksAndResetsTheLabelColor() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        // The short label list: a ~70-row sidebar makes every query slow.
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                // A saved accent must not change what this suite sees.
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }

        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        XCTAssertTrue(element(app, "threadRow.\(account):t3").appears(timeout: 10),
                      "demo inbox should load")
        // Choose the account in the rail (always visible): its tooltip and
        // VoiceOver name is the label, not the sender name.
        let avatar = element(app, "accountRail.account.\(account)")
        XCTAssertTrue(avatar.appears(timeout: 5), "account avatar in the rail")
        avatar.click()
        XCTAssertTrue(avatar.label.contains("Personal"),
                      "the avatar's name is the label: \(avatar.label)")
        XCTAssertFalse(avatar.label.contains("Alex Rivera"),
                       "the avatar does not show the sender name: \(avatar.label)")

        openAccountSettings(app)
        let picker = element(app, "accountLabelColorPicker.\(account)")
        XCTAssertTrue(picker.appears(timeout: 5), "the account box has a color picker")
        XCTAssertTrue(element(app, "accountLabelColorPreview.\(account)").exists,
                      "the color row previews the ringed avatar")
        XCTAssertTrue(picker.isEnabled)
        let defaultButton = element(app, "accountLabelColorDefault.\(account)")
        XCTAssertTrue(defaultButton.exists)
        XCTAssertFalse(defaultButton.isEnabled, "a new account uses the default color")

        let green = element(app, "accountLabelSwatch.\(account).Green")
        XCTAssertTrue(green.exists, "the organizer swatches are offered")
        green.click()
        XCTAssertTrue(defaultButton.isEnabled, "a chosen color can be reset")
        closeSettings(app, picker)

        openAccountSettings(app)
        XCTAssertTrue(picker.appears(timeout: 5))
        XCTAssertTrue(defaultButton.isEnabled, "the chosen color applied at once")
        defaultButton.click()
        XCTAssertFalse(defaultButton.isEnabled)
        closeSettings(app, picker)

        openAccountSettings(app)
        XCTAssertTrue(picker.appears(timeout: 5))
        XCTAssertFalse(defaultButton.isEnabled, "the reset to default applied at once")
        // Without "Send as" the color still shows (as the ring), so the
        // color row stays enabled.
        let sendAs = element(app, "accountSenderName.\(account)")
        XCTAssertTrue(sendAs.exists, "the box has the Send as field")
        sendAs.click()
        sendAs.typeKey("a", modifierFlags: .command)
        sendAs.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        XCTAssertTrue(picker.isEnabled, "the color row is enabled without a sender name")
        XCTAssertTrue(green.isEnabled, "the swatches are enabled without a sender name")
        green.click()
        XCTAssertTrue(defaultButton.isEnabled)
        closeSettings(app, picker)
    }

    /// Label and "Send as" commit on Return: the rail names the avatar by
    /// the new label; an emptied label falls back to the account id.
    func testLabelCommitsOnReturnAndEmptyFallsBack() {
        let app = launchDemo()
        let avatar = element(app, "accountRail.account.\(account)")
        XCTAssertTrue(avatar.appears(timeout: 5))
        openAccountSettings(app)
        let label = element(app, "accountLabel.\(account)")
        XCTAssertTrue(label.appears(timeout: 5), "the box has the Label field")
        focus(label)
        label.typeKey("a", modifierFlags: .command)
        label.typeText("Work\r")
        XCTAssertTrue(waitLabel(avatar, contains: "Work"), "label shows in the rail: \(avatar.label)")
        focus(label)
        label.typeKey("a", modifierFlags: .command)
        label.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        label.typeText("\r")
        XCTAssertTrue(waitLabel(avatar, contains: account), "an empty label falls back to the id: \(avatar.label)")
    }

    /// Clicks the field and waits for the keyboard focus: keys typed before
    /// SwiftUI moves the focus go nowhere.
    private func focus(_ field: XCUIElement) {
        field.click()
        XCTAssertTrue(UITestWait.until { (field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false },
                      "the field has the keyboard focus")
    }

    private func waitLabel(_ e: XCUIElement, contains text: String) -> Bool {
        let p = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: 5) == .completed
    }

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO", "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        XCTAssertTrue(element(app, "threadRow.\(account):t3").appears(timeout: 10))
        return app
    }

    /// Closes the Settings window (Cmd-W) and waits for its controls to go.
    private func closeSettings(_ app: XCUIApplication, _ control: XCUIElement) {
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(control.waitForNonExistence(timeout: 5), "Settings closed")
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Opens Settings → Accounts from the account avatar's context menu.
    private func openAccountSettings(_ app: XCUIApplication) {
        let avatar = element(app, "accountRail.account.\(account)")
        XCTAssertTrue(avatar.appears(timeout: 5), "account avatar in the rail")
        avatar.rightClick()
        let edit = app.menuItems["Account Settings…"]
        XCTAssertTrue(edit.appears(timeout: 5), "context menu offers Account Settings…")
        edit.click()
    }
}
