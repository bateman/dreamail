import Foundation

/// What the Calendar integration needs from one invitation, read from the
/// parsed ICS (`CalendarInvite`). Everything here is written by the sender.
struct CalendarInviteFacts: Equatable, Sendable {
    var uid: String
    var summary: String
    var location: String
    var organizerEmail: String
    var span: CalendarSpan?
    /// A reply to one occurrence of a series (`RECURRENCE-ID`).
    var isSingleOccurrence: Bool
    /// The invitation repeats (`RRULE` or `RDATE`).
    var isRecurring: Bool
    /// The parser offers an answer at all (`CalendarInvite.isActionable`:
    /// a request, not cancelled, a valid organizer, a safe reply).
    var isAnswerable: Bool
    /// The invitation's DESCRIPTION as written (unchecked; `importBody`
    /// cleans and bounds it).
    var description: String
    /// The meeting properties as written (`CalendarInvite.meetingLinkValues`).
    var meetingLinkValues: [String: String]

    init(uid: String, summary: String = "", location: String = "", organizerEmail: String = "",
         span: CalendarSpan?, isSingleOccurrence: Bool = false, isRecurring: Bool = false,
         isAnswerable: Bool = true, description: String = "", meetingLinkValues: [String: String] = [:]) {
        self.uid = uid
        self.summary = summary
        self.location = location
        self.organizerEmail = organizerEmail
        self.span = span
        self.isSingleOccurrence = isSingleOccurrence
        self.isRecurring = isRecurring
        self.isAnswerable = isAnswerable
        self.description = description
        self.meetingLinkValues = meetingLinkValues
    }

    init(_ invite: CalendarInvite) {
        var span: CalendarSpan?
        // A time read in the local zone because its TZID could not be
        // resolved is not the real instant: no availability, no import, no
        // match with Google's event.
        if invite.unresolvedTZID == nil, let start = invite.start {
            let end = invite.end ?? start
            if end >= start { span = CalendarSpan(start: start, end: end, isAllDay: invite.isAllDay) }
        }
        self.init(uid: invite.uid, summary: invite.summary, location: invite.location,
                  organizerEmail: invite.organizerEmail, span: span,
                  isSingleOccurrence: invite.recurrenceIdLine != nil,
                  isRecurring: invite.isRecurring, isAnswerable: invite.isActionable,
                  description: invite.description, meetingLinkValues: invite.meetingLinkValues)
    }

    /// The online meeting's safe https link, if any (`CalendarMeetingLink.find`).
    /// Worked out when asked (an import), not each time the card is drawn.
    var meetingLink: String? {
        CalendarMeetingLink.find(properties: meetingLinkValues, location: location, description: description)
    }

    var identity: CalendarInviteIdentity? {
        span.map { CalendarInviteIdentity(uid: uid, span: $0) }
    }
}

/// Where the answer to an invitation goes: exactly one channel, so the
/// organizer gets one notification, as with Gmail on the web. When the
/// user's primary Google calendar holds the very event the invitation
/// describes (matched on Google's own UID, organizer, time, title and
/// place), as delivered by Google and organized by someone else, and the
/// user may write it, the answer is written there and Google notifies the
/// organizer; no e-mail goes. Otherwise the iTIP e-mail (#51's path) is the
/// answer. A failed calendar write falls back to the e-mail
/// (`CalendarRSVPOutcome.needsEmail`).
enum CalendarRSVPRoute: Equatable, Sendable {
    /// The invitation offers no answer (`CalendarInvite.isActionable`).
    case notAnswerable
    /// Write the answer on this event; Google notifies the organizer.
    case calendar(calendarId: String, eventId: String)
    /// The e-mail only: Calendar not connected or read-only; the event is
    /// not in Google Calendar, is not the one the invitation describes, is
    /// on a calendar other than the user's primary (there Google's `self` is
    /// that calendar's owner, not the user), is a copy ("Add to Google
    /// Calendar": Google would notify nobody) or is the user's own; or one
    /// occurrence of a series.
    case emailOnly

