import XCTest

// shortcut: temporary diagnostic tests for the accessibility recursion after
// an archive; replaced by the regression test before the merge.
final class AXRecursionProbeUITests: XCTestCase {
    private func launch(_ env: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        for (k, v) in env { app.launchEnvironment[k] = v }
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

    private func open(_ app: XCUIApplication, _ id: String) {
        let r = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(id)").firstMatch
        XCTAssertTrue(r.appears(timeout: 10), "row \(id) is listed")
        r.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch
            .appears(timeout: 5), "\(id) opens")
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func queryButtons(_ app: XCUIApplication, _ what: String) {
        let n = app.buttons.count
        print("AXPROBE-TEST \(what): \(n) buttons, state \(app.state.rawValue)")
        XCTAssertGreaterThan(n, 0, what)
        XCTAssertEqual(app.state, .runningForeground, "\(what): the app still runs")
    }

    /// The in-app walk names the element whose label recurses.
    func testA_InAppWalkAfterArchive() {
        let app = launch(["DREAMAIL_AX_PROBE": "1"])
        open(app, "t9")
        app.typeKey("e", modifierFlags: [])
        settle(5)
        XCTAssertEqual(app.state, .runningForeground, "the app survives its own walk")
    }

    func testB_ArchiveWithEThenButtons() {
        let app = launch()
        open(app, "t9")
        app.typeKey("e", modifierFlags: [])
        settle(1.5)
        queryButtons(app, "after e")
    }

    func testC_NextWithJThenButtons() {
        let app = launch()
        open(app, "t9")
        app.typeKey("j", modifierFlags: [])
        settle(1.5)
        queryButtons(app, "after j")
    }

    func testD_ArchiveThenToastGoneThenButtons() {
        let app = launch(["DREAMAIL_UNDO_TOAST_SECONDS": "1"])
        open(app, "t9")
        app.typeKey("e", modifierFlags: [])
        settle(5)
        queryButtons(app, "after e, toast gone")
    }

    func testE_OpenOnlyThenButtons() {
        let app = launch()
        open(app, "t9")
        settle(1.5)
        queryButtons(app, "open only")
    }

    func testF_StarThenButtons() {
        let app = launch()
        open(app, "t9")
        app.typeKey("s", modifierFlags: [])
        settle(1.5)
        queryButtons(app, "after s")
    }
}
