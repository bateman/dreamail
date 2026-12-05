import XCTest

final class ThreadRowWrappingTests: XCTestCase {
    func testSingleLineNeedsSixHundredSevenAndAHalfPointsAtScaleOne() {
        XCTAssertEqual(ThreadRowWrapping.minimumSingleLineWidth(fontScale: 1), 607.5, accuracy: 0.001)
        XCTAssertFalse(ThreadRowWrapping.wraps(width: 607.5, fontScale: 1))
        XCTAssertTrue(ThreadRowWrapping.wraps(width: 607, fontScale: 1))
    }

    /// The list column beside the reading pane (420–560 pt) wraps; a list
    /// that fills a 1024 pt window does not.
    func testReadingPaneColumnWrapsAndFullWidthListDoesNot() {
        XCTAssertTrue(ThreadRowWrapping.wraps(width: 420, fontScale: 1))
        XCTAssertTrue(ThreadRowWrapping.wraps(width: 560, fontScale: 1))
        XCTAssertFalse(ThreadRowWrapping.wraps(width: 900, fontScale: 1))
    }

    func testThresholdGrowsWithTheFontScale() {
        XCTAssertTrue(ThreadRowWrapping.wraps(width: 700, fontScale: 1.25))
        XCTAssertFalse(ThreadRowWrapping.wraps(width: 700, fontScale: 1))
        XCTAssertEqual(ThreadRowWrapping.minimumSingleLineWidth(fontScale: 2),
                       2 * ThreadRowWrapping.minimumSingleLineWidth(fontScale: 1), accuracy: 0.001)
    }

    /// The fixed parts it adds up match the row's own: the date slot is the
    /// four hover actions.
    func testTrailingPartHoldsTheHoverActions() {
        XCTAssertGreaterThanOrEqual(ThreadRowWrapping.trailingWidth,
                                    ThreadRowActionLayout.actionsWidth(fontScale: 1))
    }
}
