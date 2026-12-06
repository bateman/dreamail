import XCTest

/// Invitations replaced by a later message of the same conversation
/// (DEC-156). Cases after Postie's `CalendarInvitationTests.swift`
/// (bb09ec2), lines 257 and 282; the second is reversed here on purpose:
/// a newer invitation that cannot be read leaves the older card answerable.
final class CalendarSupersessionTests: XCTestCase {
    private typealias Key = CalendarSupersession.Key

    private func invites(_ ics: String) -> [CalendarInvite] {
        CalendarInvite.parseAll(ICSCorpus.crlf(ics))
    }

    private func entry(_ id: String, _ ics: String, hour: Double) -> CalendarSupersession.Entry {
        .init(messageId: id, date: Date(timeIntervalSince1970: hour * 3600), invites: invites(ics))
    }

    private func key(_ id: String, _ ics: String, event: Int = 0) -> Key {
        Key(messageId: id, invite: invites(ics)[event])
    }

    private static let seriesCancelled = ICSCorpus.cancelWhole
        .replacingOccurrences(of: "UID:0a1b2c3d4e5f@google.com", with: "UID:series@example.com")

    func testAnUpdateSupersedesTheInvitationItReplaces() {
        let result = CalendarSupersession.superseded([
            entry("m1", ICSCorpus.google, hour: 1),
            entry("m2", ICSCorpus.googleUpdated, hour: 2),
        ])
        XCTAssertEqual(result, [key("m1", ICSCorpus.google): .updated])
    }

    func testAnOlderSequenceArrivingLaterSupersedesNothing() {
        let result = CalendarSupersession.superseded([
            entry("m1", ICSCorpus.googleUpdated, hour: 1),
            entry("m2", ICSCorpus.google, hour: 2),
        ])
        XCTAssertEqual(result, [key("m2", ICSCorpus.google): .updated],
                       "the copy with the lower SEQUENCE is the stale one, wherever it is")
    }

    /// Equal SEQUENCE: the later message wins, by internalDate first, then
    /// by place in the thread.
    func testEqualSequenceGoesByDateThenPlace() {
        XCTAssertEqual(CalendarSupersession.superseded([
            entry("m1", ICSCorpus.google, hour: 2),
            entry("m2", ICSCorpus.google, hour: 1),
        ]), [key("m2", ICSCorpus.google): .updated])
        XCTAssertEqual(CalendarSupersession.superseded([
            entry("m1", ICSCorpus.google, hour: 1),
            entry("m2", ICSCorpus.google, hour: 1),
        ]), [key("m1", ICSCorpus.google): .updated])
    }

    func testACancellationSupersedesWithItsOwnReason() {
        let result = CalendarSupersession.superseded([
            entry("m1", ICSCorpus.google, hour: 1),
            entry("m2", ICSCorpus.googleUpdated, hour: 2),
            entry("m3", ICSCorpus.cancelWhole, hour: 3),
        ])
        XCTAssertEqual(result, [key("m1", ICSCorpus.google): .cancelled,
                                key("m2", ICSCorpus.googleUpdated): .cancelled])
    }

    func testCancellingTheSeriesSupersedesItsOccurrences() {
        let result = CalendarSupersession.superseded([
            entry("m1", ICSCorpus.seriesWithException, hour: 1),
            entry("m2", Self.seriesCancelled, hour: 2),
        ])
        XCTAssertEqual(result, [key("m1", ICSCorpus.seriesWithException, event: 0): .cancelled,
                                key("m1", ICSCorpus.seriesWithException, event: 1): .cancelled])
    }

    func testCancellingOneOccurrenceLeavesTheSeries() {
        let result = CalendarSupersession.superseded([
            entry("m1", ICSCorpus.seriesWithException, hour: 1),
            entry("m2", ICSCorpus.cancelInstance, hour: 2),
        ])
        XCTAssertEqual(result, [key("m1", ICSCorpus.seriesWithException, event: 1): .cancelled])
    }

