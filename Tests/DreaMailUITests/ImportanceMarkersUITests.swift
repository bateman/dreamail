import XCTest

/// Gmail's importance marker after the star, and in the reading pane by the
/// subject (no Important chip). Demo inbox: t1 is important, t2 is not; t1 is
/// sent only to the user, t7 to the user and Sarah.
final class ImportanceMarkersUITests: XCTestCase {
    private func launch(density: String = "comfortable", indicators: Bool = false,
                        markers: Bool = true, theme: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_UI_ROW_BUTTONS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane", "-readingPaneHidden", "NO",
                                "-listDensity", density, "-appTheme", theme,
                                "-showPersonalLevelIndicators", indicators ? "YES" : "NO",
                                "-showImportanceMarkers", markers ? "YES" : "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func row(_ app: XCUIApplication, _ t: String) -> XCUIElement {
        element(app, "threadRow.you@example.com:\(t)")
    }

    private func marker(_ r: XCUIElement) -> XCUIElement {
        r.descendants(matching: .any).matching(identifier: "rowImportant").firstMatch
    }

    func testRowMarkerShowsStateAndToggles() {
        let app = launch()
        let r1 = row(app, "t1"), r2 = row(app, "t2")
        XCTAssertTrue(r1.appears(timeout: 10))
        XCTAssertEqual(marker(r1).label, "Mark as not important")
        XCTAssertEqual(marker(r1).value as? String, "Important")
        XCTAssertEqual(marker(r2).label, "Mark as important")
        XCTAssertEqual(marker(r2).value as? String, "Not important")
        let star = r2.descendants(matching: .any).matching(identifier: "rowStar").firstMatch
        XCTAssertLessThan(star.frame.midX, marker(r2).frame.midX, "the marker is after the star")

        marker(r2).click()
        XCTAssertTrue(UITestWait.until { self.marker(self.row(app, "t2")).value as? String == "Important" },
                      "a click marks the conversation important")
    }

    func testHeaderHasMarkerAndNoImportantChip() {
        let app = launch()
        XCTAssertTrue(row(app, "t1").appears(timeout: 10))
        row(app, "t1").click()
        let m = element(app, "threadImportant")
        XCTAssertTrue(m.appears(timeout: 10))
        XCTAssertEqual(m.value as? String, "Important")
        XCTAssertFalse(element(app, "labelChip.search.IMPORTANT").exists, "no Important chip")
        m.click()
        XCTAssertTrue(UITestWait.until { self.element(app, "threadImportant").value as? String == "Not important" })
    }

    func testCompactDensityKeepsTheMarker() {
        let app = launch(density: "compact")
        XCTAssertTrue(marker(row(app, "t1")).appears(timeout: 10))
    }

    func testPersonalLevelIndicatorsAreOffByDefaultAndShowWhenOn() {
        let off = launch()
        XCTAssertTrue(row(off, "t1").appears(timeout: 10))
        XCTAssertFalse(element(off, "rowPersonalLevel").exists)
        off.terminate()
        let app = launch(indicators: true)
        XCTAssertTrue(row(app, "t1").appears(timeout: 10))
        let ind = row(app, "t1").descendants(matching: .any).matching(identifier: "rowPersonalLevel").firstMatch
        XCTAssertTrue(ind.exists)
        XCTAssertEqual(ind.label, "Sent only to me")
        let g = row(app, "t7").descendants(matching: .any).matching(identifier: "rowPersonalLevel").firstMatch
        XCTAssertEqual(g.label, "Sent to me and others")
    }

    func testMarkersOffHidesThem() {
        let app = launch(markers: false)
        XCTAssertTrue(row(app, "t1").appears(timeout: 10))
        XCTAssertFalse(element(app, "rowImportant").exists)
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.windows.firstMatch.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        let dir = "/private/tmp/claude-501/s/178009541724/scratchpad/shots/feature-gmail-importance-markers"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    func testScreenshots() {
        for (theme, density, indicators) in [("light", "comfortable", false), ("dark", "comfortable", false),
                                             ("light", "compact", true), ("dark", "compact", true)] {
            let app = launch(density: density, indicators: indicators, theme: theme)
            XCTAssertTrue(row(app, "t1").appears(timeout: 10))
            row(app, "t1").click()
            XCTAssertTrue(element(app, "threadImportant").appears(timeout: 10))
            shot(app, "\(theme)-\(density)\(indicators ? "-indicators" : "")")
            app.terminate()
        }
    }
}
