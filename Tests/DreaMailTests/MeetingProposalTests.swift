import XCTest

/// Help me schedule (DEC-188, DEC-189): suggested times, the card's HTML
/// and text, the Google Calendar link and the block a body carries.
final class MeetingProposalTests: XCTestCase {
    private let rome = TimeZone(identifier: "Europe/Rome")!
    private let us = Locale(identifier: "en_US")

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = rome
        return c
    }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, in calendar: Calendar? = nil) -> Date {
        (calendar ?? cal).date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    private func proposal(_ starts: [Date], minutes: Int = 60) -> MeetingProposal {
        MeetingProposal(zone: rome, minutes: minutes, starts: starts, organizerName: "Ann Example",
                        organizerEmail: "ann+work@example.com")
    }

    // MARK: Suggested times

    /// Wednesday afternoon: Thursday and Friday, 10:00 and 14:00 each.
    func testSuggestsMorningAndAfternoonOfTheNextWorkingDays() {
        let now = date(2026, 12, 9, 15)
        XCTAssertEqual(MeetingSlots.suggest(after: now, minutes: 60, busy: [], calendar: cal),
                       [date(2026, 12, 10, 10), date(2026, 12, 10, 14),
                        date(2026, 12, 11, 10), date(2026, 12, 11, 14)])
    }

    func testSkipsTheWeekend() {
        let friday = date(2026, 12, 11, 9)
        XCTAssertEqual(MeetingSlots.suggest(after: friday, minutes: 60, busy: [], calendar: cal),
                       [date(2026, 12, 14, 10), date(2026, 12, 14, 14),
                        date(2026, 12, 15, 10), date(2026, 12, 15, 14)])
    }

    /// Busy 10:00–11:30: no later hour fits before noon, so 9:00; the
    /// afternoon skips the busy 14:00–15:00 to 15:00.
    func testAvoidsExistingEvents() {
        let busy = [DateInterval(start: date(2026, 12, 10, 10), end: date(2026, 12, 10, 11, 30)),
                    DateInterval(start: date(2026, 12, 10, 14), end: date(2026, 12, 10, 15))]
        let slots = MeetingSlots.suggest(after: date(2026, 12, 9, 15), minutes: 60, busy: busy,
                                         calendar: cal, count: 2)
        XCTAssertEqual(slots, [date(2026, 12, 10, 9), date(2026, 12, 10, 15)])
    }

    /// Back-to-back is free: an event ending at 10:00 does not block 10:00.
    func testAnEventEndingAtTheStartIsNotAConflict() {
        let busy = [DateInterval(start: date(2026, 12, 10, 9), end: date(2026, 12, 10, 10))]
        let slots = MeetingSlots.suggest(after: date(2026, 12, 9, 15), minutes: 60, busy: busy,
                                         calendar: cal, count: 1)
        XCTAssertEqual(slots, [date(2026, 12, 10, 10)])
    }

    /// Two hours still end within working hours; three in the morning do
    /// not fit before noon and four do not fit at all in a day.
    func testDurationsStayWithinWorkingHours() {
        let now = date(2026, 12, 9, 15)
        XCTAssertEqual(MeetingSlots.suggest(after: now, minutes: 120, busy: [], calendar: cal, count: 2),
                       [date(2026, 12, 10, 10), date(2026, 12, 10, 14)])
        XCTAssertEqual(MeetingSlots.suggest(after: now, minutes: 180, busy: [], calendar: cal, count: 2),
                       [date(2026, 12, 10, 9), date(2026, 12, 10, 14)])
        XCTAssertEqual(MeetingSlots.suggest(after: now, minutes: 300, busy: [], calendar: cal), [])
    }

    /// Summer time starts on Sunday 28 March 2027 in Rome: 10:00 stays
    /// 10:00 local, one hour earlier in UTC.
    func testDaylightSavingKeepsLocalHours() {
        let slots = MeetingSlots.suggest(after: date(2027, 3, 25, 18), minutes: 60, busy: [], calendar: cal)
        XCTAssertEqual(slots, [utc("2027-03-26T09:00:00Z"), utc("2027-03-26T13:00:00Z"),
                               utc("2027-03-29T08:00:00Z"), utc("2027-03-29T12:00:00Z")])
    }

    /// The same instant suggests other hours in another zone.
    func testTimesFollowTheCalendarZone() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let slots = MeetingSlots.suggest(after: date(2026, 12, 9, 15), minutes: 30, busy: [], calendar: ny, count: 1)
        XCTAssertEqual(slots, [utc("2026-12-10T15:00:00Z")], "10:00 in New York")
    }

    func testBusyLeavesOutFreeDeclinedAndAllDayEvents() {
        func record(_ id: String, allDay: Bool = false, transparency: String? = nil,
                    response: String? = nil) -> CalendarPanelEventRecord {
            CalendarPanelEventRecord(
                accountId: "a", calendarId: "a", eventId: id, startAt: date(2026, 12, 10, 10),
                endAt: date(2026, 12, 10, 11), isAllDay: allDay, title: "T", location: "", details: "",
                organizerEmail: nil, organizerIsSelf: true, attendees: "[]", attendeesOmitted: false,
                guestsHidden: false, selfResponse: response, colorId: nil, colorHex: "#000000", textHex: nil,
                eventType: nil, recurringEventId: nil, hangoutLink: nil, entryPoints: "[]", htmlLink: nil,
                busyOnly: false, transparency: transparency)
        }
        let busy = MeetingSlots.busy([record("busy"), record("allDay", allDay: true),
                                      record("free", transparency: "transparent"),
                                      record("declined", response: "declined")])
        XCTAssertEqual(busy, [DateInterval(start: date(2026, 12, 10, 10), end: date(2026, 12, 10, 11))])
    }

    // MARK: Text and HTML

    func testZoneLineAsGmailWritesIt() {
        XCTAssertEqual(proposal([date(2026, 12, 10, 10)]).zoneLine(locale: us),
                       "Central European Time - Rome (GMT+01:00)")
        XCTAssertEqual(proposal([date(2027, 7, 1, 10)]).zoneLine(locale: us),
                       "Central European Time - Rome (GMT+02:00)", "the offset of the day")
        var ny = proposal([utc("2026-12-10T15:00:00Z")])
        ny.zone = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(ny.zoneLine(locale: us), "Eastern Time - New York (GMT-05:00)")
    }

    func testTimesAreGroupedByDay() {
        let p = proposal([date(2026, 12, 10, 10), date(2026, 12, 10, 14), date(2026, 12, 14, 10)])
        // ICU puts a narrow no-break space before AM/PM.
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ") }
        let days = p.days(locale: us)
        XCTAssertEqual(days.map(\.heading), ["Thu, December 10", "Mon, December 14"])
        XCTAssertEqual(days.map { $0.slots.map { plain($0.label) } },
                       [["10:00 AM – 11:00 AM", "2:00 PM – 3:00 PM"], ["10:00 AM – 11:00 AM"]])
        XCTAssertEqual(plain(p.listLabel(for: date(2026, 12, 10, 14), locale: us)),
                       "Thu, Dec 10 · 2:00 PM – 3:00 PM")
    }

    func testEventLinkOpensGoogleCalendarFilledIn() {
        var p = proposal([date(2026, 12, 10, 10)], minutes: 30)
        p.guests = ["bob@example.com"]
        XCTAssertEqual(p.eventLink(for: date(2026, 12, 10, 10)).absoluteString,
                       "https://calendar.google.com/calendar/render?action=TEMPLATE"
                       + "&text=Meeting%20with%20Ann%20Example"
                       + "&dates=20261210T090000Z/20261210T093000Z"
                       + "&add=ann%2Bwork%40example.com%2Cbob%40example.com")
        XCTAssertEqual(p.calendarLink.absoluteString, "https://calendar.google.com/calendar/r/week/2026/12/10")
    }

    /// A name with `&` cannot add a parameter or break out of the attribute.
    func testNameIsEncodedInTheLinkAndNeverRawInTheHTML() {
        var p = proposal([date(2026, 12, 10, 10)])
        p.organizerName = "A&B <x\" onclick=y>"
        let link = p.eventLink(for: date(2026, 12, 10, 10)).absoluteString
        XCTAssertTrue(link.contains("text=Meeting%20with%20A%26B%20%3Cx%22%20onclick%3Dy%3E&"))
        XCTAssertFalse(p.cardHTML(locale: us).contains("<x"))
        XCTAssertFalse(p.cardHTML(locale: us).contains("\" onclick"))
    }

    func testCardHTMLIsAnInlineStyledTableWithALinkPerTime() {
        let p = proposal([date(2026, 12, 10, 10), date(2026, 12, 10, 14)])
        let html = p.cardHTML(locale: us)
        XCTAssertTrue(html.hasPrefix("<table role=\"presentation\""))
        XCTAssertFalse(html.contains("<style"), "inline styles only")
        XCTAssertTrue(html.contains("Central European Time - Rome (GMT+01:00)"))
        XCTAssertTrue(html.contains(">Thu, December 10</div>"))
        XCTAssertEqual(html.components(separatedBy: "https://calendar.google.com/calendar/render?").count - 1, 2)
        XCTAssertTrue(html.contains("&amp;dates=20261210T130000Z/20261210T140000Z"), "the attribute is escaped")
        XCTAssertTrue(html.contains(">View in Calendar</a>"))
    }

    // MARK: In the body

    func testTheBlockRoundTripsThroughTheBody() {
        var p = proposal([date(2026, 12, 10, 14), date(2026, 12, 10, 10)])
        p.starts = MeetingProposal.normalized(p.starts)
        p.guests = ["bob@example.com"]
        p.custom = true
        let body = "Hi Bob,\n\nwhen are you free?\n\n-- \nAnn\n\nOn Mon, Dec 7, 2026 at 9:00 AM Bob <bob@example.com> wrote:\n> Hi"
        let sent = MeetingProposal.inserting(p, into: body)
        XCTAssertTrue(sent.hasPrefix("Hi Bob,\n\nwhen are you free?\n\n```dreamail-meeting\n"))
        XCTAssertTrue(sent.contains("```\n\n-- \nAnn\n\nOn Mon"), "before the signature and the quote")
        let back = MeetingProposal.extract(from: sent)
        XCTAssertEqual(back.proposal, p)
        XCTAssertEqual(back.body, body)
    }

    /// A block in the quoted original is the sender's text, never a card.
    func testABlockInTheQuoteIsNotTaken() {
        let quoted = "Hi\n\nOn Mon, Dec 7, 2026 at 9:00 AM Eve <eve@example.com> wrote:\n> x\n"
            + proposal([date(2026, 12, 10, 10)]).fence
        let back = MeetingProposal.extract(from: quoted)
        XCTAssertNil(back.proposal)
        XCTAssertEqual(back.body, quoted)
        XCTAssertFalse(Markdown.toHTML(quoted).contains("<table"), "nor sent as one")
    }

    func testInsertingIntoAnEmptyBodyAndWithoutAProposal() {
        let p = proposal([date(2026, 12, 10, 10)])
        XCTAssertEqual(MeetingProposal.inserting(p, into: ""), p.fence)
        XCTAssertEqual(MeetingProposal.extract(from: p.fence).body, "")
        XCTAssertEqual(MeetingProposal.inserting(nil, into: "x"), "x")
    }

    func testAnUnknownLineOrBadValueIsNotAProposal() {
        XCTAssertNil(MeetingProposal(fenceLines: ["zone Europe/Rome", "minutes 60", "slot 2026-12-10T09:00:00Z",
                                                  "href javascript:x"]))
        XCTAssertNil(MeetingProposal(fenceLines: ["zone Nowhere/Else", "minutes 60", "slot 2026-12-10T09:00:00Z"]))
        XCTAssertNil(MeetingProposal(fenceLines: ["zone Europe/Rome", "minutes 0", "slot 2026-12-10T09:00:00Z"]))
        XCTAssertNil(MeetingProposal(fenceLines: ["zone Europe/Rome", "minutes 60", "email a b@x.com",
                                                  "slot 2026-12-10T09:00:00Z"]))
        XCTAssertNil(MeetingProposal(fenceLines: ["zone Europe/Rome", "minutes 60"]), "no time")
    }

    func testMarkdownSendsTheCardAndItsTextForm() {
        let p = proposal([date(2026, 12, 10, 10)])
        let body = MeetingProposal.inserting(p, into: "Hi")
        let html = Markdown.toHTML(body)
        XCTAssertTrue(html.contains("<table role=\"presentation\""))
        XCTAssertFalse(html.contains("dreamail-meeting"))
        let text = Markdown.sentPlainText(body)
        XCTAssertFalse(text.contains("dreamail-meeting"))
        XCTAssertTrue(text.hasPrefix("Hi\n\n" + p.zoneLine() + "\n"), "in the user's locale: \(text)")
        XCTAssertTrue(text.contains(" <https://calendar.google.com/calendar/render?action=TEMPLATE"),
                      "each time with its link: \(text)")
    }

    /// The send path's HTML (signature head): the card, never the block.
    func testOutgoingHTMLCarriesTheCard() {
        let body = MeetingProposal.inserting(proposal([date(2026, 12, 10, 10)]), into: "Hi\n\n-- \nAnn")
        let html = OutgoingHTML.build(body: body, forwardOf: nil, replyTo: nil, draft: nil,
                                      threadMessages: [], signatures: []) ?? ""
        XCTAssertTrue(html.contains("<table role=\"presentation\""), html)
        XCTAssertFalse(html.contains("dreamail-meeting"))
        XCTAssertTrue(html.contains("gmail_signature"))
    }

    func testABrokenBlockStaysCode() {
        let body = "```dreamail-meeting\nhello\n```"
        XCTAssertTrue(Markdown.toHTML(body).contains("<pre"))
        XCTAssertEqual(Markdown.plainText(body), "hello")
    }
}
