import XCTest

/// Gmail on the web saves a draft as it is, a half-typed address included,
/// and names it only at Send. Gmail's API refuses such a To header, so the
/// entry travels in `X-DreaMail-Invalid-Recipients` and comes back when the
/// draft is read again (a relaunch reads it from Gmail).
final class DraftRecipientsTests: XCTestCase {
    /// The draft as Gmail returns it: `raw`'s headers, unfolded, as a
    /// `messages.get` payload with the given labels.
    private func roundTrip(to: String, cc: String = "", bcc: String = "",
                           labels: [String] = ["DRAFT"]) throws -> Message {
        let raw = MIMEBuilder.build(from: "Ann <ann@example.com>", to: to, cc: cc, bcc: bcc,
                                    subject: "s", bodyText: "b")
        let text = String(decoding: raw, as: UTF8.self)
        let head = text.components(separatedBy: "\r\n\r\n")[0].replacingOccurrences(of: "\r\n ", with: " ")
        let headers = head.components(separatedBy: "\r\n").compactMap { line -> [String: String]? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return ["name": String(line[..<colon]),
                    "value": String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)]
        }
        let json: [String: Any] = ["id": "m1", "threadId": "t1", "labelIds": labels,
                                   "payload": ["mimeType": "text/plain", "headers": headers,
                                               "body": ["data": ""]]]
        let g = try JSONDecoder().decode(GMessage.self, from: JSONSerialization.data(withJSONObject: json))
        return MessageParser.parse(g, accountId: "ann@example.com").0
    }

    func testInvalidRecipientsComeBackWithTheDraft() throws {
        let draft = try roundTrip(to: "mario@, b@example.com", cc: "Mario Rossi", bcc: "@example.com")
        XCTAssertEqual(draft.toHeader, "b@example.com, mario@")
        XCTAssertEqual(draft.ccHeader, "Mario Rossi")
        XCTAssertEqual(draft.bccHeader, "", "a Bcc entry is never written where the others could read it")
        XCTAssertEqual(RecipientCheck.firstInvalid(to: draft.toHeader, cc: draft.ccHeader, bcc: draft.bccHeader),
                       RecipientCheck.Invalid(field: "To", text: "mario@"), "Send still refuses it")
    }

    func testNonASCIIAndQuotesSurviveAndTheHeaderIsASCII() throws {
        let line = try XCTUnwrap(DraftRecipients.headerLine(to: "\"Rossi, Mário\" <m@>", cc: ""))
        XCTAssertTrue(line.unicodeScalars.allSatisfy(\.isASCII), line)
        XCTAssertEqual(try roundTrip(to: "\"Rossi, Mário\" <m@>").toHeader, "\"Rossi, Mário\" <m@>")
    }

    func testValidListsWriteNoHeader() {
        XCTAssertNil(DraftRecipients.headerLine(to: "a@example.com", cc: "Bo <b@example.com>"))
        XCTAssertNil(DraftRecipients.headerLine(to: "", cc: ""))
    }

    func testLongListsAreFoldedAndCapped() throws {
        let many = (0..<80).map { "user\($0)@" }.joined(separator: ", ")
        let line = try XCTUnwrap(DraftRecipients.headerLine(to: many, cc: ""))
        let lines = line.components(separatedBy: "\r\n")
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertTrue(lines.dropFirst().allSatisfy { $0.hasPrefix(" ") })
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count <= 78 })
        XCTAssertEqual(try roundTrip(to: many).toHeader.components(separatedBy: ", ").count,
                       DraftRecipients.maxEntries)

        let huge = String(repeating: "é", count: 5_000)
        let one = try XCTUnwrap(DraftRecipients.headerLine(to: huge, cc: ""))
        XCTAssertLessThan(one.utf8.count, 998)
    }

    /// The header only ever adds entries that are not addresses, only to a
    /// draft, and never twice.
    func testRestoreAddsNoRealRecipient() {
        let forged = "to:victim%40example.com cc:a%40 cc:a%40 bcc:b%40 to:%0D%0Aline%40"
        let back = DraftRecipients.restore(to: "", cc: "a@", header: forged)
        XCTAssertEqual(back.to, "line@")
        XCTAssertEqual(back.cc, "a@")
    }

    func testNotRestoredOutsideDrafts() throws {
        XCTAssertEqual(try roundTrip(to: "mario@, b@example.com", labels: ["INBOX"]).toHeader, "b@example.com")
    }

    /// Compose reopens the draft with them as chips, as typed.
    func testReopenedDraftShowsThemAsChips() {
        XCTAssertEqual(ComposeView.draftChips("Bo <b@example.com>, mario@, \"Rossi, Mário\" <m@>, Mario Rossi"),
                       ["b@example.com", "mario@", "\"Rossi, Mário\" <m@>", "Mario Rossi"])
    }
}
