import XCTest

/// Chat: faster updates (DEC-152). Needs a build with `DREAMAIL_CHAT=YES`,
/// as `ChatPanelUITests` (CI's Chat UI job runs this folder).
///
/// With `-chatDemoIncoming YES` the demo polls the open conversation at the
/// app's cadence (3 s with the panel shown and the app frontmost), and its
/// first poll brings a message from Ada: it must appear in the open
/// conversation within a few seconds, without reopening it.
final class ChatIncomingUITests: XCTestCase {
    func testIncomingMessageAppearsInTheOpenConversation() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO",
                                "-sidebarHidden", "NO",
                                "-chatDemoIncoming", "YES"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()

        let button = app.buttons.matching(identifier: "accountRail.chat").firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the Chat button is in the rail")
        button.click()
        let row = app.descendants(matching: .any).matching(identifier: "chatPanel.row.spaces/demoAda").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Ada's DM is listed")
        row.click()
        let conversation = app.descendants(matching: .any).matching(identifier: "chatPanel.conversation").firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))

        let incoming = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chatPanel.message.",
            "Final numbers are in")).firstMatch
        XCTAssertFalse(incoming.exists, "not there before the first poll")
        // 3 s cadence; the rest is margin for a loaded CI runner.
        XCTAssertTrue(incoming.waitForExistence(timeout: 8), "the incoming message appeared in the open conversation")

        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "chat-incoming-message"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
