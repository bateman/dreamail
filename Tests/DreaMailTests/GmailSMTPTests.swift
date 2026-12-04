import XCTest
import Network

/// A scripted SMTP server: answers each complete command line (and the DATA
/// payload, up to its terminator) with the reply `respond` gives, and hands
/// replies back in chunks of `chunkSize` bytes.
private final class FakeSMTPServer: SMTPTransport {
    var respond: (String) -> String?
    var chunkSize: Int
    private(set) var commands: [String] = []
    private(set) var dataPayload = Data()
    private(set) var closed = false
    private var inbound = Data()
    private var outbound = Data()
    private var inData = false

    init(greeting: String = "220 smtp.gmail.com ESMTP ready\r\n", chunkSize: Int = 4096,
         respond: @escaping (String) -> String?) {
        self.respond = respond
        self.chunkSize = chunkSize
        outbound = Data(greeting.utf8)
    }

    func send(_ data: Data, timeout: Duration) async throws {
        inbound.append(data)
        while true {
            if inData {
                guard let end = inbound.range(of: Data("\r\n.\r\n".utf8)) else { return }
                dataPayload = inbound.subdata(in: inbound.startIndex..<end.upperBound)
                inbound.removeSubrange(inbound.startIndex..<end.upperBound)
                inData = false
                reply(to: "<DATA>")
            } else {
                guard let end = inbound.range(of: Data("\r\n".utf8)) else { return }
                let line = String(decoding: inbound.subdata(in: inbound.startIndex..<end.lowerBound),
                                  as: UTF8.self)
                inbound.removeSubrange(inbound.startIndex..<end.upperBound)
                commands.append(line)
                reply(to: line)
                if line == "DATA", outbound.starts(with: Data("354".utf8)) { inData = true }
            }
        }
    }

    private func reply(to line: String) {
        if let text = respond(line) { outbound.append(Data(text.utf8)) }
    }

    func receive(maxLength: Int, timeout: Duration) async throws -> Data {
        guard !outbound.isEmpty else { throw URLError(.timedOut) }
        let n = min(chunkSize, maxLength, outbound.count)
        let chunk = outbound.prefix(n)
        outbound.removeFirst(n)
        return Data(chunk)
    }

    func close() { closed = true }
}

private let ehloReply = [
    "250-smtp.gmail.com at your service", "250-SIZE 35882577", "250-8BITMIME",
    "250-AUTH LOGIN PLAIN XOAUTH2 PLAIN-CLIENTTOKEN OAUTHBEARER XOAUTH",
    "250-ENHANCEDSTATUSCODES", "250 SMTPUTF8",
].map { $0 + "\r\n" }.joined()

/// Gmail's usual answers.
private func gmail(_ line: String) -> String? {
    switch line {
    case let l where l.hasPrefix("EHLO"):
        return ehloReply
    case let l where l.hasPrefix("AUTH XOAUTH2"): return "235 2.7.0 Accepted\r\n"
    case let l where l.hasPrefix("MAIL FROM"): return "250 2.1.0 OK\r\n"
    case let l where l.hasPrefix("RCPT TO"): return "250 2.1.5 OK\r\n"
    case "DATA": return "354 Go ahead\r\n"
    case "<DATA>": return "250 2.0.0 OK 1700000000 x\r\n"
    case "QUIT": return "221 2.0.0 closing connection\r\n"
    default: return "502 5.5.1 Unrecognized command\r\n"
    }
}

private let signedRawLines: [String] = [
    "From: Alice <alice@example.com>",
    "To: Bob <bob@example.org>, \"Carol, C.\" <carol@example.net>",
    "Cc: dave@example.com, BOB@example.org",
    "Subject: Hello",
    "Message-ID: <id-1@example.com>",
    "MIME-Version: 1.0",
    "Content-Type: multipart/signed; boundary=\"b\"; micalg=pgp-sha256; protocol=\"application/pgp-signature\"",
    "",
    "--b",
    "Content-Type: text/plain",
    "",
    ".leading dot",
    "..two",
    "--b--",
]
private let signedRaw = Data(signedRawLines.joined(separator: "\r\n").utf8)

final class GmailSMTPTests: XCTestCase {
    // MARK: Conversation

