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

    private func entry(_ id: String, _ ics: String, hour: Double,
                       from sender: String = "ada@example.com") -> CalendarSupersession.Entry {
        .init(messageId: id, date: Date(timeIntervalSince1970: hour * 3600), sender: sender,
              invites: invites(ics))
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

    /// The occurrence's own SEQUENCE (2) is higher than the series CANCEL's
    /// (1): the later CANCEL still ends it.
    func testALaterSeriesCancelEndsAnOccurrenceWithAHigherSequence() {
        let lowCancel = Self.seriesCancelled.replacingOccurrences(of: "SEQUENCE:3", with: "SEQUENCE:1")
        XCTAssertEqual(CalendarSupersession.superseded([
            entry("m1", ICSCorpus.seriesWithException, hour: 1),
            entry("m2", lowCancel, hour: 2),
        ]), [key("m1", ICSCorpus.seriesWithException, event: 0): .cancelled,
             key("m1", ICSCorpus.seriesWithException, event: 1): .cancelled])
        XCTAssertEqual(CalendarSupersession.superseded([
            entry("m1", lowCancel, hour: 1),
            entry("m2", ICSCorpus.seriesWithException, hour: 2),
        ]), [:], "an earlier series CANCEL does not end a later occurrence")
    }

    /// A message from someone else than the ORGANIZER (a forged CANCEL in
    /// the thread) supersedes nothing.
    func testAMessageNotFromTheOrganizerSupersedesNothing() {
        XCTAssertEqual(CalendarSupersession.superseded([
            entry("m1", ICSCorpus.google, hour: 1),
            entry("m2", ICSCorpus.cancelWhole, hour: 2, from: "eve@example.net"),
        ]), [:])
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
        await failing.refresh(sources, cache: CalendarInviteCache()) { _, message in
            if message.id == "m2" { throw URLError(.notConnectedToInternet) }
            return Data(ICSCorpus.crlf(ICSCorpus.google).utf8)
        }
        XCTAssertNil(failing.reason(messageId: "m1", invite: old))

        let reading = ThreadCalendarInvites()
        await reading.refresh(sources, cache: CalendarInviteCache()) { _, message in
            Data(ICSCorpus.crlf(message.id == "m2" ? ICSCorpus.googleUpdated : ICSCorpus.google).utf8)
        }
        XCTAssertEqual(reading.reason(messageId: "m1", invite: old), .updated)
    }

    /// One download per part for the session: the card, the check and the
    /// next open share it. A failed read is tried again; a missing inline
    /// invite is remembered.
    @MainActor
    func testTheCacheReadsAPartOnce() async throws {
        let cache = CalendarInviteCache()
        let m1 = message("m1", hour: 1)
        var downloads = 0
        let download: CalendarInviteCache.Download = { _, _ in
            downloads += 1
            return Data(ICSCorpus.crlf(ICSCorpus.google).utf8)
        }
        await ThreadCalendarInvites().refresh([.init(message: m1, attachments: [attachment("m1")])],
                                              cache: cache, download: download)
        await ThreadCalendarInvites().refresh([.init(message: m1, attachments: [attachment("m1")])],
                                              cache: cache, download: download)
        let shown = try await cache.invites(attachment("m1"), message: m1, download: download)
        XCTAssertEqual(shown.map(\.uid), ["0a1b2c3d4e5f@google.com"])
        XCTAssertEqual(downloads, 1)

        var failures = 0
        let m2 = message("m2", hour: 2)
        for _ in 0..<2 {
            _ = try? await cache.invites(attachment("m2"), message: m2) { _, _ in
                failures += 1
                throw URLError(.notConnectedToInternet)
            }
        }
        XCTAssertEqual(failures, 2, "a network failure is not kept")

        var missing = 0
        let m3 = message("m3", hour: 3)
        for _ in 0..<2 {
            do {
                _ = try await cache.invites(attachment("m3"), message: m3) { _, _ in
                    missing += 1
                    throw CalendarInviteReadError.noInlineInvite
                }
                XCTFail("no invite")
            } catch {
                XCTAssertEqual(error as? CalendarInviteReadError, .noInlineInvite)
            }
        }
        XCTAssertEqual(missing, 1, "a missing inline invite is remembered")

        cache.forget(accountId: "guest@example.org")
        _ = try await cache.invites(attachment("m1"), message: m1, download: download)
        XCTAssertEqual(downloads, 2, "an account's entries go with it")
    }

    /// The user's own forward of an invitation (SENT) is left out, as are
    /// drafts and trashed messages.
    func testOnlyReceivedMessagesAreSources() {
        var sent = message("m2", hour: 2)
        sent.labelIds = "SENT"
        var trashed = message("m3", hour: 3)
        trashed.labelIds = "TRASH"
        let all = [message("m1", hour: 1), sent, trashed, message("m4", hour: 4)]
        let atts = Dictionary(uniqueKeysWithValues: all.map { ($0.id, [attachment($0.id)]) })
        let ids = ThreadCalendarInvites.sources(all, attachments: atts) { $0 == "m4" }
            .map(\.message.id)
        XCTAssertEqual(ids, ["m1"])
    }
}
