import XCTest

/// Gmail's importance marker after the star, and in the reading pane by the
/// subject (no Important chip). Demo inbox: t1 is important, t2 is not; t1 is
/// sent only to the user, t7 to the user and another recipient.
final class ImportanceMarkersUITests: XCTestCase {
    private func launch(density: String = "comfortable", indicators: Bool = false,
                        markers: Bool = true, theme: String = "light",
                        wide: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_UI_ROW_BUTTONS"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane", "-readingPaneHidden", wide ? "YES" : "NO",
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

    /// Markers and indicators on: one marker per row, as in Gmail web (DEC-196).
    /// Its shape follows the level and its fill the importance; a click still
    /// toggles importance.
    func testIndicatorsOnMergeIntoTheMarker() {
        let off = launch()
        XCTAssertTrue(row(off, "t1").appears(timeout: 10))
        XCTAssertEqual(marker(row(off, "t1")).value as? String, "Important", "indicators off by default")
        off.terminate()
        let app = launch(indicators: true)
        let r1 = row(app, "t1")
        XCTAssertTrue(r1.appears(timeout: 10))
        XCTAssertFalse(element(app, "rowPersonalLevel").exists, "no separate indicator column")
        XCTAssertEqual(r1.descendants(matching: .any).matching(identifier: "rowImportant").count, 1)
        XCTAssertEqual(marker(r1).value as? String, "Important. Sent only to me")
        let v7 = { self.marker(self.row(app, "t7")).value as? String ?? "" }
        XCTAssertTrue(v7().hasSuffix(". Sent to me and others"), v7())
        let before = v7()
        marker(row(app, "t7")).click()
        XCTAssertTrue(UITestWait.until { v7() != before && v7().hasSuffix(". Sent to me and others") },
                      "a click toggles importance and keeps the level")
    }

    /// Indicators without markers: the chevrons only, not clickable.
    func testIndicatorsWithoutMarkersShowChevronsOnly() {
        let app = launch(indicators: true, markers: false)
        let r1 = row(app, "t1")
        XCTAssertTrue(r1.appears(timeout: 10))
        XCTAssertFalse(element(app, "rowImportant").exists)
        let ind = r1.descendants(matching: .any).matching(identifier: "rowPersonalLevel").firstMatch
        XCTAssertEqual(ind.label, "Sent only to me")
        let g = row(app, "t7").descendants(matching: .any).matching(identifier: "rowPersonalLevel").firstMatch
        XCTAssertEqual(g.label, "Sent to me and others")
    }

    func testMarkersOffHidesThem() {
        let app = launch(markers: false)
        XCTAssertTrue(row(app, "t1").appears(timeout: 10))
        XCTAssertFalse(element(app, "rowImportant").exists)
    }

    /// Wide single-line layout: [check] [star] [marker] sender, as in Gmail web.
    func testWideListPutsTheMarkerRightAfterTheStar() {
        let app = launch(indicators: true, wide: true)
        let r = row(app, "t2")
        XCTAssertTrue(r.appears(timeout: 10))
        let star = r.descendants(matching: .any).matching(identifier: "rowStar").firstMatch
        let m = marker(r)
        let sender = r.descendants(matching: .any).matching(identifier: "rowSender").firstMatch
        XCTAssertTrue(m.exists)
        XCTAssertGreaterThan(m.frame.minX, star.frame.maxX - 1, "the marker is right of the star")
        XCTAssertLessThan(m.frame.minX - star.frame.maxX, 16, "and right after it")
        if sender.exists { XCTAssertLessThan(m.frame.maxX, sender.frame.minX) }
        let a = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        a.name = "light-wide-indicators"
        a.lifetime = .keepAlways
        add(a)
    }
}
