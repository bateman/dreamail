import XCTest

/// The Contacts panel's sections (K3): scope, order, filter, and the
/// consent offer. Pure; no network.
final class ContactsPanelTests: XCTestCase {
    private let saved = ContactsPanelTests.sorted([
        PeopleContact(name: "Robin", email: "robin@example.com", source: .saved, starred: false, accountId: "a@example.com"),
        PeopleContact(name: "Zoe", email: "zoe@example.com", source: .saved, starred: true, accountId: "a@example.com"),
        PeopleContact(name: "Émile", email: "emile@example.com", source: .saved, starred: false, accountId: "a@example.com"),
        PeopleContact(name: "", email: "noname@example.com", source: .saved, starred: false, accountId: "a@example.com"),
        PeopleContact(name: "Other Account", email: "oa@example.com", source: .saved, starred: false, accountId: "b@example.com"),
    ])
    private let other = ContactsPanelTests.sorted([
        PeopleContact(name: "Olive", email: "olive@example.com", source: .other, starred: false, accountId: "a@example.com"),
        PeopleContact(name: "Robin Again", email: "robin@example.com", source: .other, starred: false, accountId: "a@example.com"),
    ])

    private static func sorted(_ list: [PeopleContact]) -> [PeopleContact] {
        list.sorted(by: ContactsPanelModel.order)
    }

    func testStarredFirstThenNameThenUnnamedLast() {
        let s = ContactsPanelModel.sections(saved: saved, other: other, accounts: ["a@example.com"], matching: "")
        XCTAssertEqual(s.saved.map(\.email),
                       ["zoe@example.com", "emile@example.com", "robin@example.com", "noname@example.com"])
        XCTAssertEqual(s.saved.first?.starred, true)
        XCTAssertEqual(s.saved.last?.title, "noname@example.com", "no name: the address is the title")
    }

    func testScopeAndDuplicateAddresses() {
        let one = ContactsPanelModel.sections(saved: saved, other: other, accounts: ["a@example.com"], matching: "")
        XCTAssertFalse(one.saved.contains { $0.accountId == "b@example.com" })
        XCTAssertEqual(one.other.map(\.email), ["olive@example.com"], "a saved address is not repeated")
        let all = ContactsPanelModel.sections(saved: saved, other: other,
                                              accounts: ["a@example.com", "b@example.com"], matching: "")
        XCTAssertEqual(all.saved.count, 5)
        XCTAssertTrue(ContactsPanelModel.sections(saved: saved, other: other, accounts: [], matching: "").isEmpty)
    }

    func testFilterIgnoresCaseAndDiacriticsOnNameAndAddress() {
        let accounts: Set = ["a@example.com"]
        XCTAssertEqual(ContactsPanelModel.sections(saved: saved, other: other, accounts: accounts, matching: "EMILE")
            .saved.map(\.email), ["emile@example.com"])
        XCTAssertEqual(ContactsPanelModel.sections(saved: saved, other: other, accounts: accounts, matching: "émile")
            .saved.map(\.email), ["emile@example.com"])
        XCTAssertEqual(ContactsPanelModel.sections(saved: saved, other: other, accounts: accounts, matching: " olive@exa ")
            .other.map(\.email), ["olive@example.com"])
        XCTAssertTrue(ContactsPanelModel.sections(saved: saved, other: other, accounts: accounts, matching: "nobody").isEmpty)
    }

    func testDuplicateAddressesDifferingInCaseShowOnce() {
        let a = [PeopleContact(name: "A", email: "x@example.com", source: .saved, starred: false, accountId: "a"),
                 PeopleContact(name: "B", email: "X@example.com", source: .saved, starred: false, accountId: "a")]
        XCTAssertEqual(ContactsPanelModel.sections(saved: a, other: [], accounts: ["a"], matching: "").saved.count, 1)
    }

    func testConnectTargetOnlyWithoutAConnectedAccount() {
        let status: [String: ContactsAccountStatus] = ["a": .connected, "b": .notConnected, "c": .needsConsent]
        func target(_ ids: [String]) -> String? {
            ContactsPanelModel.connectTarget(accounts: ids) { status[$0] ?? .notConnected }
        }
        XCTAssertNil(target(["a", "b"]), "one connected account in scope is enough")
        XCTAssertEqual(target(["b"]), "b")
        XCTAssertEqual(target(["c", "b"]), "b")
        XCTAssertNil(target(["c"]), "a reconnect is Settings' (cached contacts still show)")
        XCTAssertNil(target([]))
    }
}
