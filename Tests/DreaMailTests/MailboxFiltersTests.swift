import XCTest

final class MailboxFiltersTests: XCTestCase {
    func testConflictingSavedFlagsNormalizeAndSurviveRoundTrip() throws {
        let legacy = Data(#"{"readOnly":true,"unreadOnly":true,"noAttachmentOnly":true,"hasAttachmentOnly":true,"senderContains":"Ada","hideCalendar":true}"#.utf8)
        let filters = try JSONDecoder().decode(FilterChips.self, from: legacy)
        XCTAssertEqual(filters.read, .unread)
        XCTAssertEqual(filters.attachments, .present)
        XCTAssertEqual(filters.calendar, .absent)
        XCTAssertEqual(filters.senderContains, "Ada")
        let data = try JSONEncoder().encode(filters)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(encoded["readOnly"] as? Bool, false)
        XCTAssertEqual(encoded["noAttachmentOnly"] as? Bool, false)
        XCTAssertEqual(try JSONDecoder().decode(FilterChips.self, from: data), filters)
    }
}

/// The filter row keeps Categories and the active filters longest, and puts
/// what does not fit behind "…" ("+ Filter" first).
final class FilterChipOverflowTests: XCTestCase {
    private let items = [
        FilterBarItem(id: "categories", slot: 0), FilterBarItem(id: "active.0", slot: 10),
        FilterBarItem(id: "labels", slot: 1), FilterBarItem(id: "unread", slot: 2),
        FilterBarItem(id: "archived", slot: 3), FilterBarItem(id: "filter", slot: 100),
    ]

    func testEverythingFits() {
        let split = FilterChipOverflow.split(items, shown: 6)
        XCTAssertEqual(split.visible.map(\.id), ["categories", "labels", "unread", "archived", "active.0", "filter"])
        XCTAssertTrue(split.hidden.isEmpty)
    }

    func testFilterGoesFirstThenTheQuickChips() {
        XCTAssertEqual(FilterChipOverflow.split(items, shown: 5).hidden.map(\.id), ["filter"])
        let split = FilterChipOverflow.split(items, shown: 2)
        XCTAssertEqual(split.visible.map(\.id), ["categories", "active.0"])
        XCTAssertEqual(split.hidden.map(\.id), ["labels", "unread", "archived", "filter"])
    }

    func testNothingFits() {
        XCTAssertTrue(FilterChipOverflow.split(items, shown: 0).visible.isEmpty)
    }

    // shownCount: three chips of 50, 60, 70 with spacing 8 need 196.

    func testAllChipsShownWhenTheyFit() {
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [50, 60, 70], available: 196,
                                                     spacing: 8, moreWidth: 20), 3)
    }

    func testChipsBesideTheMoreButtonWhenNotAllFit() {
        // "…" 20, then 50 + 8 and 60 + 8: 146 fits two, 145 only one.
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [50, 60, 70], available: 195,
                                                     spacing: 8, moreWidth: 20), 2)
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [50, 60, 70], available: 146,
                                                     spacing: 8, moreWidth: 20), 2)
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [50, 60, 70], available: 145,
                                                     spacing: 8, moreWidth: 20), 1)
    }

    func testOnlyTheMoreButtonInATinyRow() {
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [50, 60, 70], available: 40,
                                                     spacing: 8, moreWidth: 20), 0)
        XCTAssertEqual(FilterChipOverflow.shownCount(widths: [], available: 0,
                                                     spacing: 8, moreWidth: 20), 0)
    }
}