    func testSendsTheWholeConversationInOrder() async throws {
        let server = FakeSMTPServer(respond: gmail)
        try await GmailSMTP.send(raw: signedRaw, user: "alice@example.com", accessToken: "tok",
                                 over: server)
        XCTAssertEqual(server.commands, [
            "EHLO [127.0.0.1]",
            "AUTH XOAUTH2 " + GmailSMTP.xoauth2(user: "alice@example.com", accessToken: "tok"),
            "MAIL FROM:<alice@example.com>",
            "RCPT TO:<bob@example.org>",
            "RCPT TO:<carol@example.net>",
            "RCPT TO:<dave@example.com>",
            "DATA",
            "QUIT",
        ])
        XCTAssertEqual(server.dataPayload, GmailSMTP.dataPayload(signedRaw))
        XCTAssertTrue(server.closed)
    }

    func testRepliesSplitAcrossReadsStillParse() async throws {
        let server = FakeSMTPServer(chunkSize: 3, respond: gmail)
        try await GmailSMTP.send(raw: signedRaw, user: "alice@example.com", accessToken: "tok",
                                 over: server)
        XCTAssertEqual(server.commands.last, "QUIT")
    }

    func testFailedQuitAfterAcceptedDataIsStillASend() async throws {
        let server = FakeSMTPServer { $0 == "QUIT" ? nil : gmail($0) }
        try await GmailSMTP.send(raw: signedRaw, user: "alice@example.com", accessToken: "tok",
                                 over: server)
    }

    func testEightBitMessageAsksForEightBitMIME() async throws {
        let raw = Data("From: a@example.com\r\nTo: b@example.com\r\nSubject: Caffè\r\n\r\nbody".utf8)
        let server = FakeSMTPServer(respond: gmail)
        try await GmailSMTP.send(raw: raw, user: "a@example.com", accessToken: "t", over: server)
        XCTAssertTrue(server.commands.contains("MAIL FROM:<a@example.com> BODY=8BITMIME"))
    }

    // MARK: Errors

