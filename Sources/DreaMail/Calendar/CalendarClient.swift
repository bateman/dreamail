import Foundation

// MARK: - Errors

enum CalendarError: LocalizedError, Equatable {
    /// The build has no Calendar integration (`CalendarFeatures`).
    case switchedOff
    /// The account has no Calendar grant, or not the one this call needs
    /// (the user unticked it, withdrew it, or Google revoked it).
    case notGranted(CalendarCapability?)
    /// The Calendar consent was given for another Google account.
    case wrongAccount
    /// Quota or rate limit (429, or 403 with a rate-limit reason).
    case rateLimited(retryAfter: TimeInterval?)
    /// The user is not among the event's attendees, so has no answer to set.
    case notAnAttendee
    /// The calendar already has an event with this UID, possibly deleted:
    /// nothing is imported over it (`CalendarClient.hasEvent`).
    case alreadyOnCalendar
    case keychainUnavailable(OSStatus)
    /// Any other HTTP failure: the status and Google's reason token, never
    /// the body (it can repeat event titles and addresses).
    case http(Int, reason: String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .switchedOff: return CalendarFeatures.disabledMessage
        case .notGranted: return "Google Calendar is not connected for this account."
        case .wrongAccount:
            return "Calendar access was given for a different Google account. Try again and pick the same account."
        case .rateLimited: return "Google Calendar asked DreaMail to slow down. Try again shortly."
        case .notAnAttendee: return "You are not a guest of this event."
        case .alreadyOnCalendar:
            return "This event is already in Google Calendar, or was deleted from it. Nothing was added."
        case .keychainUnavailable(let status):
            return "DreaMail couldn't read the saved Calendar sign-in (Keychain error \(status))."
        case .http(403, let reason?) where Self.apiNotEnabledReasons.contains(reason):
            return "Google Calendar API is not enabled for this app's Google Cloud project."
        case .http(400, "participantIsNeitherOrganizerNorAttendee"?):
            return "Google Calendar did not accept this account as a guest of the event."
        case .http(let code, let reason):
            return "Google Calendar error \(code)" + (reason.map { " (\($0))" } ?? "")
        case .badResponse: return "Google Calendar sent a response DreaMail could not read."
        }
    }

    /// Google's reasons for a project where the Calendar API is switched off.
    static let apiNotEnabledReasons: Set<String> = ["accessNotConfigured", "SERVICE_DISABLED"]

    /// The app's Google Cloud project has the Calendar API switched off: an
    /// error for the whole account, never for one calendar.
    var isAPINotEnabled: Bool {
        if case .http(403, let reason?) = self { return Self.apiNotEnabledReasons.contains(reason) }
        return false
    }

    /// Maps a non-2xx response. Pure, for the hostless tests.
    static func classify(status: Int, body: Data, retryAfterHeader: String?) -> CalendarError {
        let reason = Self.reason(in: body)
        switch status {
        case 429:
            return .rateLimited(retryAfter: retryAfter(retryAfterHeader))
        case 403:
            if let reason, reason.lowercased().contains("ratelimitexceeded")
                || reason == "quotaExceeded" || reason == "dailyLimitExceeded" {
                return .rateLimited(retryAfter: retryAfter(retryAfterHeader))
            }
            if let reason, ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT",
                            "PERMISSION_DENIED"].contains(reason) {
                return .notGranted(nil)
            }
            return .http(403, reason: reason)
        default:
            return .http(status, reason: reason)
        }
    }

    /// `Retry-After` in seconds, or as an HTTP date (RFC 9110), as a delay
    /// from `now`. Nil when absent or unreadable.
    static func retryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw), seconds >= 0 { return seconds }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = f.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }

    /// Google's reason token (`errors[].reason`, `details[].reason` or
    /// `status`), only when it is a safe token (`DiagnosticLog.token`).
    static func reason(in body: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let err = object["error"] as? [String: Any] else { return nil }
        let items = (err["errors"] as? [[String: Any]] ?? []) + (err["details"] as? [[String: Any]] ?? [])
        return items.lazy.compactMap { ($0["reason"] as? String).flatMap(DiagnosticLog.token) }.first
            ?? (err["status"] as? String).flatMap(DiagnosticLog.token)
    }
}

// MARK: - Transport

/// The one network path to the Calendar API.
struct CalendarTransport: Sendable {
    var data: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// With `enabled` false every call throws `CalendarError.switchedOff`
    /// before `base` sees the request.
    static func gated(enabled: Bool, _ base: CalendarTransport) -> CalendarTransport {
        CalendarTransport { request in
            guard enabled else { throw CalendarError.switchedOff }
            return try await base.data(request)
        }
    }

    /// Google's shared ephemeral session: no disk cache, no cookies.
    /// Private: the only way to it is `live`, behind the switch.
    private static let session = CalendarTransport { try await GoogleHTTP.session.data(for: $0) }

    /// What the app uses: the session behind the build's switch.
    static let live = gated(enabled: CalendarFeatures.isEnabled, session)
}

