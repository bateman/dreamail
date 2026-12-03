import XCTest

/// Archiving the open conversation (`e`) opens the next one, t10, a Bcc'd
/// message whose reading pane shows the "VIA" row. Reading that row's
/// accessibility label used to recurse in SwiftUI until the app crashed
/// (a label set on a selectable Text): any query that reads labels, as
/// VoiceOver does, killed the app. Demo inbox: t9, then t10.
final class ArchiveAccessibilityUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        // Long enough for the queries below to find the toast.
        app.launchEnvironment["DREAMAIL_UNDO_TOAST_SECONDS"] = "30"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    func testTheTreeStaysReadableAfterArchivingTheOpenConversation() {
        let app = launch()
        let t9 = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t9").firstMatch
        XCTAssertTrue(t9.appears(timeout: 10), "demo inbox should load")
        t9.click()
        let subject = app.staticTexts.matching(identifier: "threadSubject").firstMatch
        XCTAssertTrue(subject.appears(timeout: 5), "t9 opens in the reading pane")

        app.typeKey("e", modifierFlags: [])
        // A selectable Text reports its words as the value, not the label.
        func shown() -> String { subject.label.isEmpty ? subject.value as? String ?? "" : subject.label }
        XCTAssertTrue(UITestWait.until { shown() == "Dinner Saturday?" },
                      "the archive opens the next conversation, t10 (\(shown()))")

        // A role query, then the VIA row: its label, and a query on every label.
        XCTAssertTrue(app.buttons["undoToast.undo"].appears(timeout: 5),
                      "the archive offers Undo")
        // The row's own label, read directly: the call that recursed.
        let row = app.descendants(matching: .any)
            .matching(identifier: "messageDeliveredTo").firstMatch
        XCTAssertTrue(row.appears(timeout: 5), "t10 shows the VIA row")
        XCTAssertTrue(row.label.hasPrefix("Delivered to "), "the row reads its address (\(row.label))")
        let byLabel = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Delivered to '")).firstMatch
        XCTAssertEqual(byLabel.identifier, "messageDeliveredTo")
        XCTAssertEqual(app.state, .runningForeground, "the app survives the queries")
    }
}