    func testRefusedTokenIsAnAuthenticationFailure() async {
        let server = FakeSMTPServer { line in
            if line.hasPrefix("AUTH") { return "334 eyJzdGF0dXMiOiI0MDEifQ==\r\n" }
            if line.isEmpty { return "535-5.7.8 Username and Password not accepted.\r\n535 5.7.8 More\r\n" }
            return gmail(line)
        }
        await assertThrows(SMTPError.authenticationFailed, server)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("MAIL") })
        XCTAssertTrue(server.closed)
    }

    func testOtherAuthRefusalIsNotAPermissionFailure() async {
        let server = FakeSMTPServer { line in
            line.hasPrefix("AUTH") ? "534 5.7.9 Please log in with your web browser\r\n" : gmail(line)
        }
        await assertThrows(SMTPError.rejected(534, "5.7.9 Please log in with your web browser"), server)
    }

    func testTemporaryRecipientRefusalIsTemporary() async {
        let server = FakeSMTPServer { line in
            line == "RCPT TO:<carol@example.net>" ? "450 4.2.1 Try later\r\n" : gmail(line)
        }
        await assertThrows(SMTPError.temporary(450, "4.2.1 Try later"), server)
        XCTAssertFalse(server.commands.contains("DATA"))
    }

    func testPermanentDataRefusalIsRejected() async {
        let server = FakeSMTPServer { line in
            line == "<DATA>" ? "552 5.3.4 Message too big\r\n" : gmail(line)
        }
        await assertThrows(SMTPError.rejected(552, "5.3.4 Message too big"), server)
    }

    func testLostReplyAfterTheMessageIsAnUnknownOutcome() async {
        // The server took the message and the connection dropped: never
        // reported as a failure that compose or a retry would resend.
        let silent = FakeSMTPServer { $0 == "<DATA>" ? nil : gmail($0) }
        await assertThrows(SMTPError.outcomeUnknown, silent)
        let garbled = FakeSMTPServer { $0 == "<DATA>" ? "OK!\r\n" : gmail($0) }
        await assertThrows(SMTPError.outcomeUnknown, garbled)
        XCTAssertEqual(RemoteFailureKind.classify(SMTPError.outcomeUnknown), .retryable)
    }

    func testGreetingOtherThan220IsAnError() async {
        let server = FakeSMTPServer(greeting: "421 4.7.0 Try again later\r\n", respond: gmail)
        await assertThrows(SMTPError.temporary(421, "4.7.0 Try again later"), server)
        XCTAssertTrue(server.commands.isEmpty)
    }

    func testServerWithoutXOAUTH2IsRefusedBeforeAuth() async {
        let server = FakeSMTPServer { line in
            line.hasPrefix("EHLO") ? "250-smtp\r\n250 AUTH PLAIN\r\n" : gmail(line)
        }
        await assertThrows(SMTPError.unsupportedServer, server)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("AUTH") })
    }

    func testGarbledReplyIsAProtocolError() async {
        let server = FakeSMTPServer { line in line.hasPrefix("EHLO") ? "hello there\r\n" : gmail(line) }
        await assertThrows(SMTPError.protocolError, server)
    }

    func testMixedCodesInOneReplyAreAProtocolError() async {
        let server = FakeSMTPServer { line in line.hasPrefix("EHLO") ? "250-a\r\n251 b\r\n" : gmail(line) }
        await assertThrows(SMTPError.protocolError, server)
    }

    func testOversizedReplyLineIsAProtocolError() async {
        let long = "250 " + String(repeating: "x", count: GmailSMTP.maxReplyLineBytes + 10) + "\r\n"
        let server = FakeSMTPServer { line in line.hasPrefix("EHLO") ? long : gmail(line) }
        await assertThrows(SMTPError.protocolError, server)
    }

    func testEndlessMultilineReplyIsAProtocolError() async {
        let endless = String(repeating: "250-x\r\n", count: GmailSMTP.maxReplyLines + 1)
        let server = FakeSMTPServer { line in line.hasPrefix("EHLO") ? endless : gmail(line) }
        await assertThrows(SMTPError.protocolError, server)
    }

    func testSilentServerTimesOut() async {
        let server = FakeSMTPServer { line in line.hasPrefix("EHLO") ? nil : gmail(line) }
        do {
            try await GmailSMTP.send(raw: signedRaw, user: "alice@example.com", accessToken: "t",
                                     over: server)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    private func assertThrows(_ expected: SMTPError, _ server: FakeSMTPServer,
                              raw: Data = signedRaw,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await GmailSMTP.send(raw: raw, user: "alice@example.com", accessToken: "t", over: server)
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SMTPError, expected, file: file, line: line)
        }
    }

    // MARK: Envelope

    func testEnvelopeComesFromTheMessageHeaders() throws {
        let envelope = try GmailSMTP.envelope(of: signedRaw)
        XCTAssertEqual(envelope.from, "alice@example.com")
        XCTAssertEqual(envelope.recipients, ["bob@example.org", "carol@example.net", "dave@example.com"])
    }

    func testBccHeaderIsRefusedBeforeAnyCommand() async {
        let raw = Data("From: a@example.com\r\nTo: b@example.com\r\nBcc: c@example.com\r\n\r\nx".utf8)
        XCTAssertThrowsError(try GmailSMTP.envelope(of: raw)) {
            XCTAssertEqual($0 as? SMTPError, .bccHeader)
        }
        let server = FakeSMTPServer(respond: gmail)
        await assertThrows(.bccHeader, server, raw: raw)
        XCTAssertTrue(server.commands.isEmpty)
        XCTAssertTrue(server.closed)
    }

    /// A quoted name with an escaped quote and a comma is one mailbox, as
    /// the header shows it: a quote-toggling split made it three RCPT TOs,
    /// one of them a recipient no header named.
    func testEscapedQuoteInANameAddsNoHiddenRecipient() throws {
        let to = #"To: "<a@example.com>\", hidden@example.net, \"y" <good@example.com>"#
        let raw = Data("From: a@example.com\r\n\(to)\r\n\r\nx".utf8)
        XCTAssertEqual(try GmailSMTP.envelope(of: raw).recipients, ["good@example.com"])
    }

    func testNoRecipientsAndBadAddressesAreRefused() {
        let none = Data("From: a@example.com\r\nTo: \r\n\r\nx".utf8)
        XCTAssertThrowsError(try GmailSMTP.envelope(of: none)) {
            XCTAssertEqual($0 as? SMTPError, .noRecipients)
        }
        let group = Data("From: a@example.com\r\nTo: friends: b@example.com;\r\n\r\nx".utf8)
        XCTAssertThrowsError(try GmailSMTP.envelope(of: group)) {
            XCTAssertEqual($0 as? SMTPError, .badAddress)
        }
        XCTAssertFalse(GmailSMTP.isPlainAddress("a b@example.com"))
        XCTAssertFalse(GmailSMTP.isPlainAddress("a@b@example.com"))
        XCTAssertFalse(GmailSMTP.isPlainAddress("a@example.com>\r\nRCPT TO:<x@y.z"))
        XCTAssertFalse(GmailSMTP.isPlainAddress("é@example.com"))
        XCTAssertTrue(GmailSMTP.isPlainAddress("a.b+c@example.com"))
    }

    // MARK: DATA payload

    func testDotStuffingAndTerminator() {
        let payload = GmailSMTP.dataPayload(Data(".a\r\nb\r\n..c\r\n.\r\nd".utf8))
        XCTAssertEqual(String(decoding: payload, as: UTF8.self),
                       "..a\r\nb\r\n...c\r\n..\r\nd\r\n.\r\n")
    }

    func testLineEndingsBecomeCRLF() {
        let payload = GmailSMTP.dataPayload(Data("a\nb\rc\r\n\r\n.d\n".utf8))
        XCTAssertEqual(String(decoding: payload, as: UTF8.self),
                       "a\r\nb\r\nc\r\n\r\n..d\r\n.\r\n")
    }

    func testCRLFMessageIsUnchangedButForStuffingAndTerminator() {
        let raw = Data("H: v\r\n\r\nbody\r\n".utf8)
        XCTAssertEqual(GmailSMTP.dataPayload(raw), raw + Data(".\r\n".utf8))
    }

    // MARK: XOAUTH2 and replies

    func testXOAUTH2InitialResponse() {
        let encoded = GmailSMTP.xoauth2(user: "a@example.com", accessToken: "ya29.t")
        XCTAssertEqual(Data(base64Encoded: encoded),
                       Data("user=a@example.com\u{01}auth=Bearer ya29.t\u{01}\u{01}".utf8))
    }

    func testReplyLineParsing() {
        XCTAssertEqual(SMTPSession.parse("250 OK")?.code, 250)
        XCTAssertEqual(SMTPSession.parse("250 OK")?.last, true)
        XCTAssertEqual(SMTPSession.parse("250-SIZE 1")?.last, false)
        XCTAssertEqual(SMTPSession.parse("250-SIZE 1")?.text, "SIZE 1")
        XCTAssertEqual(SMTPSession.parse("354")?.last, true)
        XCTAssertNil(SMTPSession.parse("25 OK"))
        XCTAssertNil(SMTPSession.parse("250_OK"))
        XCTAssertNil(SMTPSession.parse("650 OK"))
    }

    // MARK: Error mapping

    func testSMTPFailuresMapToTheSendPolicies() {
        XCTAssertEqual(RemoteFailureKind.classify(SMTPError.temporary(451, "")), .retryable)
        XCTAssertEqual(RemoteFailureKind.classify(SMTPError.protocolError), .retryable)
        XCTAssertEqual(RemoteFailureKind.classify(SMTPError.rejected(550, "")), .permanent)
        XCTAssertEqual(RemoteFailureKind.classify(SMTPError.bccHeader), .permanent)
        XCTAssertEqual(RemoteFailureKind.classify(NWSMTPTransport.map(.posix(.ENETDOWN))), .offline)
        XCTAssertEqual(RemoteFailureKind.classify(NWSMTPTransport.map(.dns(0))), .offline)
        XCTAssertEqual(RemoteFailureKind.classify(NWSMTPTransport.map(.posix(.ETIMEDOUT))), .offline)
        XCTAssertTrue(SMTPError.temporary(421, "").isTemporary)
        XCTAssertFalse(SMTPError.rejected(550, "").isTemporary)
    }

    func testSentCheckRightAfterAnSMTPAttemptIsNotTrusted() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(ScheduledSendPolicy.waitsForSentCopy(lastSMTPAttempt: now.addingTimeInterval(-5), now: now))
        XCTAssertFalse(ScheduledSendPolicy.waitsForSentCopy(lastSMTPAttempt: now.addingTimeInterval(-61), now: now))
        XCTAssertFalse(ScheduledSendPolicy.waitsForSentCopy(lastSMTPAttempt: nil, now: now))
    }

    func testMissingPermissionHoldsAScheduledRowWithoutBlockingTheAccount() {
        for error: Error in [SMTPError.authenticationFailed, SMTPSendPermissionError.notGranted] {
            XCTAssertEqual(ScheduledSendPolicy.action(afterSendFailure: error, composeIsOpen: false,
                                                      failingSince: nil),
                           .hold(.sendPermission))
        }
        XCTAssertFalse(ScheduledSendPolicy.Hold.sendPermission.blocksAccount)
        XCTAssertEqual(ScheduledSendPolicy.action(afterSendFailure: SMTPError.temporary(451, ""),
                                                  composeIsOpen: false, failingSince: nil),
                       .hold(.retry))
    }
}