// MARK: - Access tokens

/// The Calendar access token of one account, from its own refresh token
/// (`CalendarAuthorization.keychainKey`). Separate from `GmailClient`'s:
/// the two grants are independent.
actor CalendarTokenSource {
    typealias ReadRefreshToken = @Sendable (String) -> KeychainReadResult
    typealias Refresh = @Sendable (String) async throws -> (token: String, expiresIn: Int)

    private let accountId: String
    private let enabled: Bool
    private let readRefreshToken: ReadRefreshToken
    private let refresh: Refresh
    private var cache = AccessTokenCache()
    private let now: @Sendable () -> Date

    init(accountId: String,
         enabled: Bool = CalendarFeatures.isEnabled,
         readRefreshToken: @escaping ReadRefreshToken = { Keychain.read($0) },
         refresh: @escaping Refresh = { try await OAuthService.refreshAccessToken(refreshToken: $0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.accountId = accountId
        self.enabled = enabled
        self.readRefreshToken = readRefreshToken
        self.refresh = refresh
        self.now = now
    }

    /// Refuses with the switch off before the Keychain is read.
    func token() async throws -> String {
        guard enabled else { throw CalendarError.switchedOff }
        if let token = cache.token(now: now()) { return token }
        let generation = cache.generation
        let stored: String
        switch readRefreshToken(CalendarAuthorization.keychainKey(accountId: accountId)) {
        case .value(let value): stored = value
        case .notFound: throw CalendarError.notGranted(nil)
        case .unavailable(let status): throw CalendarError.keychainUnavailable(status)
        }
        let result: (token: String, expiresIn: Int)
        do {
            result = try await refresh(stored)
        } catch OAuthError.invalidGrant {
            // Revoked in the Google account, or expired: Calendar is no
            // longer connected; mail is not affected.
            throw CalendarError.notGranted(nil)
        }
        if cache.store(result.token, expiresIn: result.expiresIn, now: now(),
                       generation: generation) {
            return result.token
        }
        return try await token()
    }

    /// The server rejected the token (401).
    func expire() { cache.expire() }

    /// The grant changed (connected again, withdrawn, account removed).
    func invalidate() { cache.invalidate() }
}

// MARK: - Wire models (subset of Calendar API v3)

struct GCalendarListEntry: Decodable, Equatable, Sendable {
    let id: String
    let summary: String?
    let timeZone: String?
    let primary: Bool?
    /// "freeBusyReader" | "reader" | "writer" | "owner".
    let accessRole: String?
    /// The user's own name for the calendar, over `summary`.
    let summaryOverride: String?
    /// `#rrggbb`; supersede `colorId` (calendar palette).
    let backgroundColor: String?
    let foregroundColor: String?
    let colorId: String?
    /// Shown in Google Calendar's UI: the panel's default (DEC-112).
    let selected: Bool?
    /// A new event's notifications on this calendar (DEC-131).
    let defaultReminders: [GEventReminder]?

    init(id: String, summary: String?, timeZone: String?, primary: Bool?, accessRole: String?,
         summaryOverride: String? = nil, backgroundColor: String? = nil,
         foregroundColor: String? = nil, colorId: String? = nil, selected: Bool? = nil,
         defaultReminders: [GEventReminder]? = nil) {
        self.id = id
        self.summary = summary
        self.timeZone = timeZone
        self.primary = primary
        self.accessRole = accessRole
        self.summaryOverride = summaryOverride
        self.backgroundColor = backgroundColor
        self.foregroundColor = foregroundColor
        self.colorId = colorId
        self.selected = selected
        self.defaultReminders = defaultReminders
    }
}

/// colors.get: the calendar and event palettes, by `colorId`.
struct GColors: Decodable, Equatable, Sendable {
    struct Pair: Decodable, Equatable, Sendable {
        let background: String?
        let foreground: String?
    }
    let calendar: [String: Pair]?
    let event: [String: Pair]?
}

struct GCalendarList: Decodable, Sendable {
    let items: [GCalendarListEntry]?
    let nextPageToken: String?
}

struct GEventDateTime: Decodable, Equatable, Sendable {
    /// All-day events: `yyyy-MM-dd`, end exclusive.
    let date: String?
    /// Timed events: RFC 3339 with an offset.
    let dateTime: String?
    let timeZone: String?

    init(date: String? = nil, dateTime: String? = nil, timeZone: String? = nil) {
        self.date = date
        self.dateTime = dateTime
        self.timeZone = timeZone
    }
}

struct GEventAttendee: Decodable, Equatable, Sendable {
    let email: String?
    /// True on the attendee entry of the authenticated user (`self`).
    let isSelf: Bool?
    /// "needsAction" | "declined" | "tentative" | "accepted".
    let responseStatus: String?
    let displayName: String?
    let organizer: Bool?
    /// A room or other resource, not a person.
    let resource: Bool?

    init(email: String?, isSelf: Bool? = nil, responseStatus: String?, displayName: String? = nil,
         organizer: Bool? = nil, resource: Bool? = nil) {
        self.email = email
        self.isSelf = isSelf
        self.responseStatus = responseStatus
        self.displayName = displayName
        self.organizer = organizer
        self.resource = resource
    }

    private enum CodingKeys: String, CodingKey {
        case email, responseStatus, displayName, organizer, resource
        case isSelf = "self"
    }
}

/// An event's organizer or creator, as Google has it.
struct GEventOrganizer: Decodable, Equatable, Sendable {
    let email: String?
    /// True when it is the authenticated user.
    let isSelf: Bool?
    let displayName: String?

    init(email: String?, isSelf: Bool? = nil, displayName: String? = nil) {
        self.email = email
        self.isSelf = isSelf
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey {
        case email, displayName
        case isSelf = "self"
    }
}

/// One way into an event's conference (`conferenceData.entryPoints`).
struct GEntryPoint: Codable, Equatable, Sendable {
    /// "video" | "phone" | "sip" | "more".
    let entryPointType: String?
    let uri: String?
    let label: String?
}

struct GConferenceData: Decodable, Equatable, Sendable {
    /// A Meet link asked for at creation: Google makes it asynchronously.
    struct CreateRequest: Decodable, Equatable, Sendable {
        struct Status: Decodable, Equatable, Sendable {
            /// "pending" | "success" | "failure".
            let statusCode: String?
        }
        let status: Status?
    }
    let entryPoints: [GEntryPoint]?
    let createRequest: CreateRequest?

    init(entryPoints: [GEntryPoint]?, createRequest: CreateRequest? = nil) {
        self.entryPoints = entryPoints
        self.createRequest = createRequest
    }
}

/// An event's `reminders`: the calendar's (`useDefault`) or its own list.
struct GEventReminders: Decodable, Equatable, Sendable {
    let useDefault: Bool?
    let overrides: [GEventReminder]?
}

/// One notification: "popup" or "email", `minutes` before the start.
struct GEventReminder: Decodable, Equatable, Sendable {
    let method: String?
    let minutes: Int?
}

/// An event's `extendedProperties`; only the private ones are read.
struct GExtendedProperties: Decodable, Equatable, Sendable {
    let privateValues: [String: String]?

    private enum CodingKeys: String, CodingKey { case privateValues = "private" }
}

struct GCalendarEvent: Decodable, Equatable, Sendable {
    let id: String
    /// "confirmed" | "tentative" | "cancelled".
    let status: String?
    let summary: String?
    let iCalUID: String?
    let recurringEventId: String?
    let start: GEventDateTime?
    let end: GEventDateTime?
    /// "opaque" (default, busy) | "transparent" (free).
    let transparency: String?
    let attendees: [GEventAttendee]?
    /// As Google has it, not as the invitation's ICS claims.
    let organizer: GEventOrganizer?
    let location: String?
    let creator: GEventOrganizer?
    let privateCopy: Bool?
    let extendedProperties: GExtendedProperties?
    // Read by the side panel only (`CalendarClient.panelFields`).
    let description: String?
    let colorId: String?
    /// "default" | "birthday" | "focusTime" | "fromGmail" | "outOfOffice" |
    /// "workingLocation".
    let eventType: String?
    let htmlLink: String?
    let hangoutLink: String?
    let conferenceData: GConferenceData?
    let attendeesOmitted: Bool?
    let guestsCanSeeOtherGuests: Bool?
    // Read by the panel's edits (PR 3): the If-Match value and the
    // permission table (§10.4).
    let etag: String?
    /// Guests may change the event (default false).
    let guestsCanModify: Bool?
    /// Summary, description, location, start, end and recurrence are fixed.
    let locked: Bool?
    // Read by "This and following events" (PR 5, §10.5): the master's
    // lines, and the start an instance has in its series.
    let recurrence: [String]?
    let originalStartTime: GEventDateTime?
    // Read by the editor's Busy / Free, visibility and notifications
    // (DEC-131).
    /// "default" | "public" | "private" | "confidential".
    let visibility: String?
    let reminders: GEventReminders?

    init(id: String, status: String? = "confirmed", summary: String? = nil,
         iCalUID: String? = nil, recurringEventId: String? = nil,
         start: GEventDateTime?, end: GEventDateTime?, transparency: String? = nil,
         attendees: [GEventAttendee]? = nil, organizer: GEventOrganizer? = nil,
         location: String? = nil) {
        self.id = id
        self.status = status
        self.summary = summary
        self.iCalUID = iCalUID
        self.recurringEventId = recurringEventId
        self.start = start
        self.end = end
        self.transparency = transparency
        self.attendees = attendees
        self.organizer = organizer
        self.location = location
        self.creator = nil
        self.privateCopy = nil
        self.extendedProperties = nil
        self.description = nil
        self.colorId = nil
        self.eventType = nil
        self.htmlLink = nil
        self.hangoutLink = nil
        self.conferenceData = nil
        self.attendeesOmitted = nil
        self.guestsCanSeeOtherGuests = nil
        self.etag = nil
        self.guestsCanModify = nil
        self.locked = nil
        self.recurrence = nil
        self.originalStartTime = nil
        self.visibility = nil
        self.reminders = nil
    }

    /// Not the invitation Google delivered but a copy, for which Google
    /// does not answer the organizer: DreaMail's own from "Add to Google
    /// Calendar" (marked by `CalendarInvitePlan.importBody`), one the user
    /// created themselves (an earlier import without the mark, or any
    /// import), or a private copy.
    var isImportedCopy: Bool {
        extendedProperties?.privateValues?[CalendarInvitePlan.importedMarker] == "1"
            || creator?.isSelf == true || privateCopy == true
    }

    /// The authenticated user's own answer, when they are a guest.
    var selfResponse: String? {
        attendees?.first { $0.isSelf == true }?.responseStatus
    }
}

struct GEventList: Decodable, Sendable {
    let items: [GCalendarEvent]?
    let nextPageToken: String?
    /// The calendar's time zone: what an all-day date means.
    let timeZone: String?
}

struct GFreeBusyResponse: Decodable, Sendable {
    struct Period: Decodable, Sendable { let start: String; let end: String }
    struct Calendar: Decodable, Sendable {
        struct Problem: Decodable, Sendable { let reason: String? }
        let busy: [Period]?
        let errors: [Problem]?
    }
    let calendars: [String: Calendar]?
}

/// The events of one calendar in a window, all pages read.
struct CalendarEventPage: Sendable {
    var events: [GCalendarEvent]
    var calendarTimeZone: String?
    /// The read stopped at its page cap: more events exist than were read.
    var truncated = false
}

/// A calendar's busy periods from freebusy.query.
struct CalendarFreeBusy: Equatable, Sendable {
    var calendarId: String
    var busy: [DateInterval]
    /// Google could not answer for this calendar (e.g. "notFound").
    var failed: Bool
}

/// The user's answer to an invitation, as the Calendar API spells it.
enum CalendarResponse: String, Sendable {
    case accepted, declined, tentative
}

// MARK: - Client

/// Thin client over the Calendar API v3 for one account. Every call checks
/// the grant first and fails with `notGranted` before any request when the
/// needed scope is missing.
actor CalendarClient {
    static let base = "https://www.googleapis.com/calendar/v3"
    /// Google's page size limit for events.list is 2500; 250 keeps pages
    /// small and is also calendarList's maximum.
    static let pageSize = 250
    /// A pathological server cannot keep a listing paging forever.
    static let maxPages = 200
    /// Availability reads one invitation's day(s): a calendar with more
    /// than this many pages there is read in part, and the result says so,
    /// rather than paging through thousands of events on opening a message.
    static let availabilityMaxPages = 4
    /// freebusy.query takes at most 50 calendars per request.
    static let freeBusyBatch = 50
    /// Longest invitation UID sent to Google, as `CalendarInvite` caps the
    /// lines it echoes. A longer one is not looked up.
    static let maxUIDBytes = CalendarInvite.Limits.maxEchoBytes

    private let grant: CalendarGrant
    private let transport: CalendarTransport
    private let tokens: CalendarTokenSource

    init(grant: CalendarGrant, tokens: CalendarTokenSource,
         transport: CalendarTransport = .live) {
        self.grant = grant
        self.tokens = tokens
        self.transport = transport
    }

    // MARK: Calendars

    func calendars() async throws -> [GCalendarListEntry] {
        try require(.calendarList)
        var all: [GCalendarListEntry] = []
        var pageToken: String?
        for _ in 0..<Self.maxPages {
            var query = ["maxResults": String(Self.pageSize)]
            query["pageToken"] = pageToken
            let page: GCalendarList = try await get("/users/me/calendarList", query: query)
            all += page.items ?? []
            guard let next = page.nextPageToken, !next.isEmpty else { return all }
            pageToken = next
        }
        throw CalendarError.badResponse
    }

    // MARK: Events

    /// Events overlapping `interval`, recurring ones expanded into
    /// instances by Google (`singleEvents`).
    func events(calendarId: String, in interval: DateInterval) async throws -> CalendarEventPage {
        try require(.events)
        return try await pagedEvents(calendarId: calendarId, query: [
            "singleEvents": "true",
            "timeMin": Self.rfc3339(interval.start),
            "timeMax": Self.rfc3339(interval.end),
        ], maxPages: Self.availabilityMaxPages, truncate: true)
    }

    /// The side panel's window (§7.1 of the analysis): what the grid and the
    /// popover show, at most `panelMaxPages` pages; past that the window is
    /// read in part (`truncated`).
    func panelEvents(calendarId: String, in interval: DateInterval) async throws -> CalendarEventPage {
        try require(.events)
        return try await pagedEvents(calendarId: calendarId, query: [
            "singleEvents": "true",
            "timeMin": Self.rfc3339(interval.start),
            "timeMax": Self.rfc3339(interval.end),
            "fields": Self.panelFields,
            // Earliest first: a window cut at the page cap keeps the near days.
            "orderBy": "startTime",
        ], maxPages: Self.panelMaxPages, truncate: true)
    }

    static let panelMaxPages = 8
    static let panelFields = "nextPageToken,timeZone,items(\(eventFields))"
    /// One event as the panel keeps it; also what a write asks back, so the
    /// cache takes the written event without reading the window again.
    static let eventFields = "id,etag,status,summary,description,location,"
        + "colorId,eventType,htmlLink,hangoutLink,"
        + "conferenceData(createRequest(status),entryPoints(entryPointType,uri,label)),"
        + "start,end,recurringEventId,originalStartTime,recurrence,"
        + "guestsCanSeeOtherGuests,guestsCanModify,locked,privateCopy,"
        + "attendeesOmitted,organizer(email,self),"
        + "attendees(email,displayName,self,organizer,resource,responseStatus),"
        // Whether Google answers the organizer for this event at all
        // (`GCalendarEvent.isImportedCopy`): the panel's RSVP (PR 4).
        + "creator(self),extendedProperties(private),"
        // The editor's Busy / Free, visibility and notifications (DEC-131).
        + "transparency,visibility,reminders"

    /// colors.get: the palettes `colorId` refers to. Google accepts
    /// `calendar.calendarlist.readonly` or `calendar.events.freebusy` for it,
    /// not `calendar.events` alone.
    func colors() async throws -> GColors {
        guard grant.canListCalendars || grant.canReadAvailability else {
            throw CalendarError.notGranted(.calendarList)
        }
        return try await get("/colors", query: [:])
    }

    /// `truncate`: at `maxPages`, return what was read (`truncated`) rather
    /// than fail.
    private func pagedEvents(calendarId: String, query base: [String: String],
                             maxPages: Int = CalendarClient.maxPages, truncate: Bool = false,
                             instancesOf seriesId: String? = nil) async throws -> CalendarEventPage {
        var result = CalendarEventPage(events: [])
        var pageToken: String?
        let path = seriesId.map { Self.eventPath(calendarId, $0) + "/instances" }
            ?? "/calendars/\(Self.pathSegment(calendarId))/events"
        for _ in 0..<maxPages {
            var query = base
            query["maxResults"] = String(Self.pageSize)
            query["pageToken"] = pageToken
            let page: GEventList = try await get(path, query: query)
            result.events += page.items ?? []
            result.calendarTimeZone = result.calendarTimeZone ?? page.timeZone
            guard let next = page.nextPageToken, !next.isEmpty else { return result }
            pageToken = next
        }
        guard truncate else { throw CalendarError.badResponse }
        result.truncated = true
        return result
    }

    /// The events of one calendar with this iCalendar UID: the invitation's
    /// own event when Google put it on the calendar. Cancelled ones are
    /// left out. An empty or over-long UID is not sent.
    func events(calendarId: String, iCalUID: String) async throws -> [GCalendarEvent] {
        try require(.events)
        guard !iCalUID.isEmpty, iCalUID.utf8.count <= Self.maxUIDBytes else { return [] }
        let result = try await pagedEvents(calendarId: calendarId, query: ["iCalUID": iCalUID])
        return result.events.filter { $0.status != "cancelled" }
    }

    /// Whether the calendar holds any event with this UID, deleted ones
    /// included (`showDeleted`). Asked before an import, which must never
    /// land on a deleted event: `events.import` with its UID could bring it
    /// back with the sender's text. An empty or over-long UID counts as
    /// present, so nothing is imported under it.
    func hasEvent(calendarId: String, iCalUID: String) async throws -> Bool {
        try require(.events)
        guard !iCalUID.isEmpty, iCalUID.utf8.count <= Self.maxUIDBytes else { return true }
        let result = try await pagedEvents(calendarId: calendarId,
                                           query: ["iCalUID": iCalUID, "showDeleted": "true"])
        return !result.events.isEmpty
    }

    /// "Add to calendar" for an invitation Google did not put on the
    /// calendar: `events.import` keeps the invitation's UID, so the organizer's
    /// later updates match it, and lists the calendar's owner as a guest.
    /// Sends no notification. The body is `CalendarInvitePlan.importBody`.
    func importEvent(calendarId: String, facts: CalendarInviteFacts, ownerEmail: String,
                     response: CalendarResponse? = nil, zone: TimeZone) async throws -> GCalendarEvent {
        try require(.writeEvents)
        guard let body = CalendarInvitePlan.importBody(facts, ownerEmail: ownerEmail, response: response,
                                                       zone: zone) else {
            throw CalendarError.badResponse
        }
        let path = "/calendars/\(Self.pathSegment(calendarId))/events/import"
        guard body["conferenceData"] != nil else {
            return try Self.decode(GCalendarEvent.self, try await send("POST", path, jsonBody: body))
        }
        // A Google Meet link is copied as the event's conference, which
        // needs `conferenceDataVersion=1`. If Google refuses it (400 or
        // 403), the event is imported without it, the link in its place.
        do {
            let data = try await send("POST", path, query: ["conferenceDataVersion": "1"], jsonBody: body)
            return try Self.decode(GCalendarEvent.self, data)
        } catch CalendarError.http(let code, _) where code == 400 || code == 403 {
            guard let plain = CalendarInvitePlan.importBody(facts, ownerEmail: ownerEmail, response: response,
                                                            zone: zone, conference: false) else {
                throw CalendarError.badResponse
            }
            return try Self.decode(GCalendarEvent.self, try await send("POST", path, jsonBody: plain))
        }
    }

    // MARK: Panel writes (§10.3, §10.4)

    /// How Google tells guests about a write. Always sent: the insert page's
    /// stated default is inconsistent (§5).
    enum SendUpdates: String, Sendable {
        case all, none
    }

    /// events.insert of a JSON body (`CalendarEventBody.insert`, which sets
    /// the client-made `id`). `conference`: the body asks for a Meet link
    /// (`conferenceData.createRequest`), which needs `conferenceDataVersion=1`.
    func insertEvent(calendarId: String, body: Data, sendUpdates: SendUpdates,
                     conference: Bool) async throws -> GCalendarEvent {
        try require(.writeEvents)
        var query = ["sendUpdates": sendUpdates.rawValue, "fields": Self.eventFields]
        if conference { query["conferenceDataVersion"] = "1" }
        let data = try await send("POST", "/calendars/\(Self.pathSegment(calendarId))/events",
                                  query: query, rawBody: body)
        return try Self.decode(GCalendarEvent.self, data)
    }

    /// events.patch of a JSON body under the cached ETag: a change made
    /// elsewhere since fails with 412, never overwritten. `guests`: the
    /// guest list changed from `old` to `new`; Google's own attendee list is
    /// read first and the change merged into it (Calendar replaces arrays
    /// on patch), and a list whose ETag is not `etag` fails as a 412 too.
    func patchEvent(calendarId: String, eventId: String, etag: String, body: Data,
                    guests: (old: [String], new: [String])?, sendUpdates: SendUpdates,
                    conference: Bool) async throws -> GCalendarEvent {
        try require(.writeEvents)
        var payload = body
        if let guests {
            let read = try await send("GET", Self.eventPath(calendarId, eventId),
                                      query: ["fields": "attendees,etag"])
            guard let current = (try? JSONSerialization.jsonObject(with: read)) as? [String: Any],
                  var object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
                throw CalendarError.badResponse
            }
            guard current["etag"] as? String == etag else {
                throw CalendarError.http(412, reason: "etagChanged")
            }
            object["attendees"] = CalendarEventBody.mergedAttendees(
                current["attendees"] as? [[String: Any]] ?? [], oldGuests: guests.old, newGuests: guests.new)
            payload = try JSONSerialization.data(withJSONObject: object)
        }
        var query = ["sendUpdates": sendUpdates.rawValue, "fields": Self.eventFields]
        if conference { query["conferenceDataVersion"] = "1" }
        let data = try await send("PATCH", Self.eventPath(calendarId, eventId), query: query,
                                  headers: ["If-Match": etag], rawBody: payload)
        return try Self.decode(GCalendarEvent.self, data)
    }

    /// events.delete under the cached ETag.
    func deleteEvent(calendarId: String, eventId: String, etag: String,
                     sendUpdates: SendUpdates) async throws {
        try require(.writeEvents)
        _ = try await send("DELETE", Self.eventPath(calendarId, eventId),
                           query: ["sendUpdates": sendUpdates.rawValue], headers: ["If-Match": etag])
    }

    /// events.move to another calendar (`default` events only, §5), under
    /// the ETag as the other writes [A: Google documents If-Match for the
    /// resource, not this method by name].
    func moveEvent(calendarId: String, eventId: String, etag: String, destination: String,
                   sendUpdates: SendUpdates) async throws -> GCalendarEvent {
        try require(.writeEvents)
        let data = try await send("POST", Self.eventPath(calendarId, eventId) + "/move",
                                  query: ["destination": destination, "sendUpdates": sendUpdates.rawValue,
                                          "fields": Self.eventFields],
                                  headers: ["If-Match": etag])
        return try Self.decode(GCalendarEvent.self, data)
    }

    /// events.get of one event as the panel keeps it: a series' master
    /// before an "All events" write (its own ETag and times), or an
    /// instance whose cached ETag is checked first.
    func event(calendarId: String, eventId: String) async throws -> GCalendarEvent {
        try require(.events)
        return try await get(Self.eventPath(calendarId, eventId), query: ["fields": Self.eventFields])
    }

    /// events.get of the whole resource, as Google has it: the instance a
    /// "This and following" split copies into its new series (its
    /// description as HTML, reminders, guest settings, conference).
    /// Bytes, so no dictionary crosses out of this actor; never logged.
    func rawEvent(calendarId: String, eventId: String) async throws -> Data {
        try require(.events)
        return try await send("GET", Self.eventPath(calendarId, eventId))
    }

    /// events.instances of a series between two times, cancelled ones
    /// included when `showDeleted`: the deleted events and the changed
    /// ones a split has to carry or clear (§10.5). At most `maxPages` pages:
    /// past them the list is cut (`truncated`), never failed.
    func seriesInstances(calendarId: String, seriesId: String, in interval: DateInterval,
                         showDeleted: Bool) async throws -> CalendarEventPage {
        try require(.events)
        return try await pagedEvents(calendarId: calendarId, query: [
            "timeMin": Self.rfc3339(interval.start),
            "timeMax": Self.rfc3339(interval.end),
            "showDeleted": showDeleted ? "true" : "false",
            "fields": "nextPageToken,items(id,etag,status,start,originalStartTime,summary,location,"
                + "description,colorId)",
        ], maxPages: Self.panelMaxPages, truncate: true, instancesOf: seriesId)
    }

    private static func eventPath(_ calendarId: String, _ eventId: String) -> String {
        "/calendars/\(pathSegment(calendarId))/events/\(pathSegment(eventId))"
    }

    // MARK: Free/busy

    /// Busy periods per calendar, in requests of at most `freeBusyBatch`
    /// calendars.
    func freeBusy(calendarIds: [String], in interval: DateInterval) async throws -> [CalendarFreeBusy] {
        try require(.availability)
        var all: [CalendarFreeBusy] = []
        var start = 0
        while start < calendarIds.count {
            let batch = Array(calendarIds[start..<min(start + Self.freeBusyBatch, calendarIds.count)])
            all += try await queryFreeBusy(batch, in: interval)
            start += Self.freeBusyBatch
        }
        return all
    }

    private func queryFreeBusy(_ calendarIds: [String], in interval: DateInterval) async throws -> [CalendarFreeBusy] {
        let body: [String: Any] = [
            "timeMin": Self.rfc3339(interval.start),
            "timeMax": Self.rfc3339(interval.end),
            "items": calendarIds.map { ["id": $0] },
        ]
        let data = try await send("POST", "/freeBusy", jsonBody: body)
        let response = try Self.decode(GFreeBusyResponse.self, data)
        return calendarIds.map { id in
            let entry = response.calendars?[id]
            let busy = (entry?.busy ?? []).compactMap { period -> DateInterval? in
                guard let s = Self.parseDateTime(period.start),
                      let e = Self.parseDateTime(period.end), e >= s else { return nil }
                return DateInterval(start: s, end: e)
            }
            return CalendarFreeBusy(calendarId: id, busy: busy,
                                    failed: entry == nil || !(entry?.errors ?? []).isEmpty)
        }
    }

    // MARK: Answering an invitation

    /// Sets the user's own answer on an event in their primary calendar and
    /// lets Google notify the organizer (`sendUpdates=all`), as Gmail on the
    /// web does: this is the one answer the organizer gets, no iTIP e-mail
    /// goes (`CalendarRSVPRoute`). The attendees array is read and written
    /// back whole (Calendar replaces arrays on patch), changing only the
    /// user's `responseStatus`, under the read's ETag so a concurrent change
    /// is not overwritten (412 fails the write, the e-mail answers instead).
    /// `selfEmail` must be the `self` attendee: on another person's calendar
    /// `self` is that person. The user as organizer is refused: with
    /// `sendUpdates=all` the patch would mail every guest.
    ///
    /// A patch that got no HTTP answer (timeout, lost connection) may have
    /// been applied: the attendees are read once more, and if the answer is
    /// there it counts as written; otherwise the original error is thrown.
    func respond(calendarId: String, eventId: String, response: CalendarResponse,
                 selfEmail: String) async throws {
        try require(.writeEvents)
        let path = "/calendars/\(Self.pathSegment(calendarId))/events/\(Self.pathSegment(eventId))"
        let current = try await send("GET", path, query: ["fields": Self.answerFields])
        let etag = try Self.etagRefusingOwnEvent(current)
        let attendees = try Self.attendees(settingSelfResponse: response, in: current,
                                           selfEmail: selfEmail)
        do {
            _ = try await send("PATCH", path, query: ["sendUpdates": "all"],
                               headers: etag.map { ["If-Match": $0] } ?? [:],
                               jsonBody: ["attendees": attendees])
        } catch let error where !(error is CalendarError) {
            guard let again = try? await send("GET", path, query: ["fields": Self.answerFields]),
                  Self.selfResponse(in: again, selfEmail: selfEmail) == response.rawValue else {
                throw error
            }
        }
    }

    /// The user's own answer on an event that is the user's copy
    /// (`GCalendarEvent.isImportedCopy`), after the e-mail answered: only
    /// the user's `responseStatus` changes, with `sendUpdates=none`, so
    /// nobody is notified; the e-mail was the organizer's notice. Same read,
    /// ETag and own-event refusal as `respond`.
    func setOwnResponseQuietly(calendarId: String, eventId: String, response: CalendarResponse,
                               selfEmail: String) async throws {
        try require(.writeEvents)
        let path = "/calendars/\(Self.pathSegment(calendarId))/events/\(Self.pathSegment(eventId))"
        let current = try await send("GET", path, query: ["fields": Self.answerFields])
        let etag = try Self.etagRefusingOwnEvent(current)
        let attendees = try Self.attendees(settingSelfResponse: response, in: current,
                                           selfEmail: selfEmail)
        _ = try await send("PATCH", path, query: ["sendUpdates": "none"],
                           headers: etag.map { ["If-Match": $0] } ?? [:],
                           jsonBody: ["attendees": attendees])
    }

    static let answerFields = "attendees,etag,organizer"

    /// Pure: the event's ETag, after refusing an event the user organizes.
    static func etagRefusingOwnEvent(_ eventJSON: Data) throws -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: eventJSON)) as? [String: Any] else {
            throw CalendarError.badResponse
        }
        if ((object["organizer"] as? [String: Any])?["self"] as? Bool) == true {
            throw CalendarError.notAnAttendee
        }
        return object["etag"] as? String
    }

    /// Pure: the user's own `responseStatus` in `eventJSON`, nil when absent.
    static func selfResponse(in eventJSON: Data, selfEmail: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: eventJSON)) as? [String: Any],
              let attendees = object["attendees"] as? [[String: Any]],
              let mine = attendees.first(where: { isSelf($0, selfEmail) }) else { return nil }
        return mine["responseStatus"] as? String
    }

    /// Pure: the attendees of `eventJSON` with the user's own entry set to
    /// `response`. Throws `notAnAttendee` when no entry is the user's: the
    /// `self` entry, with the user's address.
    static func attendees(settingSelfResponse response: CalendarResponse,
                          in eventJSON: Data, selfEmail: String) throws -> [[String: Any]] {
        guard let object = (try? JSONSerialization.jsonObject(with: eventJSON)) as? [String: Any] else {
            throw CalendarError.badResponse
        }
        var attendees = object["attendees"] as? [[String: Any]] ?? []
        guard let index = attendees.firstIndex(where: { isSelf($0, selfEmail) }) else {
            throw CalendarError.notAnAttendee
        }
        attendees[index]["responseStatus"] = response.rawValue
        return attendees
    }

    private static func isSelf(_ attendee: [String: Any], _ selfEmail: String) -> Bool {
        guard (attendee["self"] as? Bool) == true, let email = attendee["email"] as? String,
              !selfEmail.isEmpty else { return false }
        return email.caseInsensitiveCompare(selfEmail) == .orderedSame
    }

    // MARK: Requests

    private func require(_ capability: CalendarCapability) throws {
        guard grant.allows(capability) else { throw CalendarError.notGranted(capability) }
    }

    private func get<T: Decodable>(_ path: String, query: [String: String]) async throws -> T {
        let data = try await send("GET", path, query: query)
        return try Self.decode(T.self, data)
    }

    private func send(_ method: String, _ path: String, query: [String: String] = [:],
                      headers: [String: String] = [:],
                      jsonBody: [String: Any]? = nil, rawBody: Data? = nil) async throws -> Data {
        var refreshedAfter401 = false
        while true {
            var request = URLRequest(url: try Self.url(path: path, query: query))
            request.httpMethod = method
            request.setValue("Bearer \(try await tokens.token())", forHTTPHeaderField: "Authorization")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let jsonBody {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
            } else if let rawBody {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = rawBody
            }
            let (data, response) = try await transport.data(request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            if status == 401, !refreshedAfter401 {
                await tokens.expire()
                refreshedAfter401 = true
                continue
            }
            if status == 401 { throw CalendarError.notGranted(nil) }
            throw CalendarError.classify(status: status, body: data,
                                         retryAfterHeader: http?.value(forHTTPHeaderField: "Retry-After"))
        }
    }

    // MARK: Encoding

    /// Calendar ids are addresses or `…#holiday@group.v.calendar.google.com`:
    /// `@` may stay, `#`, `/`, `?` and `%` must not.
    static func pathSegment(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~@")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func url(path: String, query: [String: String]) throws -> URL {
        guard var comps = URLComponents(string: base) else { throw CalendarError.badResponse }
        comps.percentEncodedPath += path
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // `+` is a space for Google's form decoding; RFC 3339 offsets
            // and page tokens can contain one.
            comps.percentEncodedQuery = comps.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = comps.url else { throw CalendarError.badResponse }
        return url
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CalendarError.badResponse
        }
    }

    static func rfc3339(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// RFC 3339 with or without fractional seconds.
    static func parseDateTime(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