    /// Google's event is the invitation's when UID, organizer, time, title
    /// and place all agree. A UID is enough for a sender to point at a real
    /// event on the user's calendar; organizer and time must match too, or
    /// the answer to a forged invitation would change a real event. The
    /// organizer compared is Google's, and Google notifies that organizer,
    /// so a forged invitation cannot be accepted without the real organizer
    /// seeing it. Title and place must match what the card shows, so the
    /// user answers the event they read about.
    static func matches(_ facts: CalendarInviteFacts, _ event: CalendarInviteEventRecord) -> Bool {
        guard !facts.uid.isEmpty, event.iCalUID == facts.uid,
              let organizer = event.organizerEmail, !organizer.isEmpty,
              organizer.caseInsensitiveCompare(facts.organizerEmail) == .orderedSame,
              same(facts.summary, event.summary), same(facts.location, event.location),
              let mine = facts.span, let theirs = event.span else { return false }
        return mine.sameTime(as: theirs)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func route(for facts: CalendarInviteFacts,
                      event: CalendarInviteEventRecord?,
                      canWrite: Bool) -> CalendarRSVPRoute {
        guard facts.isAnswerable else { return .notAnswerable }
        guard canWrite, !facts.isSingleOccurrence, let event, event.calendarId == "primary",
              !event.isImportedCopy, !event.organizerIsSelf, matches(facts, event) else {
            return .emailOnly
        }
        return .calendar(calendarId: event.calendarId, eventId: event.eventId)
    }
}

/// What writing the answer on the calendar did. Never an error: a failed
/// calendar write falls back to the e-mail.
struct CalendarRSVPOutcome: Equatable, Sendable {
    var route: CalendarRSVPRoute
    /// The answer is now on the calendar.
    var calendarWritten: Bool
    /// Google no longer has the event (404/410): forget where it was.
    var eventGone: Bool
    /// Why the calendar write failed, for the notice; nil on success or
    /// when nothing was to be written.
    var calendarError: CalendarError?
    /// The write failed without reaching Google (offline, timeout).
    var offline: Bool = false

    /// The e-mail is the answer unless the calendar was written. Exactly
    /// one of calendar and e-mail answers.
    var needsEmail: Bool { !calendarWritten }
}

enum CalendarInvitePlan {
    /// Private extended property set on events DreaMail imports, so a later
    /// answer knows the event is a copy and goes by e-mail.
    static let importedMarker = "dreamailImported"

    /// "Add to calendar" is offered for an answerable invitation that is not
    /// in the user's Google Calendar and has a real time. Not for a series
    /// (importing it without its rule would create a single event under the
    /// series' UID) nor for one occurrence of a series.
    static func canAddToCalendar(_ facts: CalendarInviteFacts, event: CalendarInviteEventRecord?,
                                 canWrite: Bool) -> Bool {
        canWrite && facts.isAnswerable && event == nil && facts.span != nil
            && !facts.isSingleOccurrence && !facts.isRecurring && !facts.uid.isEmpty
            && facts.uid.utf8.count <= CalendarClient.maxUIDBytes
    }

    /// Whether answering by e-mail also adds the invitation to the
    /// calendar, as Gmail does on Yes and Maybe. Not on No: a declined
    /// invitation is not added (an assumption, see DEC-102).
    static func importsWithAnswer(_ response: CalendarResponse) -> Bool {
        response != .declined
    }

