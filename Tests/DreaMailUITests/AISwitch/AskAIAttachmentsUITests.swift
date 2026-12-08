import XCTest

/// Ask AI reads a thread's attachments (DEC-172), in a build with the AI
/// switch on (CI's Chat job). The UI-test build's fake model calls
/// `get_thread_attachments` on the open thread and answers with the result:
/// demo t15's `invite.ics`, downloaded through the app's own path.
final class AskAIAttachmentsUITests: XCTestCase {
    func testAskAIReadsTheOpenThreadsAttachment() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO", "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let row = app.descendants(matching: .any).matching(identifier: "threadRow.you@example.com:t15").firstMatch
        XCTAssertTrue(row.appears(timeout: 10), "demo t15 is in the list")
        row.click()
        app.typeKey("m", modifierFlags: [.command, .option])
        let input = app.descendants(matching: .any).matching(identifier: "askAIInput").firstMatch
        XCTAssertTrue(input.appears(timeout: 5), "Ask AI opens")
        input.click()
        input.typeText("What does the attachment say?\r")

        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "SUMMARY:Design sync", "SUMMARY:Design sync")).firstMatch
        XCTAssertTrue(answer.appears(timeout: 15), "the attachment's text reached the model")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "askAIConfirmCard").firstMatch.exists,
                       "a read needs no confirmation")
    }
}
