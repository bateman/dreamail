import XCTest

final class SplitDividerHoldTests: XCTestCase {
    func testDraggingTheSidebarDividerHoldsTheReadingPane() {
        let move = SplitDividerHold.move(draggedDivider: 0, boundsWidth: 964, sidebarWidth: 240,
                                         paneWidth: 91, dividerThickness: 1)
        XCTAssertEqual(move, SplitDividerHold.Move(divider: 1, position: 872))
    }

    func testDraggingTheListPaneDividerHoldsTheSidebar() {
        let move = SplitDividerHold.move(draggedDivider: 1, boundsWidth: 964, sidebarWidth: 240,
                                         paneWidth: 91, dividerThickness: 1)
        XCTAssertEqual(move, SplitDividerHold.Move(divider: 0, position: 240))
    }

    func testOtherDividersAreLeftAlone() {
        XCTAssertNil(SplitDividerHold.move(draggedDivider: 2, boundsWidth: 964, sidebarWidth: 240,
                                           paneWidth: 91, dividerThickness: 1))
        XCTAssertNil(SplitDividerHold.move(draggedDivider: -1, boundsWidth: 964, sidebarWidth: 240,
                                           paneWidth: 91, dividerThickness: 1))
    }
}