final class SMTPSendAuthorizationTests: XCTestCase {
    private func steps(email: String = "a@example.com", scopes: String?,
                       saved: @escaping @Sendable (String) -> Void = { _ in }) -> SMTPSendAuthorization.Steps {
        .init(authorize: { requested, hint in
                  XCTAssertEqual(requested, [SMTPSendAuthorization.scope, CalendarScope.identity])
                  XCTAssertEqual(hint, "a@example.com")
                  return .init(refreshToken: "r", accessToken: "a", grantedScopes: scopes)
              },
              signedInEmail: { _ in email },
              saveRefreshToken: { token, _ in saved(token) })
    }

    func testGrantIsKeptOnlyForTheAccountAndWithTheScope() async throws {
        try await SMTPSendAuthorization.request(
            accountId: "a@example.com",
            steps: steps(scopes: "https://mail.google.com/ https://www.googleapis.com/auth/userinfo.email"))
        do {
            try await SMTPSendAuthorization.request(accountId: "a@example.com",
                                                       steps: steps(email: "b@example.com", scopes: "https://mail.google.com/"))
            XCTFail("another account")
        } catch {
            XCTAssertEqual(error as? SMTPSendPermissionError, .wrongAccount)
        }
        do {
            try await SMTPSendAuthorization.request(
                accountId: "a@example.com",
                steps: steps(scopes: "https://www.googleapis.com/auth/userinfo.email",
                             saved: { _ in XCTFail("saved without the scope") }))
            XCTFail("scope unticked")
        } catch {
            XCTAssertEqual(error as? SMTPSendPermissionError, .notGranted)
        }
    }

