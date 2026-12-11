import XCTest

/// The query a reading-pane label chip's name runs (Gmail web's
/// `label:<name>` spelling, and the system chips' own operators).
final class LabelChipSearchTests: XCTestCase {

    func testUserLabelIsLowercasedWithSlashesAndSpacesAsDashes() {
        XCTAssertEqual(LabelChipSearch.query(labelId: "Label_1", name: "Projects/Alpha Beta"),
                       "label:projects-alpha-beta")
        XCTAssertEqual(LabelChipSearch.query(labelId: "Label_2", name: "Garden"), "label:garden")
        XCTAssertEqual(LabelChipSearch.query(labelId: "Label_3", name: "Clients/Acme/2026 Q1"),
                       "label:clients-acme-2026-q1")
    }

    func testNonASCIIIsKeptLowercased() {
        XCTAssertEqual(LabelChipSearch.token("Città/Ünïcode Ñandú"), "città-ünïcode-ñandú")
        XCTAssertEqual(LabelChipSearch.token("日本 語"), "日本-語")
    }

    func testOtherWhitespaceAndQuotesBecomeDashes() {
        // One search term whatever the name holds: no quoted span, no split.
        XCTAssertEqual(LabelChipSearch.token("a\tb\u{00A0}c\"d"), "a-b-c-d")
        let q = SearchQuery.parse(LabelChipSearch.query(labelId: "Label_9", name: "x\" from:y"))
        XCTAssertEqual(q.root, .term(.label("x--from:y")))
        // Parentheses and braces would open a group.
        XCTAssertEqual(LabelChipSearch.token("A (b) {c}"), "a--b---c-")
        XCTAssertEqual(SearchQuery.parse(LabelChipSearch.query(labelId: "Label_9", name: "a (b) OR c")).root,
                       .term(.label("a--b--or-c")))
    }

    func testSystemChipsUseGmailOperators() {
        XCTAssertEqual(LabelChipSearch.query(labelId: "INBOX", name: "Inbox"), "in:inbox")
        XCTAssertEqual(LabelChipSearch.query(labelId: "IMPORTANT", name: "Important"), "is:important")
        XCTAssertEqual(LabelChipSearch.query(labelId: "CATEGORY_UPDATES", name: "Updates"),
                       "category:updates")
        XCTAssertEqual(LabelChipSearch.query(labelId: "CATEGORY_FORUMS", name: "Forums"),
                       "category:forums")
        XCTAssertEqual(LabelChipSearch.query(labelId: "CATEGORY_SOCIAL", name: "Social"),
                       "category:social")
        XCTAssertEqual(LabelChipSearch.query(labelId: "CATEGORY_PROMOTIONS", name: "Promotions"),
                       "category:promotions")
    }

    func testTooltipUsesTheFullName() {
        XCTAssertEqual(LabelChipSearch.help(name: "Projects/Alpha Beta"),
                       "Search for all messages with label Projects/Alpha Beta")
    }
}
