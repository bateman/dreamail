import XCTest
import GRDB
import Security

/// "Create event" from a message (PR 6 of the Calendar side panel plan,
/// §11): the prefill from fixture messages (title, description, guests),
/// Bcc never a guest, an encrypted message's empty description, the body
/// the panel's create would send, and the menu item only behind the switch
/// with a grant that writes events. Hostless: nothing reaches Google.
@MainActor
final class CalendarMessageEventTests: XCTestCase {
    private let account = "you@example.com"
    private let now = ISO8601DateFormatter().date(from: "2026-12-03T10:20:00Z")!

    private func message(subject: String = "Re: Fwd: Planning review",
                         from: String = "Ann Example <ann@example.com>",
                         to: String = "you@example.com, \"Lee, Bo\" <bo@example.com>",
                         cc: String = "carol@example.com, ANN@example.com",
                         bcc: String = "hidden@example.com",
                         body: String = "Let's meet on Friday.\r\nAgenda attached.",
                         pgpMIME: Bool? = nil) -> Message {
        var m = Message(id: "\(account):m1", accountId: account, gmailId: "m1",
                        threadId: "\(account):t1", fromHeader: from, toHeader: to, ccHeader: cc,
                        bccHeader: bcc, subject: subject, date: now, snippet: "", bodyText: body,
                        bodyHTML: nil, messageIdHeader: "<m1@example.com>", referencesHeader: "",
                        labelIds: "INBOX", isUnread: false, hasAttachment: false)
        m.isPGPMIME = pgpMIME
        return m
    }

    private func request(_ m: Message, own: Set<String> = ["you@example.com", "alias@example.com"],
                         readingEncrypted: Bool = false) -> CalendarMessageEventRequest {
        CalendarMessageEvent.request(
            subject: m.subject, bodyText: m.bodyText, from: m.fromHeader, to: m.toHeader, cc: m.ccHeader,
            accountId: m.accountId, ownAddresses: own, pgpMIME: m.isPGPMIME == true,
            readingEncrypted: readingEncrypted, now: now)
    }

    // MARK: Prefill

    func testPrefillFromAMessage() {
        let r = request(message(from: "You <YOU@example.com>"))
        XCTAssertEqual(r.accountId, account)
        XCTAssertEqual(r.title, "Planning review", "Re: and Fwd: dropped, as Gmail")
        XCTAssertEqual(r.details, "Let's meet on Friday.\nAgenda attached.")
        XCTAssertEqual(r.guests, ["bo@example.com", "carol@example.com", "ann@example.com"],
                       "To, Cc in order, each once, the user's own address left out")
        XCTAssertFalse(r.encrypted)
        XCTAssertEqual(r.at, now)
    }

    func testNoGuestsWhenTheMessageIsFromSomeoneElse() {
        // DEC-169: unlike Gmail, a received message gives no guests.
        XCTAssertEqual(request(message()).guests, [])
    }

    func testAnAliasAsSenderCountsAsMe() {
        let m = message(from: "Alias@Example.com", to: "ann@example.com", cc: "")
        XCTAssertEqual(request(m).guests, ["ann@example.com"])
        XCTAssertEqual(request(m, own: []).guests, [], "not an own address: no guests")
    }

    func testBccIsNeverAGuest() {
        // The user's own sent message: Bcc filled, From is the user.
        let sent = message(from: "you@example.com", to: "ann@example.com", cc: "",
                           bcc: "secret@example.com, other@example.com")
        let r = request(sent)
        XCTAssertEqual(r.guests, ["ann@example.com"])
        XCTAssertFalse(r.guests.contains("secret@example.com"))
        XCTAssertFalse(r.guests.contains("other@example.com"))
        // Nor in the body the panel would send.
        let body = CalendarEventBody.insert(draft(from: r), displayZone: TimeZone(identifier: "UTC")!,
                                            requestId: "r")
        let sentGuests = (body["attendees"] as? [[String: Any]])?.compactMap { $0["email"] as? String }
        XCTAssertEqual(sentGuests, ["ann@example.com"])
    }

    func testOwnAddressesAndAliasesInAnyCaseAreLeftOut() {
        let m = message(from: "Me <YOU@example.com>", to: "Alias@Example.com, dan@example.com", cc: "")
        XCTAssertEqual(request(m).guests, ["dan@example.com"])
        // The account's own address even when the alias list misses it.
        XCTAssertEqual(request(m, own: ["alias@example.com"]).guests, ["dan@example.com"])
    }

    func testGroupsAndNonAddressesAreNotGuests() {
        let m = message(from: "you@example.com", to: "undisclosed-recipients:;, ann@example.com", cc: "not an address")
        XCTAssertEqual(request(m).guests, ["ann@example.com"])
    }