    /// The `events.import` body: the invitation's UID, title, place,
    /// description, meeting link, time, organizer, and the calendar's owner (`ownerEmail`, the account's
    /// Google address) as the one guest, with `response` as their answer
    /// (none yet when nil). Google refuses an import whose organizer and
    /// guests leave out the calendar's owner
    /// (`participantIsNeitherOrganizerNorAttendee`), so the address that
    /// received the invitation (an alias, a forward, a list) is not the
    /// guest; Google marks the owner as `self`. All-day dates are local days
    /// in `zone`, end exclusive.
    ///
    /// The meeting link is kept as Gmail keeps it. A Google Meet link
    /// becomes the event's conference (`meetConference`, unless
    /// `conference` is false), so Google shows its Join button; no
    /// conference is ever created. Otherwise, when the place has no link,
    /// the link is added to it (after the place's text, which may name a
    /// room). It is added to the description when that lacks it. The
    /// description is sent as text escaped for HTML (`descriptionHTML`).
    static func importBody(_ facts: CalendarInviteFacts, ownerEmail: String,
                           response: CalendarResponse? = nil, zone: TimeZone,
                           conference: Bool = true) -> [String: Any]? {
        guard let span = facts.span, !facts.uid.isEmpty, !ownerEmail.isEmpty else { return nil }
        var body: [String: Any] = ["iCalUID": facts.uid]
        if !facts.summary.isEmpty { body["summary"] = facts.summary }
        let link = facts.meetingLink
        let conferenceData = conference ? link.flatMap(CalendarMeetingLink.meetConference) : nil
        var location = facts.location
        if let link, conferenceData == nil, !location.contains("://") {
            location = location.isEmpty ? link : location + " " + link
        }
        if !location.isEmpty { body["location"] = location }
        var description = CalendarMeetingLink.unwrapOutlookLinks(
            CalendarInvite.textSafe(facts.description, limit: CalendarMeetingLink.maxDescriptionLength))
        if let link, !description.contains(link) {
            description = description.isEmpty ? link : description + "\n\n" + link
        }
        if !description.isEmpty { body["description"] = CalendarMeetingLink.escapeHTML(description) }
        if let conferenceData { body["conferenceData"] = conferenceData }
        if !facts.organizerEmail.isEmpty { body["organizer"] = ["email": facts.organizerEmail] }
        body["attendees"] = [["email": ownerEmail, "responseStatus": response?.rawValue ?? "needsAction"]]
        body["extendedProperties"] = ["private": [importedMarker: "1"]]
        if span.isAllDay {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let endDay = span.end > span.start
                ? span.end : calendar.date(byAdding: .day, value: 1, to: span.start) ?? span.start
            body["start"] = ["date": day(span.start, calendar)]
            body["end"] = ["date": day(endDay, calendar)]
        } else {
            body["start"] = ["dateTime": CalendarClient.rfc3339(span.start)]
            body["end"] = ["dateTime": CalendarClient.rfc3339(span.end)]
        }
        return body
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// The step 4A flows for one account, over the client: availability next to
/// an invitation, finding the invitation's event, answering on the calendar,
/// adding to the calendar. Nothing here is stored: the caller keeps the
/// invitation's event (`CalendarInviteEventRecord`) in memory.
struct CalendarInviteService: Sendable {
    let client: CalendarClient
    let grant: CalendarGrant

    /// Conflicts on the chosen calendars. Calendars whose events can be read
    /// are read, so the invitation's own event is recognised by UID and
    /// time; free/busy-only ones give busy periods, which cannot tell the
    /// invitation from another event, so the result is then marked
    /// incomplete. A calendar that fails makes the result incomplete rather
    /// than failing it.
    func availability(for facts: CalendarInviteFacts, chosen: [CalendarSourceRecord],
                      zone: TimeZone = .current) async throws -> CalendarAvailabilityResult? {
        guard let span = facts.span, !chosen.isEmpty else { return nil }
        let window = CalendarAvailability.queryWindow(for: span, in: zone)
        var busy: [CalendarBusy] = []
        var incomplete = false
        var freeBusyOnly: [String] = []
        for calendar in chosen {
            guard calendar.canReadEvents, grant.canReadEvents else {
                freeBusyOnly.append(calendar.calendarId)
                continue
            }
            do {
                let result = try await client.events(calendarId: calendar.calendarId, in: window)
                incomplete = incomplete || result.truncated
                busy += CalendarAvailability.busy(
                    events: result.events, calendarId: calendar.calendarId,
                    calendarTimeZone: result.calendarTimeZone ?? calendar.timeZone,
                    excluding: facts.identity, fallback: zone)
            } catch let error as CalendarError where Self.isPerCalendar(error) {
                incomplete = true
            }
        }
        if !freeBusyOnly.isEmpty {
            incomplete = true
            if grant.canReadAvailability {
                let periods = try await client.freeBusy(calendarIds: freeBusyOnly, in: window)
                busy += CalendarAvailability.busy(freeBusy: periods, invite: span)
            }
        }
        return CalendarAvailability.check(invite: span, against: busy, incomplete: incomplete)
    }

    /// The invitation's event in the user's calendars: the primary first,
    /// then the other chosen ones. Nil when Google has not put it on any.
    /// The record keeps Google's organizer and time, which decide whether
    /// the answer may be written there (`CalendarRSVPRoute.matches`).
    func locate(_ facts: CalendarInviteFacts, chosen: [CalendarSourceRecord],
                messageId: String, accountId: String,
                zone: TimeZone = .current, now: Date = Date()) async throws -> CalendarInviteEventRecord? {
        guard !facts.uid.isEmpty, facts.uid.utf8.count <= CalendarClient.maxUIDBytes else { return nil }
        var calendars = [("primary", String?.none)]
        calendars += chosen.filter { !$0.isPrimary && $0.canReadEvents && $0.calendarId != "primary" }
            .map { ($0.calendarId, $0.timeZone) }
        for (id, timeZone) in calendars {
            let found: [GCalendarEvent]
            do {
                found = try await client.events(calendarId: id, iCalUID: facts.uid)
            } catch let error as CalendarError where Self.isPerCalendar(error) {
                continue
            }
            // A series comes back as its master event; a single event as itself.
            if let event = found.first(where: { $0.recurringEventId == nil }) ?? found.first {
                return CalendarInviteEventRecord(
                    messageId: messageId, accountId: accountId, calendarId: id, event: event,
                    iCalUID: facts.uid, calendarTimeZone: event.start?.timeZone ?? timeZone,
                    fallback: zone, checkedAt: now)
            }
        }
        return nil
    }

    /// Writes the answer on the calendar when the route says so. Never
    /// throws: the caller sends the e-mail when `needsEmail`.
    func respond(_ response: CalendarResponse, facts: CalendarInviteFacts,
                 event: CalendarInviteEventRecord?) async -> CalendarRSVPOutcome {
        let route = CalendarRSVPRoute.route(for: facts, event: event, canWrite: grant.canWriteEvents)
        guard case .calendar(let calendarId, let eventId) = route else {
            return CalendarRSVPOutcome(route: route, calendarWritten: false, eventGone: false,
                                       calendarError: nil)
        }
        do {
            try await client.respond(calendarId: calendarId, eventId: eventId, response: response,
                                     selfEmail: event?.accountId ?? "")
            return CalendarRSVPOutcome(route: route, calendarWritten: true, eventGone: false,
                                       calendarError: nil)
        } catch let error as CalendarError {
            var gone = false
            if case .http(let code, _) = error { gone = code == 404 || code == 410 }
            return CalendarRSVPOutcome(route: route, calendarWritten: false, eventGone: gone,
                                       calendarError: error)
        } catch {
            let offline = TransientNetworkError.isTransient(error)
            return CalendarRSVPOutcome(route: route, calendarWritten: false, eventGone: false,
                                       calendarError: offline ? nil : .badResponse, offline: offline)
        }
    }

    /// Before an import: whether the primary calendar has the UID in any
    /// state, deleted included. Throws on any failure, so a failed lookup
    /// never leads to an import.
    func primaryHasEvent(_ facts: CalendarInviteFacts) async throws -> Bool {
        try await client.hasEvent(calendarId: "primary", iCalUID: facts.uid)
    }

    /// The user's answer on their copy of the event, notifying nobody.
    func updateCopy(_ event: CalendarInviteEventRecord, response: CalendarResponse) async throws {
        try await client.setOwnResponseQuietly(calendarId: event.calendarId, eventId: event.eventId,
                                               response: response, selfEmail: event.accountId)
    }

    /// "Add to calendar" on the primary calendar, with the account (its
    /// Google address, `accountId`) as the guest, answering `response`.
    func addToCalendar(_ facts: CalendarInviteFacts, response: CalendarResponse? = nil,
                       messageId: String, accountId: String, zone: TimeZone = .current,
                       now: Date = Date()) async throws -> CalendarInviteEventRecord {
        let event = try await client.importEvent(calendarId: "primary", facts: facts,
                                                 ownerEmail: accountId, response: response, zone: zone)
        return CalendarInviteEventRecord(messageId: messageId, accountId: accountId,
                                         calendarId: "primary", event: event, iCalUID: facts.uid,
                                         calendarTimeZone: event.start?.timeZone, fallback: zone,
                                         checkedAt: now)
    }

    /// Errors that concern one calendar (gone, no access to its events), not
    /// the account: the other calendars are still checked.
    static func isPerCalendar(_ error: CalendarError) -> Bool {
        guard case .http(let code, _) = error, !error.isAPINotEnabled else { return false }
        return code == 404 || code == 403
    }
}

/// The online meeting an invitation points to (Teams, Zoom, Google Meet,
/// Webex, ...), found as Gmail keeps it when it adds an invitation. All of
/// it is written by the sender: only a plain https link is kept, never
/// another scheme, credentials in the link or an unbounded value.
enum CalendarMeetingLink {
    /// Longest link kept, in bytes.
    static let maxLength = 2_048
    /// Characters of the invitation's description written to the calendar.
    static let maxDescriptionLength = 8_000
    /// Links read from a text before giving up.
    private static let maxScanned = 50

    /// Conferencing services whose link is taken from a description (the
    /// domain itself or any subdomain). A description holds many links
    /// (help pages, dial-in lists): only these name the meeting.
    static let conferencingDomains = [
        "teams.microsoft.com", "teams.live.com", "zoom.us", "zoomgov.com", "meet.google.com",
        "webex.com", "gotomeeting.com", "meet.goto.com", "whereby.com", "meet.jit.si",
        "chime.aws", "bluejeans.com",
    ]

    /// The first safe link, in this order: the meeting properties
    /// (`CalendarInvite.meetingLinkProperties`), then the first link in
    /// LOCATION, then in DESCRIPTION. `URL` (any page about the event, RFC
    /// 5545), LOCATION and DESCRIPTION count only with a link to a known
    /// conferencing service: a maps or help link is not the meeting.
    static func find(properties: [String: String], location: String, description: String) -> String? {
        for name in CalendarInvite.meetingLinkProperties {
            guard let raw = properties[name],
                  let link = https(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            if name == "URL", !isConferencing(link) { continue }
            return link
        }
        return firstURL(in: location, where: isConferencing)
            ?? firstURL(in: description, where: isConferencing)
    }

    /// `raw` when it is a plain https link: ASCII without spaces, quotes or
    /// angle brackets, no user or password before the host (a link that
    /// reads as one host and opens another), a dotted host name (not an IP
    /// address: its last label has a letter), bounded length. Punycode
    /// (`xn--`) hosts are kept as written, as Gmail shows them.
    static func https(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= maxLength,
              raw.lowercased().hasPrefix("https://"),
              raw.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && !forbidden.contains($0) }),
              let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil,
              let host = parts.host, isHostName(host) else { return nil }
        return raw
    }

    private static let forbidden = Set("<>\"'`\\^{}|".unicodeScalars)

    private static func isHostName(_ host: String) -> Bool {
        host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
            && host.unicodeScalars.allSatisfy { isASCIILetterOrDigit($0) || $0 == "." || $0 == "-" }
            && host.split(separator: ".").last?.unicodeScalars.contains {
                (0x61...0x7A).contains($0.value) || (0x41...0x5A).contains($0.value)
            } == true
    }

    private static func isASCIILetterOrDigit(_ u: Unicode.Scalar) -> Bool {
        (0x61...0x7A).contains(u.value) || (0x41...0x5A).contains(u.value) || (0x30...0x39).contains(u.value)
    }

    static func isConferencing(_ link: String) -> Bool {
        guard let host = URLComponents(string: link)?.host?.lowercased() else { return false }
        return conferencingDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The first safe https link in free text that `accept` takes. A link
    /// ends at white space, a quote or an angle bracket (Outlook writes
    /// `text<https://...>`); trailing punctuation is not part of it.
    static func firstURL(in text: String, where accept: (String) -> Bool = { _ in true }) -> String? {
        var searchStart = text.startIndex
        var scanned = 0
        while scanned < maxScanned,
              let found = text.range(of: "https://", options: .caseInsensitive,
                                     range: searchStart..<text.endIndex) {
            scanned += 1
            var end = found.upperBound
            while end < text.endIndex, !isLinkEnd(text[end]) { end = text.index(after: end) }
            var candidate = Substring(text[found.lowerBound..<end])
            while let last = candidate.last, ".,;:!?)]}".contains(last) { candidate = candidate.dropLast() }
            if let link = https(String(candidate)), accept(link) { return link }
            searchStart = end
        }
        return nil
    }

    private static func isLinkEnd(_ c: Character) -> Bool {
        c.isWhitespace || "<>\"'`".contains(c)
    }

    /// Outlook writes links as `text<https://…>`. Google Calendar reads the
    /// description as HTML, so that form would vanish once escaped as text:
    /// it becomes `text https://…`, which Calendar links by itself. Only a
    /// bracket around one http(s) link without spaces is unwrapped.
    static func unwrapOutlookLinks(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "<", let close = outlookLinkClose(text, after: i) {
                if let last = out.last, !last.isWhitespace { out.append(" ") }
                out += text[text.index(after: i)..<close]
                i = text.index(after: close)
            } else {
                out.append(text[i])
                i = text.index(after: i)
            }
        }
        return out
    }

    private static func outlookLinkClose(_ text: String, after open: String.Index) -> String.Index? {
        let start = text.index(after: open)
        let head = text[start...].prefix(8).lowercased()
        guard head.hasPrefix("https://") || head.hasPrefix("http://") else { return nil }
        var i = start
        var length = 0
        while i < text.endIndex, length <= maxLength {
            let c = text[i]
            if c == ">" { return i }
            if c.isWhitespace || c == "<" { return nil }
            length += 1
            i = text.index(after: i)
        }
        return nil
    }

    /// Text made safe for a field Google renders as HTML: no tag or entity
    /// of the sender's survives, so a link reads where it leads.
    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// A Google Meet link as the event's conference: the meeting code from
    /// the link, the entry point rebuilt from that code (the sender's link
    /// is not copied). Nil for any other link. Copies an existing meeting
    /// (`conferenceDataVersion=1`); never a `createRequest`.
    static func meetConference(_ link: String) -> [String: Any]? {
        guard let parts = URLComponents(string: link), parts.host?.lowercased() == "meet.google.com"
        else { return nil }
        let code = String(parts.path.dropFirst()).lowercased()
        let groups = code.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [3, 4, 3],
              code.unicodeScalars.allSatisfy({ (0x61...0x7A).contains($0.value) || $0 == "-" })
        else { return nil }
        return [
            "conferenceId": code,
            "conferenceSolution": ["key": ["type": "hangoutsMeet"]],
            "entryPoints": [["entryPointType": "video", "uri": "https://meet.google.com/\(code)",
                             "label": "meet.google.com/\(code)"]],
        ]
    }
}
