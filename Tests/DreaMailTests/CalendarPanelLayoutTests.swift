import XCTest

/// Where the Calendar panel's width comes from (DEC-111, §8.2): the list and
/// the conversation in proportion, never the sidebar, never the layout mode;
/// narrower when they cannot give it, overlay below 340 pt (the event
/// editor's width, DEC-129) or a 900 pt window; given back in the current
/// proportion on close.
final class CalendarPanelLayoutTests: XCTestCase {
    private typealias Layout = CalendarPanelLayout

    private func open(list: CGFloat, pane: CGFloat, stored: CGFloat = 340,
                      host: CGFloat = 1_400) -> Layout.Opening {
        Layout.opening(list: list, pane: pane, stored: stored,
                       listMin: Layout.listMinWidth, paneMin: Layout.paneMinWidth,
                       column: pane, hostWidth: host)
    }

    func testRangeAndDefault() {
        XCTAssertEqual(Layout.minWidth, 340, "the event editor fits without a cut field")
        XCTAssertEqual(Layout.maxWidth, 480)
        XCTAssertEqual(Layout.defaultWidth, 340)
        XCTAssertEqual(Layout.clampedWidth(400), 400)
        XCTAssertEqual(Layout.clampedWidth(300), 340, "a width stored before DEC-129 opens at the new minimum")
        XCTAssertEqual(Layout.clampedWidth(100), 340)
        XCTAssertEqual(Layout.clampedWidth(2_000), 480)
        XCTAssertEqual(Layout.clampedWidth(.nan), 340)
        XCTAssertEqual(Layout.clampedWidth(0), 340)
        XCTAssertEqual(Layout.clampedWidth(-50), 340)
    }