    /// The user's own answer (REPLY), a counter-proposal or a published
    /// copy never disables the invitation.
    func testOnlyRequestAndCancelCount() {
        let later = [ICSCorpus.replyReceived, ICSCorpus.counter, ICSCorpus.publish,
                     ICSCorpus.declineCounter]
        for (index, ics) in later.enumerated() {
            XCTAssertEqual(CalendarSupersession.superseded([
                entry("m1", ICSCorpus.google, hour: 1),
                entry("m2", ics.replacingOccurrences(of: "BEGIN:VEVENT", with: "BEGIN:VEVENT\nSEQUENCE:9"),
                      hour: 2),
            ]), [:], "case \(index)")
        }
    }

    func testAnotherOrganizerOrAnAmbiguousUpdateSupersedesNothing() {
        let otherOrganizer = ICSCorpus.googleUpdated.replacingOccurrences(
            of: "ORGANIZER;CN=Ada Organizer:mailto:ada@example.com",
            with: "ORGANIZER:mailto:eve@example.net")
        let ambiguous = ICSCorpus.googleUpdated.replacingOccurrences(
            of: "UID:0a1b2c3d4e5f@google.com",
            with: "UID:0a1b2c3d4e5f@google.com\nUID:other@google.com")
        for ics in [otherOrganizer, ambiguous] {
            XCTAssertEqual(CalendarSupersession.superseded([
                entry("m1", ICSCorpus.google, hour: 1),
                entry("m2", ics, hour: 2),
            ]), [:])
        }
    }

    // MARK: - Conversation loader

    private func message(_ id: String, hour: Double) -> Message {
        Message(id: id, accountId: "guest@example.org", gmailId: id, threadId: "t",
                fromHeader: "Ada <ada@example.com>", toHeader: "guest@example.org", ccHeader: "",
                subject: "Quarterly review", date: Date(timeIntervalSince1970: hour * 3600),
                snippet: "", bodyText: "", bodyHTML: nil, messageIdHeader: "<\(id)@example.com>",
                referencesHeader: "", labelIds: "INBOX", isUnread: false, hasAttachment: true)
    }

    private func attachment(_ messageId: String) -> AttachmentRow {
        AttachmentRow(id: nil, messageId: messageId, gmailAttachmentId: "att-\(messageId)",
                      filename: "invite.ics", mimeType: "text/calendar", size: 2_000)
    }

    /// DEC-156: an update that cannot be read does not disable the card it
    /// would replace (Postie does the opposite).
    @MainActor
    func testAnUnreadableNewerInvitationLeavesTheOlderOneAnswerable() async {
        let sources = [ThreadCalendarInvites.Source(message: message("m1", hour: 1),
                                                    attachments: [attachment("m1")]),
                       ThreadCalendarInvites.Source(message: message("m2", hour: 2),
                                                    attachments: [attachment("m2")])]
        let old = invites(ICSCorpus.google)[0]

        let failing = ThreadCalendarInvites()
        await failing.refresh(sources) { _, message in
            if message.id == "m2" { throw URLError(.notConnectedToInternet) }
            return Data(ICSCorpus.crlf(ICSCorpus.google).utf8)
        }
        XCTAssertNil(failing.reason(messageId: "m1", invite: old))

        let reading = ThreadCalendarInvites()
        await reading.refresh(sources) { _, message in
            Data(ICSCorpus.crlf(message.id == "m2" ? ICSCorpus.googleUpdated : ICSCorpus.google).utf8)
        }
        XCTAssertEqual(reading.reason(messageId: "m1", invite: old), .updated)
    }

    /// Each calendar part is downloaded once: the card and the check share it.
    @MainActor
    func testACalendarPartIsReadOnce() async throws {
        let loader = ThreadCalendarInvites()
        let m1 = message("m1", hour: 1)
        var downloads = 0
        let download: ThreadCalendarInvites.Download = { _, _ in
            downloads += 1
            return Data(ICSCorpus.crlf(ICSCorpus.google).utf8)
        }
        await loader.refresh([.init(message: m1, attachments: [attachment("m1")])], download: download)
        let shown = try await loader.invites(attachment("m1"), message: m1, download: download)
        XCTAssertEqual(shown.map(\.uid), ["0a1b2c3d4e5f@google.com"])
        XCTAssertEqual(downloads, 1)
    }
}
