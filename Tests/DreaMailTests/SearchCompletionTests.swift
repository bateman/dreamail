import XCTest

/// The search field's completion (Gmail web's): operators, operator values,
/// labels in Gmail's search spelling, contact addresses, and the grey
/// inline rest after the caret.
final class SearchCompletionTests: XCTestCase {
    private func complete(_ query: String, caret: Int? = nil, labels: [String] = [],
                          contacts: [ContactMiner.Contact] = [], recent: [String] = []) -> SearchCompletion.Result {
        SearchCompletion.suggestions(query: query, caret: caret ?? query.utf16.count, labels: labels,
                                     contacts: contacts, recent: recent)
    }

    private func texts(_ result: SearchCompletion.Result) -> [String] { result.suggestions.map(\.text) }

    func testOperatorNameCompletesToGmailsFirstValue() {
        let r = complete("label", labels: ["C/Collab"])
        XCTAssertEqual(texts(r), ["label:unread", "label:read", "label:starred", "label:important"])
        XCTAssertEqual(r.typed, "label")
        XCTAssertEqual(r.inline, ":unread")
        XCTAssertEqual(r.suggestions.first?.kind, .label)
    }

    func testOperatorValue() {
        let r = complete("is:unr")
        XCTAssertEqual(texts(r), ["is:unread"])
        XCTAssertEqual(r.inline, "ead")
        XCTAssertEqual(complete("has:att").inline, "achment")
    }

    func testBareOperatorWhenNoValueMatches() {
        XCTAssertEqual(texts(complete("filen")), ["filename:"])
        XCTAssertEqual(complete("filen").inline, "ame:")
    }

    func testNestedLabelFoundByItsOwnNameWithoutTheParent() {
        let labels = ["C/Collab", "Work"]
        let free = complete("collab", labels: labels)
        XCTAssertEqual(texts(free), ["label:c-collab"])
        XCTAssertEqual(free.suggestions.first?.detail, "C/Collab")
        XCTAssertEqual(free.inline, "", "not a prefix of the term: no grey text")

        XCTAssertEqual(texts(complete("label:coll", labels: labels)), ["label:c-collab"])
        let full = complete("label:c-", labels: labels)
        XCTAssertEqual(texts(full), ["label:c-collab"])
        XCTAssertEqual(full.inline, "collab")
    }

    func testFullNameMatchRanksBeforeAWordInsideIt() {
        let r = complete("label:col", labels: ["C/Collab", "Colors"])
        XCTAssertEqual(texts(r), ["label:colors", "label:c-collab"])
    }

    func testLabelNameWithSpacesTypedInQuotes() {
        let r = complete("label:\"my st", labels: ["My Stuff"])
        XCTAssertEqual(texts(r), ["label:my-stuff"])
        XCTAssertEqual(r.typed, "label:\"my st")
        let accepted = SearchCompletion.accept(r.suggestions[0], in: "label:\"my st", caret: 12)
        XCTAssertEqual(accepted.text, "label:my-stuff")
        XCTAssertEqual(accepted.caret, 14)
        XCTAssertEqual(texts(complete("stuff", labels: ["My Stuff"])), ["label:my-stuff"])
    }

    func testContactsAfterAnAddressOperator() {
        let contacts = [ContactMiner.Contact(name: "Alice Smith", email: "alice@example.com", weight: 5),
                        ContactMiner.Contact(name: "Bob Alison", email: "bob@example.com", weight: 9)]
        let r = complete("from:ali", contacts: contacts)
        XCTAssertEqual(texts(r), ["from:alice@example.com", "from:bob@example.com"],
                       "an address prefix first, a name word next")
        XCTAssertEqual(r.inline, "ce@example.com")
        XCTAssertEqual(r.suggestions[1].kind, .contact)
        XCTAssertEqual(r.suggestions[1].detail, "Bob Alison")
        XCTAssertEqual(texts(complete("to:m", contacts: contacts)).first, "to:me")
        XCTAssertEqual(texts(complete("subject:ali", contacts: contacts)), [], "no addresses after subject:")
    }

    func testRecentSearchesRankFirstWithinATier() {
        let r = complete("is:", recent: ["foo is:starred"])
        XCTAssertEqual(texts(r), ["is:starred", "is:unread", "is:read", "is:important"])
    }

    func testNothingToComplete() {
        XCTAssertEqual(complete(""), SearchCompletion.Result())
        XCTAssertEqual(complete("label "), SearchCompletion.Result(), "a space ends the word")
        XCTAssertEqual(texts(complete("is:unread")), [], "already complete")
        XCTAssertEqual(texts(complete("a OR")), [])
        XCTAssertEqual(texts(complete("\"label")), [], "inside a phrase")
    }

    func testAcceptReplacesTheWordAtTheCaret() {
        let first = complete("is:unread lab").suggestions[0]
        let end = SearchCompletion.accept(first, in: "is:unread lab", caret: 13)
        XCTAssertEqual(end.text, "is:unread label:unread")
        XCTAssertEqual(end.caret, 22)

        XCTAssertEqual(SearchCompletion.accept(first, in: "-lab", caret: 4).text, "-label:unread",
                       "the negation stays")

        let mid = complete("lab foo", caret: 3)
        XCTAssertEqual(mid.suggestions.first?.text, "label:unread")
        XCTAssertEqual(mid.inline, "", "grey text only with the caret at the end")
        XCTAssertEqual(SearchCompletion.accept(mid.suggestions[0], in: "lab foo", caret: 3).text,
                       "label:unread foo")
    }

    func testChipAddsItsTermOnce() {
        XCTAssertEqual(SearchCompletion.adding("has:attachment", to: "label "), "label has:attachment")
        XCTAssertEqual(SearchCompletion.adding("has:attachment", to: "x has:attachment"), "x has:attachment")
        XCTAssertEqual(SearchCompletion.adding("from:me", to: ""), "from:me")
    }

    func testBoldRange() {
        func bold(_ typed: String, _ text: String) -> String? {
            SearchCompletion.boldRange(of: typed, in: text).map { String(text[$0]) }
        }
        XCTAssertEqual(bold("label", "label:unread"), "label")
        XCTAssertEqual(bold("collab", "label:c-collab"), "collab")
        XCTAssertEqual(bold("label:coll", "label:c-collab"), "coll")
        XCTAssertEqual(bold("label:\"my st", "label:my-stuff"), "my-st")
    }
}
