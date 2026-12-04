import XCTest

/// A half-typed address ("mario@") used to go into the To header as it was:
/// Gmail refused the draft ("Invalid To header") and the send. As Gmail, the
/// chip is an error, and Send keeps the message in compose with Gmail's
/// message instead of reaching the network (DEC-129). Demo data.
final class ComposeInvalidRecipientUITests: XCTestCase {
    func testIncompleteAddressBlocksSendAndStaysInCompose() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let demoThread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(demoThread.appears(timeout: 10))
        app.typeKey("c", modifierFlags: [])
        let compose = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(compose.appears(timeout: 5))
        let to = app.textFields.matching(identifier: "addressField.To").firstMatch
        XCTAssertTrue(to.appears(timeout: 5))
        to.click()

        // The comma commits the text as a chip, as Gmail does.
        to.typeText("mario@,")
        let chip = app.descendants(matching: .any)
            .matching(identifier: "addressChip.To.mario@").firstMatch
        XCTAssertTrue(chip.appears(timeout: 5), "the incomplete address stays as a chip")

        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: .command)

        let error = app.staticTexts.matching(identifier: "composeError").firstMatch
        XCTAssertTrue(error.appears(timeout: 5), "Send shows why it did not go")
        let text = (error.value as? String) ?? error.label
        XCTAssertTrue(text.contains("“mario@”") && text.contains("was not recognized"), text)
        XCTAssertTrue(compose.exists, "the message stays in compose")
        XCTAssertTrue(chip.exists, "the chip is not lost")
    }
}