    func testTitleIsOneSafeLineWithinTheBound() {
        XCTAssertEqual(CalendarMessageEvent.title("RE: FW: re:Budget"), "Budget")
        XCTAssertEqual(CalendarMessageEvent.title("Review: the plan"), "Review: the plan",
                       "only reply and forward prefixes")
        XCTAssertEqual(CalendarMessageEvent.title("Call\u{202E}gnp.exe\nnow"), "Callgnp.exe now",
                       "no bidi override, no line break")
        XCTAssertEqual(CalendarMessageEvent.title("Pay\u{200B}ment\u{FEFF} due\u{E0041}"), "Payment due",
                       "no invisible characters")
        let long = CalendarMessageEvent.title(String(repeating: "x", count: 2_000))
        XCTAssertLessThanOrEqual(long.count, CalendarEventBody.maxTitle)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testDescriptionIsCleanedCappedAndEscapedOnSend() {
        let body = "A\u{200B}B\u{0007} <b>bold</b> & \u{202E}x\u{2028}next"
        let r = request(message(body: body))
        XCTAssertEqual(r.details, "AB <b>bold</b> & x\nnext",
                       "invisible, control and bidi characters dropped; line separators become LF")
        let sent = CalendarEventBody.insert(draft(from: r), displayZone: TimeZone(identifier: "UTC")!,
                                            requestId: "r")
        XCTAssertEqual(sent["description"] as? String, "AB &lt;b&gt;bold&lt;/b&gt; &amp; x\nnext",
                       "escaped for HTML, as importBody")
        let longRequest = request(message(body: String(repeating: "y", count: 20_000)))
        XCTAssertLessThanOrEqual(longRequest.details.count, CalendarEventBody.maxDescription)
        XCTAssertNil(CalendarEventBody.problem(draft(from: longRequest)), "a capped description can be saved")
    }

    // MARK: Encrypted messages

    func testAnEncryptedMessageGivesNoDescription() {
        let armored = "-----BEGIN PGP MESSAGE-----\n\nhQEMA...\n-----END PGP MESSAGE-----"
        let me = "You <you@example.com>"
        for (m, verdict) in [(message(from: me, body: armored), false),
                             (message(from: me, body: "Hello\n" + armored), false),
                             (message(from: me, body: "", pgpMIME: true), false),
                             (message(from: me, body: "Decrypted on screen only", pgpMIME: true), true)] {
            let r = request(m, readingEncrypted: verdict)
            XCTAssertTrue(r.encrypted)
            XCTAssertEqual(r.details, "")
            XCTAssertEqual(r.title, "Planning review", "the subject is not encrypted")
            XCTAssertEqual(r.guests, ["bo@example.com", "carol@example.com", "ann@example.com"],
                           "sent by me: To and Cc stay guests")
            XCTAssertNil(CalendarEventBody.insert(draft(from: r), displayZone: TimeZone(identifier: "UTC")!,
                                                  requestId: "r")["description"])
        }
        let signed = request(message(body: "Signed text", pgpMIME: true))
        XCTAssertFalse(signed.encrypted, "a signed message is not encrypted")
        XCTAssertEqual(signed.details, "Signed text")
    }

    func testTheOpenPGPVerdictsThatCountAsEncrypted() {
        XCTAssertTrue(PGPIndicator.Reason.encrypted.isEncryption)
        XCTAssertTrue(PGPIndicator.Reason.encryptedAndSigned(address: "ann@example.com").isEncryption)
        XCTAssertTrue(PGPIndicator.Reason.partlyEncrypted.isEncryption)
        XCTAssertTrue(PGPIndicator.Reason.passphraseRequired.isEncryption)
        XCTAssertTrue(PGPIndicator.Reason.decryptionFailed.isEncryption)
        XCTAssertFalse(PGPIndicator.Reason.signed(address: "ann@example.com").isEncryption)
        XCTAssertFalse(PGPIndicator.Reason.none.isEncryption)
    }

    // MARK: Default time

    func testStartIsTheNextFullHour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(CalendarMessageEvent.start(now: now, calendar: calendar),
                       ISO8601DateFormatter().date(from: "2026-12-03T11:00:00Z"))
    }

    // MARK: The menu item

    func testMenuItemOnlyWhenOffered() {
        var context = MessageActions.Context(canReplyAll: true, fromSelf: false, senderBlocked: false,
                                             threadInSpam: false, isTrashed: false)
        XCTAssertFalse(MessageActions.menuItems(context).contains(.createEvent))
        context.canCreateEvent = true
        XCTAssertEqual(MessageActions.menuSections(context).last,
                       [.filterLikeThis, .createEvent, .print, .downloadMessage, .showOriginal])
        XCTAssertEqual(MessageActions.title(.createEvent, senderName: "Ann"), "Create event")
    }

    func testOfferedOnlyWithAGrantThatWritesEventsAndTheSwitchOn() async throws {
        let full = try integration(scopes: CalendarScope.recommended)
        XCTAssertFalse(full.canCreateEvent(accountId: account), "not read yet")
        await full.loadIfNeeded(accountId: account)
        XCTAssertTrue(full.canCreateEvent(accountId: account))
        XCTAssertFalse(full.canCreateEvent(accountId: "other@example.com"), "not connected")

        let readOnly = try integration(scopes: [CalendarScope.readOnly])
        await readOnly.loadIfNeeded(accountId: account)
        XCTAssertFalse(readOnly.canCreateEvent(accountId: account), "no write access")

        let off = try integration(scopes: CalendarScope.recommended, enabled: false)
        await off.loadIfNeeded(accountId: account)
        XCTAssertFalse(off.canCreateEvent(accountId: account), "switch off")
    }

    // MARK: Helpers

    /// The draft the panel opens with this prefill.
    private func draft(from r: CalendarMessageEventRequest) -> CalendarEventDraft {
        var d = CalendarEventDraft(accountId: r.accountId, calendarId: r.accountId, start: now,
                                   end: now.addingTimeInterval(3_600), timeZone: "UTC")
        d.title = r.title
        d.details = r.details
        d.guests = r.guests
        return d
    }

    private func integration(scopes: [String], enabled: Bool = true) throws -> CalendarIntegration {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let account = self.account
        try db.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            try CalendarStore.saveGrant(db, accountId: account, scopes: scopes.joined(separator: " "),
                                        at: Date())
        }
        let net = CalendarStubTransport()
        let deps = CalendarIntegration.Dependencies(
            enabled: enabled, database: { db }, steps: CalendarStubSteps().steps,
            transport: net.transport, readRefreshToken: CalendarStubKeychain().reader,
            refresh: { _ in ("access-not-real", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
        return CalendarIntegration(dependencies: deps)
    }
}
