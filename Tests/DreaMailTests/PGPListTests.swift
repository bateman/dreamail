import XCTest
@testable import DreaMail

/// The message list's padlock and snippet (OpenPGP, plan item 10): decided
/// from the MIME structure alone. Never a signature verdict in the list.
final class PGPListTests: XCTestCase {
    private func gmail(snippet: String, payload: String) throws -> GMessage {
        try JSONDecoder().decode(GMessage.self, from: Data("""
            {"id": "m1", "threadId": "t1", "snippet": \(Self.json(snippet)), "payload": \(payload)}
            """.utf8))
    }

    private static func json(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private func ct(_ type: String, _ proto: String) -> String {
        "multipart/\(type); protocol=\\\"\(proto)\\\"; boundary=\\\"b\\\""
    }

    private var encrypted: String {
        """
        {"mimeType": "multipart/encrypted",
         "headers": [{"name": "Content-Type", "value": "\(ct("encrypted", "application/pgp-encrypted"))"}],
         "parts": [
           {"mimeType": "application/pgp-encrypted", "headers": [{"name": "Content-Type", "value": "application/pgp-encrypted"}],
            "body": {"data": "VmVyc2lvbjogMQ"}},
           {"mimeType": "application/octet-stream", "filename": "encrypted.asc",
            "headers": [{"name": "Content-Type", "value": "application/octet-stream"}],
            "body": {"attachmentId": "att-1", "size": 100}}
         ]}
        """
    }

    private var signedOnly: String {
        """
        {"mimeType": "multipart/signed",
         "headers": [{"name": "Content-Type", "value": "\(ct("signed", "application/pgp-signature"))"}],
         "parts": [
           {"mimeType": "text/plain", "headers": [{"name": "Content-Type", "value": "text/plain"}],
            "body": {"data": "SGVsbG8"}},
           {"mimeType": "application/pgp-signature", "filename": "signature.asc",
            "headers": [{"name": "Content-Type", "value": "application/pgp-signature"}],
            "body": {"attachmentId": "att-2", "size": 100}}
         ]}
        """
    }

    private var plain: String {
        #"{"mimeType": "text/plain", "headers": [{"name": "Content-Type", "value": "text/plain"}], "body": {"data": "SGVsbG8"}}"#
    }

    func testEncryptedStructureGivesThePadlockAndTheReplacedSnippet() throws {
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "Version: 1", payload: encrypted), accountId: "a@example.com", pgp: true)
        XCTAssertTrue(message.isEncrypted)
        XCTAssertEqual(message.snippet, "Encrypted message")
    }

    func testInlineArmourGivesThePadlockAndNoCiphertextSnippet() throws {
        let armour = "-----BEGIN PGP MESSAGE-----\n\nhQEMA\n-----END PGP MESSAGE-----\n"
        let data = Data(armour.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let payload = #"{"mimeType": "text/plain", "body": {"data": "\#(data)"}}"#
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "-----BEGIN PGP MESSAGE----- hQEMA", payload: payload),
            accountId: "a@example.com", pgp: true)
        XCTAssertTrue(message.isEncrypted)
        XCTAssertEqual(message.snippet, "Encrypted message")
    }

    func testSignedOnlyAndPlainGiveNoMarkAndKeepTheirSnippet() throws {
        for payload in [signedOnly, plain] {
            let (message, _) = MessageParser.parse(
                try gmail(snippet: "Hello there", payload: payload), accountId: "a@example.com", pgp: true)
            XCTAssertFalse(message.isEncrypted)
            XCTAssertEqual(message.snippet, "Hello there")
        }
    }

    func testSwitchOffChangesNothing() throws {
        let (message, _) = MessageParser.parse(
            try gmail(snippet: "Version: 1", payload: encrypted), accountId: "a@example.com", pgp: false)
        XCTAssertFalse(message.isEncrypted)
        XCTAssertEqual(message.snippet, "Version: 1")
    }

    func testLooksEncryptedIsStructureOnly() {
        XCTAssertTrue(PGPDisplay.looksEncrypted([PGPLocatedFinding(.mimeEncrypted, path: [])]))
        XCTAssertTrue(PGPDisplay.looksEncrypted([PGPLocatedFinding(.inlineEncrypted, path: [0])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.mimeSigned, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.inlineSigned, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([PGPLocatedFinding(.malformedMIME, path: [])]))
        XCTAssertFalse(PGPDisplay.looksEncrypted([]))
    }

    func testThreadFollowsItsNewestMessage() throws {
        func message(_ id: String, daysAgo: Double, encrypted: Bool) -> Message {
            Message(id: "a@example.com:\(id)", accountId: "a@example.com", gmailId: id,
                    threadId: "a@example.com:t1", fromHeader: "b@example.com", toHeader: "a@example.com",
                    ccHeader: "", bccHeader: "", subject: "S",
                    date: Date(timeIntervalSinceNow: -daysAgo * 86_400),
                    snippet: encrypted ? "Encrypted message" : "Hi", bodyText: "", bodyHTML: nil,
                    messageIdHeader: "", referencesHeader: "", labelIds: "INBOX",
                    isUnread: false, hasAttachment: false, isEncrypted: encrypted)
        }
        func derive(_ messages: [Message]) throws -> MailThread {
            try XCTUnwrap(SyncEngine.deriveThread(threadKey: "a@example.com:t1", gmailThreadId: "t1",
                                                  accountId: "a@example.com", messages: messages, existing: nil))
        }
        let thread = try derive([message("m2", daysAgo: 0, encrypted: true), message("m1", daysAgo: 1, encrypted: false)])
        XCTAssertTrue(thread.isEncrypted)
        XCTAssertEqual(thread.snippet, "Encrypted message")
        XCTAssertFalse(try derive([message("m2", daysAgo: 0, encrypted: false)]).isEncrypted)
    }

    func testExpiredKeyNoteAndNoNoteElsewhere() {
        XCTAssertEqual(PGPDisplay.note(for: .expired),
                       "The key may have been valid when the message was signed; DreaMail can’t tell.")
        for status in [PGPSignatureLine.Status.valid, .invalid, .unknownKey, .revoked, .unsupported] {
            XCTAssertNil(PGPDisplay.note(for: status))
        }
    }
}
