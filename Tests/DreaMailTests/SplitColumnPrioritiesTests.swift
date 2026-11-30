import XCTest
@testable import DreaMail

final class SplitColumnPrioritiesTests: XCTestCase {
    func testThreeColumnsOrder() throws {
        let sidebar = try XCTUnwrap(SplitColumnPriorities.priority(index: 0, count: 3))
        let list = try XCTUnwrap(SplitColumnPriorities.priority(index: 1, count: 3))
        let detail = try XCTUnwrap(SplitColumnPriorities.priority(index: 2, count: 3))
        // The list gives way first; the sidebar and the reading pane resist.
        XCTAssertGreaterThan(sidebar, detail)
        XCTAssertGreaterThan(detail, list)
    }

    func testOtherColumnCountsKeepDefaults() {
        XCTAssertNil(SplitColumnPriorities.priority(index: 0, count: 2))
        XCTAssertNil(SplitColumnPriorities.priority(index: 0, count: 1))
    }
}