    func testPanelMinimumIsLoweredOnlyForUITests() {
        XCTAssertEqual(Layout.resolvedMinWidth(environment: [:]), 340)
        XCTAssertEqual(Layout.resolvedMinWidth(environment: ["DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "260"]), 340)
        XCTAssertEqual(Layout.resolvedMinWidth(
            environment: ["DREAMAIL_UI_TEST": "1", "DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "260"]), 260)
        XCTAssertEqual(Layout.resolvedMinWidth(
            environment: ["DREAMAIL_UI_TEST": "1", "DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "500"]), 340,
                       "never above the editor's width")
        XCTAssertEqual(Layout.resolvedMinWidth(
            environment: ["DREAMAIL_UI_TEST": "1", "DREAMAIL_CALENDAR_PANEL_MIN_WIDTH": "x"]), 340)
    }

    func testPaneMinimumIsLoweredOnlyForUITests() {
        XCTAssertEqual(Layout.paneMinWidth, 360)
        XCTAssertEqual(Layout.resolvedPaneMinWidth(environment: [:]), 360)
        XCTAssertEqual(Layout.resolvedPaneMinWidth(
            environment: ["DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "100"]), 360)
        XCTAssertEqual(Layout.resolvedPaneMinWidth(
            environment: ["DREAMAIL_UI_TEST": "1", "DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "100"]), 100)
        XCTAssertEqual(Layout.resolvedPaneMinWidth(
            environment: ["DREAMAIL_UI_TEST": "1", "DREAMAIL_CALENDAR_PANE_MIN_WIDTH": "x"]), 360)
    }

    func testListAndPaneKeepTheirProportion() {
        let opening = open(list: 700, pane: 1_050)
        XCTAssertEqual(opening.placement, .pushed(width: 340))
        XCTAssertEqual(opening.listGives, 136)
        // 564 : 846 is 700 : 1050.
        let list = 700 - opening.listGives
        let pane = 1_050 - (340 - opening.listGives)
        XCTAssertEqual(list / pane, 700 / 1_050, accuracy: 0.001)
    }

    func testWidthsStayWholePoints() {
        let opening = open(list: 613, pane: 777, stored: 351)
        XCTAssertEqual(opening.placement, .pushed(width: 351))
        XCTAssertEqual(opening.listGives, opening.listGives.rounded())
        XCTAssertEqual(opening.listGives, 155) // 351 × 613 / 1390 = 154.8
    }

    func testOpensAtTheWidestThatFitsWhenTheStoredWidthDoesNot() {
        // Room: 80 from the list, 280 from the pane; 400 pt stored.
        let opening = open(list: 500, pane: 640, stored: 400)
        XCTAssertEqual(opening.placement, .pushed(width: 360))
        // Both go to their minimum: neither gives more than it has.
        XCTAssertEqual(opening.listGives, 80)
        XCTAssertEqual(500 - opening.listGives, Layout.listMinWidth)
        XCTAssertEqual(640 - (360 - opening.listGives), Layout.paneMinWidth)
    }

    func testOneSideAtItsMinimumLeavesItToTheOther() {
        // The list has nothing to give: the pane gives all of it.
        let opening = open(list: 420, pane: 900)
        XCTAssertEqual(opening.placement, .pushed(width: 340))
        XCTAssertEqual(opening.listGives, 0)
        // The pane below its minimum (no minimum before the panel): the
        // list gives all of it.
        let other = open(list: 900, pane: 300)
        XCTAssertEqual(other.placement, .pushed(width: 340))
        XCTAssertEqual(other.listGives, 340)
    }

    func testOverlaysWhenLessThan340PointsAreFree() {
        let opening = open(list: 450, pane: 400)
        XCTAssertEqual(opening.placement, .overlay(width: 340))
        XCTAssertEqual(opening.listGives, 0, "an overlay resizes nothing")
        // Exactly 340 still pushes.
        XCTAssertEqual(open(list: 600, pane: 520).placement, .pushed(width: 340))
        XCTAssertEqual(open(list: 600, pane: 519).placement, .overlay(width: 340))
    }

    func testOverlayNeverCoversTheWholeColumn() {
        XCTAssertEqual(Layout.opening(list: 430, pane: 300, stored: 340,
                                      listMin: 420, paneMin: 360,
                                      column: 300, hostWidth: 1_400).placement,
                       .overlay(width: 260))
        XCTAssertEqual(Layout.overlayWidth(480, column: 1_000), 480)
        XCTAssertEqual(Layout.overlayWidth(480, column: 420), 380)
        XCTAssertEqual(Layout.overlayWidth(300, column: 20), 0)
    }

    /// The editor opens in the panel (DEC-129): over a conversation at its
    /// 360 pt minimum the overlay keeps the editor's 340 pt, not 320.
    func testOverlayKeepsTheEditorsWidthWhileTheColumnHasIt() {
        XCTAssertEqual(Layout.overlayWidth(480, column: 360), 340)
        XCTAssertEqual(Layout.overlayWidth(340, column: 340), 340)
        XCTAssertEqual(Layout.overlayWidth(480, column: 339), 299, "a narrower column: 40 pt left, as before")
    }

    func testBelow900PointsAlwaysOverlays() {
        let opening = open(list: 1_000, pane: 1_000, host: 899)
        XCTAssertEqual(opening.placement, .overlay(width: 340))
        XCTAssertEqual(opening.listGives, 0)
        XCTAssertEqual(open(list: 1_000, pane: 1_000, host: 900).placement, .pushed(width: 340))
    }

    func testStoredWidthIsClampedOnOpening() {
        XCTAssertEqual(open(list: 1_000, pane: 1_000, stored: 900).placement, .pushed(width: 480))
        XCTAssertEqual(open(list: 1_000, pane: 1_000, stored: 10).placement, .pushed(width: 340))
    }

    /// Only divider 1 moves: the sidebar's width is not an input and is not
    /// changed, and the list and the reading pane's column together keep
    /// their total, so nothing outside them moves.
    func testSidebarAndTotalUntouchedAcrossOpenAndClose() {
        let sidebar: CGFloat = 240
        let list: CGFloat = 700, column: CGFloat = 800
        let opening = open(list: list, pane: column)
        guard case .pushed(let width) = opening.placement else { return XCTFail("not pushed") }
        // Divider 1 moves left by `listGives`: the list shrinks, the third
        // column grows by as much and holds the panel.
        let openList = list - opening.listGives
        let openColumn = column + opening.listGives
        XCTAssertEqual(sidebar + openList + openColumn, sidebar + list + column)
        XCTAssertGreaterThanOrEqual(openList, Layout.listMinWidth)
        XCTAssertGreaterThanOrEqual(openColumn - width, Layout.paneMinWidth)
        // Closing gives back exactly what each had.
        let gets = Layout.share(width, list: openList, pane: openColumn - width)
        XCTAssertEqual(openList + gets, list)
        XCTAssertEqual(openColumn - gets, column)
    }

    func testClosingAfterADragKeepsTheLatestProportion() {
        // The user dragged divider 1 while the panel was open: 600 | 600.
        XCTAssertEqual(Layout.share(300, list: 600, pane: 600), 150)
        XCTAssertEqual(Layout.share(300, list: 0, pane: 0), 0)
    }

    /// The panel's width is not taken off the width the layout mode is
    /// computed from: a window wide enough for three panes keeps them with
    /// the panel open (unlike Ask AI).
    func testLayoutModeDoesNotDependOnThePanel() {
        let width = MailLayout.modeWidth(host: 1_200, askAIPanel: 0, stripShown: false)
        XCTAssertEqual(MailLayout.mode(width: width, readingPaneHidden: false, hasSelection: true),
                       .threePane)
        XCTAssertEqual(MailLayout.mode(width: 1_000, readingPaneHidden: false, hasSelection: true),
                       .compactDetail)
    }

    func testSingleColumnTakesTheWidthFromItself() {
        // List only: the list column, down to the list's minimum.
        let list = Layout.opening(list: 900, pane: 0, stored: 340, listMin: Layout.listMinWidth,
                                  paneMin: 0, column: 900, hostWidth: 1_200)
        XCTAssertEqual(list.placement, .pushed(width: 340))
        let narrow = Layout.opening(list: 780, pane: 0, stored: 400, listMin: Layout.listMinWidth,
                                    paneMin: 0, column: 780, hostWidth: 1_000)
        XCTAssertEqual(narrow.placement, .pushed(width: 360))
        let overlay = Layout.opening(list: 700, pane: 0, stored: 340, listMin: Layout.listMinWidth,
                                     paneMin: 0, column: 700, hostWidth: 1_000)
        XCTAssertEqual(overlay.placement, .overlay(width: 340))
        // Split compose: its column has no room to give.
        let compose = Layout.opening(list: 1_000, pane: 0, stored: 340, listMin: .infinity,
                                     paneMin: 0, column: 1_000, hostWidth: 1_400)
        XCTAssertEqual(compose.placement, .overlay(width: 340))
    }

    /// Ask AI and Calendar: one side panel at a time, whichever opened last.
    func testSidePanelsCloseEachOther() {
        XCTAssertTrue(Layout.sidePanels(opening: .calendar, calendar: true, askAI: true) == (true, false))
        XCTAssertTrue(Layout.sidePanels(opening: .askAI, calendar: true, askAI: true) == (false, true))
        XCTAssertTrue(Layout.sidePanels(opening: .calendar, calendar: true, askAI: false) == (true, false))
        XCTAssertTrue(Layout.sidePanels(opening: .askAI, calendar: false, askAI: true) == (false, true))
    }

    func testShrinkingSwitchesToOverlay() {
        XCTAssertFalse(Layout.needsOverlay(column: 660, panel: 300, contentMin: 360))
        XCTAssertFalse(Layout.needsOverlay(column: 659.6, panel: 300, contentMin: 360))
        XCTAssertTrue(Layout.needsOverlay(column: 659, panel: 300, contentMin: 360))
    }

    func testShareOfAResize() {
        // Wider by 60 at 700 | 800: the list gives 28.
        XCTAssertEqual(Layout.share(60, list: 700, pane: 800, listRoom: 280), 28)
        // The list at its minimum gives nothing.
        XCTAssertEqual(Layout.share(60, list: 420, pane: 800, listRoom: 0), 0)
        // Narrower by 60: the list gets 28 back.
        XCTAssertEqual(Layout.share(-60, list: 700, pane: 800, listRoom: 280), -28)
    }

    func testDraggingTheEdge() {
        // Leading edge: dragging left widens.
        XCTAssertEqual(Layout.draggedWidth(start: 340, translation: -50, column: 1_000,
                                           contentMin: 360, pushed: true), 390)
        XCTAssertEqual(Layout.draggedWidth(start: 340, translation: 100, column: 1_000,
                                           contentMin: 360, pushed: true), 340, "never below the editor's width")
        XCTAssertEqual(Layout.draggedWidth(start: 340, translation: -500, column: 1_000,
                                           contentMin: 360, pushed: false), 480)
        // An overlay never covers the whole column.
        XCTAssertEqual(Layout.draggedWidth(start: 340, translation: -200, column: 420,
                                           contentMin: 360, pushed: false), 380)
        // Pushed, the conversation keeps its minimum.
        XCTAssertEqual(Layout.draggedWidth(start: 340, translation: -100, column: 760,
                                           contentMin: 360, pushed: true), 400)
    }
}
