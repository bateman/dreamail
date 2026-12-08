import XCTest

final class ImportanceMarkersTests: XCTestCase {
    private let me = "me@x.com"

    private func level(to: String, cc: String = "", unsub: String? = nil) -> PersonalLevel {
        PersonalLevel.of(to: to, cc: cc, listUnsubscribe: unsub, own: me)
    }

    func testOnlyYouIsDoubleArrow() {
        XCTAssertEqual(level(to: "Me <ME@x.com>"), .onlyYou)
        XCTAssertEqual(PersonalLevel.onlyYou.glyph, "»")
    }

    func testYouAndOthersIsSingleArrow() {
        XCTAssertEqual(level(to: "me@x.com, a@y.com"), .group)
        XCTAssertEqual(level(to: "me@x.com", cc: "a@y.com"), .group)
        XCTAssertEqual(PersonalLevel.group.glyph, "›")
    }

    func testMailingListAndBccGetNoArrow() {
        XCTAssertEqual(level(to: "me@x.com", unsub: "<mailto:u@y.com>"), .none)
        XCTAssertEqual(level(to: "undisclosed-recipients:;"), .none)
        XCTAssertEqual(level(to: "list@y.com"), .none)
        XCTAssertNil(PersonalLevel.none.glyph)
    }

    func testMarkerState() {
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: true), "Important")
        XCTAssertEqual(ImportanceMarkers.accessibilityValue(important: false), "Not important")
        XCTAssertNotEqual(ImportanceMarkers.help(important: true), ImportanceMarkers.help(important: false))
        XCTAssertTrue(ImportanceMarkers.markersDefault)
        XCTAssertFalse(ImportanceMarkers.indicatorsDefault)
    }

    func testDerivedThreadCarriesPersonalLevelOfNewestInboundMessage() throws {
        func m(_ id: String, to: String, labels: String, daysAgo: Double) -> Message {
            Message(id: "\(me):\(id)", accountId: me, gmailId: id, threadId: "\(me):t1",
                    fromHeader: "J <j@y.com>", toHeader: to, ccHeader: "", bccHeader: "",
                    subject: "S", date: Date(timeIntervalSinceNow: -daysAgo * 86_400),
                    snippet: "", bodyText: "", bodyHTML: nil, messageIdHeader: "",
                    referencesHeader: "", labelIds: labels, isUnread: false, hasAttachment: false)
        }
        let t = try XCTUnwrap(SyncEngine.deriveThread(
            threadKey: "\(me):t1", gmailThreadId: "t1", accountId: me,
            messages: [m("2", to: "j@y.com", labels: "SENT", daysAgo: 0),
                       m("1", to: "me@x.com", labels: "INBOX", daysAgo: 1)], existing: nil))
        XCTAssertEqual(t.personalLevel, PersonalLevel.onlyYou.rawValue)
    }
}
