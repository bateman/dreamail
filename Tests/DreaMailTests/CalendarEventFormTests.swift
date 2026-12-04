import XCTest
import AppKit

/// The event editor's rules after Google Calendar's quick editor in Gmail:
/// the right-click menu and its glyphs, the guest chips (typed, pasted,
/// invalid, over the limit), the "Does not repeat" menu and its rules, the
/// time menus and the time zone change.
final class CalendarEventFormTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func calendar(_ zone: TimeZone? = nil) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone ?? utc
        c.locale = Locale(identifier: "en_US")
        return c
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: Menu

    func testMenuFollowsThePopoverWithAGlyphPerItem() {
        let organizer = CalendarPanelPermissions(editFields: true, editGuests: true, addMeet: true,
                                                 changeColor: true, move: true, delete: true)
        XCTAssertEqual(CalendarEventMenuItem.groups(permissions: organizer, busyOnly: false),
                       [[.open, .edit, .delete]])
        var guest = CalendarPanelPermissions(changeColor: true, delete: true)
        guest.deleteRemovesOwnCopyOnly = true
        guest.isGuest = true
        guest.respond = true
        let groups = CalendarEventMenuItem.groups(permissions: guest, busyOnly: false)
        XCTAssertEqual(groups, [[.open, .edit, .removeFromCalendar], [.yes, .no, .maybe]])
        XCTAssertEqual(CalendarEventMenuItem.groups(permissions: organizer, busyOnly: true), [[.open]],
                       "a busy block opens only")
        XCTAssertEqual(CalendarEventMenuItem.groups(permissions: nil, busyOnly: false), [[.open]])

        let all: [CalendarEventMenuItem] = [.open, .edit, .delete, .removeFromCalendar, .yes, .no, .maybe]
        for item in all {
            XCTAssertNotNil(NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil),
                            "\(item.title): \(item.symbol) is an SF Symbol")
        }
        XCTAssertEqual(CalendarEventMenuItem.edit.symbol, "pencil", "as the popover's Edit")
        XCTAssertEqual(CalendarEventMenuItem.delete.symbol, "trash", "as the popover's Delete")

        let readOnly = CalendarPanelPermissions()
        XCTAssertTrue(CalendarEventMenuItem.open.isEnabled(readOnly))
        XCTAssertFalse(CalendarEventMenuItem.edit.isEnabled(readOnly))
        XCTAssertFalse(CalendarEventMenuItem.delete.isEnabled(readOnly))
        XCTAssertTrue(CalendarEventMenuItem.maybe.isEnabled(guest))
    }

    // MARK: Guest chips

    func testTypedGuestsBecomeChipsAsGmail() {
        // Return, comma or Tab: the field commits what is typed.
        XCTAssertEqual(CalendarGuestChips.guests(chips: [], typed: "kim@example.com"), ["kim@example.com"])
        XCTAssertEqual(CalendarGuestChips.guests(chips: ["kim@example.com"], typed: "Lee@Example.com,"),
                       ["kim@example.com", "lee@example.com"], "lower-cased, after the chips")
        XCTAssertEqual(CalendarGuestChips.guests(chips: ["kim@example.com"], typed: "KIM@example.com"),
                       ["kim@example.com"], "each guest once")
        XCTAssertEqual(CalendarGuestChips.guests(chips: [], typed: "Sam Doe <sam@example.org>"),
                       ["sam@example.org"], "a name before <address> keeps the address")
        XCTAssertEqual(CalendarGuestChips.guests(chips: ["kim@example.com"], typed: "kim"), ["kim@example.com"],
                       "a contact search is no guest")
        // A chip the field stored as "Name <address>" is the address.
        XCTAssertEqual(CalendarGuestChips.guests(chips: ["Ana Ruiz <ana@example.net>"]), ["ana@example.net"])
    }

    func testPastedListsBecomeOneChipEach() {
        XCTAssertEqual(CalendarGuestChips.guests(chips: [], typed: "a@example.com, b@example.com;c@example.com"),
                       ["a@example.com", "b@example.com", "c@example.com"])
        XCTAssertEqual(CalendarGuestChips.guests(chips: [], typed: "a@example.com b@example.com\nc@example.com"),
                       ["a@example.com", "b@example.com", "c@example.com"], "spaces and lines separate too")
        XCTAssertTrue(TokenAddressEditing.isPastedList(old: "", new: "a@example.com, b@example.com"))
        XCTAssertTrue(TokenAddressEditing.isPastedList(old: "", new: "a@example.com b@example.com"))
        XCTAssertFalse(TokenAddressEditing.isPastedList(old: "a@example.com, b@exampl", new: "a@example.com, b@example"),
                       "typing one character never chips a half-typed address")
        XCTAssertFalse(TokenAddressEditing.isPastedList(old: "", new: "Sam Doe <sam@example.org>"),
                       "one mailbox pasted stays in the field")
    }

    func testInvalidChipsAreFlaggedAndBlockSaving() {
        let guests = CalendarGuestChips.guests(chips: [], typed: "ok@example.com, bad@example, x@@example.com")
        XCTAssertEqual(CalendarGuestChips.invalid(guests), ["bad@example", "x@@example.com"])
        var d = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                   start: date("2026-12-04T09:00:00Z"), end: date("2026-12-04T10:00:00Z"),
                                   timeZone: "UTC")
        d.guests = guests
        XCTAssertEqual(CalendarEventBody.problem(d), "“bad@example” is not an email address.")
        d.guests = (0...CalendarEventBody.maxGuests).map { "g\($0)@example.com" }
        XCTAssertEqual(CalendarEventBody.problem(d),
                       "An event can have at most \(CalendarEventBody.maxGuests) guests here.", "the limit stays")
    }

    // MARK: Repeat

    func testRepeatMenuIsNamedAfterTheStart() {
        let c = calendar()
        let friday = date("2026-12-04T09:00:00Z")
        XCTAssertEqual(CalendarRepeat.allCases.map { $0.title(start: friday, calendar: c) }, [
            "Does not repeat", "Daily", "Weekly on Friday", "Monthly on the first Friday",
            "Annually on December 4", "Every weekday (Monday to Friday)",
        ])
        XCTAssertEqual(CalendarRepeat.allCases.map { $0.rule(start: friday, calendar: c) }, [
            nil, "RRULE:FREQ=DAILY", "RRULE:FREQ=WEEKLY;BYDAY=FR", "RRULE:FREQ=MONTHLY;BYDAY=1FR",
            "RRULE:FREQ=YEARLY", "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR",
        ])
        let fifthThursday = date("2026-12-31T09:00:00Z")
        XCTAssertEqual(CalendarRepeat.monthly.title(start: fifthThursday, calendar: c), "Monthly on the last Thursday")
        XCTAssertEqual(CalendarRepeat.monthly.rule(start: fifthThursday, calendar: c), "RRULE:FREQ=MONTHLY;BYDAY=-1TH")
    }

    func testANewSeriesIsInsertedWithItsRuleInTheEventsZone() {
        var d = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                   start: date("2026-12-04T23:30:00Z"), end: date("2026-12-05T00:30:00Z"),
                                   timeZone: "Pacific/Auckland")
        XCTAssertNil(CalendarEventBody.insert(d, displayZone: utc, requestId: "r")["recurrence"], "does not repeat")
        d.repeats = .weekly
        XCTAssertEqual(CalendarEventBody.insert(d, displayZone: utc, requestId: "r")["recurrence"] as? [String],
                       ["RRULE:FREQ=WEEKLY;BYDAY=SA"], "Saturday in Auckland, where Google expands it")
        // An edit never sends a rule.
        var edited = d
        edited.title = "Renamed"
        XCTAssertNil(CalendarEventBody.patch(from: d, to: edited, displayZone: utc, requestId: "r")["recurrence"])
    }

    // MARK: Time and zone

    func testTimeMenusEveryFifteenMinutes() {
        let c = calendar()
        let starts = CalendarTimeChoices.starts(on: date("2026-12-04T09:00:00Z"), calendar: c)
        XCTAssertEqual(starts.count, 96)
        XCTAssertEqual(starts.first, date("2026-12-04T00:00:00Z"))
        XCTAssertEqual(starts[1], date("2026-12-04T00:15:00Z"))
        let start = date("2026-12-04T09:00:00Z")
        let ends = CalendarTimeChoices.ends(after: start)
        XCTAssertEqual(ends.first, date("2026-12-04T09:15:00Z"), "the end is after the start")
        XCTAssertEqual(ends.map { CalendarTimeChoices.length(from: start, to: $0) }.prefix(6),
                       ["(15 mins)", "(30 mins)", "(45 mins)", "(1 hr)", "(1.25 hrs)", "(1.5 hrs)"])
        XCTAssertEqual(CalendarTimeChoices.length(from: start, to: start.addingTimeInterval(2 * 3_600)), "(2 hrs)")
    }

    func testAZoneChangeKeepsTheClockTimeAsGoogleCalendar() {
        let old = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                     start: date("2026-12-04T09:00:00Z"), end: date("2026-12-04T10:00:00Z"),
                                     timeZone: "Europe/Rome")
        var new = old
        new.timeZone = "America/New_York"
        XCTAssertTrue(CalendarEventBody.zoneChanged(from: old, to: new))
        XCTAssertTrue(CalendarEventBody.timeChanged(from: old, to: new))
        let body = CalendarEventBody.patch(from: old, to: new, displayZone: utc, requestId: "r")
        XCTAssertEqual((body["start"] as? [String: Any])?["timeZone"] as? String, "America/New_York")
        XCTAssertEqual((body["end"] as? [String: Any])?["timeZone"] as? String, "America/New_York")
        var allDay = old
        allDay.isAllDay = true
        var allDayNew = allDay
        allDayNew.timeZone = "America/New_York"
        XCTAssertFalse(CalendarEventBody.zoneChanged(from: allDay, to: allDayNew), "an all-day event has no zone")
        // As Google Calendar: 10:00 Rome becomes 10:00 New York, same day.
        let moved = old.movingZone(to: "America/New_York")
        XCTAssertEqual(moved.timeZone, "America/New_York")
        XCTAssertEqual(moved.start, date("2026-12-04T15:00:00Z"),
                       "09:00Z is 10:00 in Rome (UTC+1); 10:00 in New York (UTC-5) is 15:00Z")
        XCTAssertEqual(moved.end, date("2026-12-04T16:00:00Z"), "the length is kept")
        let allDayMoved = allDay.movingZone(to: "America/New_York")
        XCTAssertEqual(allDayMoved.start, allDay.start, "an all-day event keeps its days")
        let regions = CalendarZoneChoices.regions(["Europe/Rome", "America/New_York", "Europe/Berlin", "UTC"])
        XCTAssertEqual(regions.map(\.0), ["America", "Europe"])
        XCTAssertEqual(regions.last?.1, ["Europe/Berlin", "Europe/Rome"])
    }

    // MARK: Pasted meeting links

    func testPastedMeetingLinksAreRecognisedOnTheirOwnDomainsOnly() {
        let find = CalendarPastedMeeting.find
        XCTAssertEqual(find("https://zoom.us/j/1234567890?pwd=demo", ""),
                       .init(service: "Zoom", url: URL(string: "https://zoom.us/j/1234567890?pwd=demo")!))
        XCTAssertEqual(find("Room 4 / https://example-org.zoom.us/j/555.", "")?.url.absoluteString,
                       "https://example-org.zoom.us/j/555", "a subdomain; trailing punctuation dropped")
        XCTAssertEqual(find("", "Agenda\nJoin: https://teams.microsoft.com/l/meetup-join/demo")?.service,
                       "Microsoft Teams", "the description when the place has none")
        XCTAssertEqual(find("", "https://meet.google.com/abc-defg-hij")?.service, "Google Meet")
        XCTAssertEqual(find("", "https://demo.webex.com/meet/sample")?.service, "Webex")
        XCTAssertEqual(find("https://zoom.us/j/1", "https://teams.microsoft.com/l/x")?.service, "Zoom",
                       "the place first")
        XCTAssertEqual(find("https://whereby.com/demo-room", "")?.service, "Whereby",
                       "every service the invitation card knows")
        XCTAssertNil(find("https://maps.example.com/place?q=room", ""), "a link that is no meeting")
        for bad in [
            "http://zoom.us/j/1234567890",          // not https
            "https://zoom.us.example.com/j/1",      // look-alike: zoom.us is a subdomain here
            "https://notzoom.us/j/1",               // look-alike: another domain ending in zoom.us
            "https://zoom.us@example.com/j/1",      // user part: opens example.com
            "https://teams.microsoft.com.evil.example/x",
            "https://example.com/zoom.us/j/1",      // the domain only in the path
            "javascript:alert(1) zoom.us",
            "ftp://meet.google.com/abc",
        ] {
            XCTAssertNil(find(bad, ""), bad)
        }
    }
}