    func testAccessTokenRefreshesEachTimeAndForgetsARevokedGrant() async throws {
        let key = SMTPSendAuthorization.keychainKey(accountId: "a@example.com")
        let token = try await SMTPSendAuthorization.accessToken(
            accountId: "a@example.com", read: { _ in .value("r") }, refresh: { _ in "fresh" },
            forget: { _ in XCTFail("nothing to forget") })
        XCTAssertEqual(token, "fresh")

        var forgotten: String?
        do {
            _ = try await SMTPSendAuthorization.accessToken(
                accountId: "a@example.com", read: { _ in .value("r") },
                refresh: { _ in throw OAuthError.invalidGrant }, forget: { forgotten = $0 })
            XCTFail("revoked")
        } catch {
            XCTAssertEqual(error as? SMTPSendPermissionError, .notGranted)
        }
        XCTAssertEqual(forgotten, key)

        do {
            _ = try await SMTPSendAuthorization.accessToken(
                accountId: "a@example.com", read: { _ in .notFound }, refresh: { _ in "x" })
            XCTFail("none saved")
        } catch {
            XCTAssertEqual(error as? SMTPSendPermissionError, .notGranted)
        }
    }

    func testUnconfirmedAccountIsNotReportedAsCalendarOrRefusal() async {
        let steps = SMTPSendAuthorization.Steps(
            authorize: { _, _ in .init(refreshToken: "r", accessToken: "a", grantedScopes: SMTPSendAuthorization.scope) },
            signedInEmail: { _ in throw CalendarError.http(503, reason: nil) },
            saveRefreshToken: { _, _ in XCTFail("saved unchecked") })
        do {
            try await SMTPSendAuthorization.request(accountId: "a@example.com", steps: steps)
            XCTFail("unchecked")
        } catch {
            XCTAssertEqual(error as? SMTPSendPermissionError, .accountUnchecked(.http(503, reason: nil)))
            XCTAssertFalse(error.localizedDescription.contains("Calendar"))
        }
    }

    func testRefusalNeverSuggestsSendingInClearWithEncrypt() {
        let error = SMTPSendPermissionError.notGranted
        XCTAssertFalse(SMTPSendAuthorization.refusedMessage(error, encrypting: true).contains("turn off"))
        XCTAssertFalse(error.localizedDescription.lowercased().contains("turn off"))
        XCTAssertTrue(SMTPSendAuthorization.refusedMessage(error, encrypting: false).contains("turn off Sign"))
    }

    func testPermissionIsReadFromItsOwnKeychainItem() {
        XCTAssertFalse(SMTPSendAuthorization.isGranted(accountId: "a@example.com") { _ in .notFound })
        XCTAssertTrue(SMTPSendAuthorization.isGranted(accountId: "a@example.com") { key in
            key == "smtpRefreshToken.a@example.com" ? .value("r") : .notFound
        })
        XCTAssertTrue(SMTPSendAuthorization.isGranted(accountId: "a@example.com") { _ in .unavailable(-25308) })
    }
}
