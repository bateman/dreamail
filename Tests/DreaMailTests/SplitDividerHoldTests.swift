import XCTest

final class SplitDividerHoldTests: XCTestCase {
    func testDraggingTheSidebarDividerHoldsTheReadingPane() {
        XCTAssertEqual(SplitDividerHold.heldColumn(draggedDivider: 0), 2)
    }

    func testDraggingTheListPaneDividerHoldsTheSidebar() {
        XCTAssertEqual(SplitDividerHold.heldColumn(draggedDivider: 1), 0)
    }

    func testOtherDividersAreLeftAlone() {
        XCTAssertNil(SplitDividerHold.heldColumn(draggedDivider: 2))
        XCTAssertNil(SplitDividerHold.heldColumn(draggedDivider: -1))
    }

    func testHeldPriorityBeatsTheDragConstraint() {
        // AppKit's drag constraint is `NSLayoutConstraint.Priority.dragThatCannotResizeWindow` (490).
        XCTAssertGreaterThan(SplitDividerHold.heldPriority, 490)
    }
}
