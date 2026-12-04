import Foundation
import GRDB

// The side panel's cache (§7.2 of `docs/calendar-side-panel-analysis.md`,
// DEC-110): the calendars of each account with the panel's own choice, and
// the events of the shown ones for today −7 / +30 days, replaced whole at
// each refresh. Both tables cascade from `account`; `CalendarStore.forget`
// (disconnect, account removal) and `purgeOrphans` delete them, and the
// database's `secure_delete` and WAL scrub overwrite what goes (DEC-019).
// Nothing here is read by the search index, Ask AI, MCP or notifications,
// and nothing logs (DEC-113).

/// One calendar of one account as the panel knows it.
struct CalendarPanelCalendarRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "calendarPanelCalendar"
    var accountId: String
    var calendarId: String
    /// `summaryOverride`, else `summary`, else the id.
    var name: String
    /// `#rrggbb`, Google's colour for the calendar.
    var colorHex: String
    var textHex: String?
    var accessRole: String?
    var timeZone: String?
    var isPrimary: Bool
    /// Google's `selected`: the default when the user has not chosen here.
    var googleSelected: Bool
    /// The user's choice in the panel; nil follows Google. Never written
    /// back to Google (DEC-112).
    var userShown: Bool?
    /// Order in Google's list.
    var position: Int
    /// Last successful read of its window: the staleness note.
    var refreshedAt: Date?
    // v87 (DEC-131).
    /// A new event's notifications here: JSON `[CalendarReminder]`.
    var defaultReminders: String? = nil

    var shown: Bool { userShown ?? googleSelected }

    /// Only busy periods can be read: the calendar is shared free/busy only.
    var isBusyOnly: Bool { accessRole == "freeBusyReader" }
}

/// One attendee as the popover lists them. Display-safe text only.
struct CalendarPanelAttendee: Codable, Equatable, Sendable {
    var email: String
    var name: String?
    /// "needsAction" | "declined" | "tentative" | "accepted".
    var response: String?
    var isOrganizer: Bool
    var isSelf: Bool
}

/// One event of the window. Text is display-safe and bounded.
struct CalendarPanelEventRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    static let databaseTableName = "calendarPanelEvent"
    var accountId: String
    var calendarId: String
    var eventId: String
    var startAt: Date
    var endAt: Date
    var isAllDay: Bool
    var title: String
    var location: String
    /// Plain text, never HTML (`CalendarPanelText.plain`).
    var details: String
    var organizerEmail: String?
    var organizerIsSelf: Bool
    /// JSON `[CalendarPanelAttendee]`, at most `CalendarPanelStore.maxAttendees`.
    var attendees: String
    var attendeesOmitted: Bool
    /// The organizer hides the guest list from guests.
    var guestsHidden: Bool
    var selfResponse: String?
    var colorId: String?
    /// The event's own colour if it has one, else its calendar's.
    var colorHex: String
    var textHex: String?
    var eventType: String?
    var recurringEventId: String?
    var hangoutLink: String?
    /// JSON `[GEntryPoint]`.
    var entryPoints: String
    var htmlLink: String?
    /// A busy period from freebusy.query: no title, no details.
    var busyOnly: Bool
    // v81, for the panel's edits (PR 3, §10.4).
    /// Google's ETag: every patch, move and delete sends it as `If-Match`.
    var etag: String? = nil
    var guestsCanModify: Bool = false
    /// Google fixed the event's text and times (`locked`).
    var locked: Bool = false
    /// A private copy of someone else's event (`privateCopy`).
    var privateCopy: Bool = false
    /// A Meet link asked for at creation: "pending" or "failure" until
    /// Google made it; nil otherwise.
    var conferenceStatus: String? = nil
    /// The event's own time zone (`start.timeZone`), shown in the editor.
    var timeZone: String? = nil
    /// The cached text is not Google's own (HTML removed, cut short,
    /// characters made safe): editing it here would send the cached copy
    /// back over Google's, so the editor leaves it alone.
    var titleLossy: Bool = false
    var locationLossy: Bool = false
    var detailsLossy: Bool = false
    // v82, for the panel's RSVP (PR 4).
    /// A copy Google answers nobody for (`GCalendarEvent.isImportedCopy`:
    /// DreaMail's own import, one the user created, a private copy): the
    /// answer goes by the invitation's e-mail instead (DEC-100).
    var importedCopy: Bool = false
    // v87, the editor's Busy / Free, visibility and notifications (DEC-131).
    /// "transparent" (Free) or nil (Busy, Google's default).
    var transparency: String? = nil
    /// Google's `visibility`; nil for the default.
    var visibility: String? = nil
    /// JSON `CalendarReminders`; nil for the calendar's own.
    var reminders: String? = nil
    /// The event's notifications are not all ones the editor writes back
    /// as they came (a method or time it does not know): left alone.
    var remindersLossy: Bool = false

    var attendeeList: [CalendarPanelAttendee] {
        (try? JSONDecoder().decode([CalendarPanelAttendee].self, from: Data(attendees.utf8))) ?? []
    }

    var entryPointList: [GEntryPoint] {
        (try? JSONDecoder().decode([GEntryPoint].self, from: Data(entryPoints.utf8))) ?? []
    }
}

/// A write the panel made, kept in memory for a short while so a refresh
/// does not undo it (`CalendarPanelStore.merged`, §7.1). Bounded and
/// short-lived (`CalendarIntegration.localWriteLifetime`), dropped on
/// disconnect.
struct CalendarPanelLocalWrite: Sendable {
    enum Change: Sendable {
        /// Created, changed, or moved into this calendar: the event as
        /// written, and the ETags of its versions before the write.
        case put(CalendarPanelEventRecord, older: Set<String>)
        /// Deleted, or moved to another calendar.
        case gone
        /// An "All events" delete: every instance of the series (`eventId`
        /// is the series' id).
        case seriesGone
    }

    struct Key: Hashable, Sendable {
        var accountId: String
        var calendarId: String
        var eventId: String
        var series = false
    }

    var key: Key
    var change: Change
    var at: Date

    /// A written event moved outside `window` counts as gone from it: it
    /// stays out of the cache (DEC-110), and its old copy does not come back.
    func within(_ window: DateInterval) -> CalendarPanelLocalWrite {
        guard case .put(let event, _) = change, event.startAt >= window.end || event.endAt < window.start
        else { return self }
        return CalendarPanelLocalWrite(key: key, change: .gone, at: at)
    }
}

/// A delete sent from the panel and not yet answered: its event (a whole
/// series' instances for "All events", those from it on for "This and
/// following") stays hidden meanwhile.
struct CalendarPanelPendingDelete: Identifiable, Sendable {
    let id = UUID()
    let record: CalendarPanelEventRecord
    var scope: CalendarRecurrenceScope = .thisEvent
    /// The account's generation when the user deleted: a disconnect or a
    /// removal since then and the delete is never sent.
    var generation = 0

    func hides(_ event: CalendarPanelEventRecord) -> Bool {
        guard event.accountId == record.accountId, event.calendarId == record.calendarId else { return false }
        if event.eventId == record.eventId { return true }
        guard scope != .thisEvent, let series = record.recurringEventId,
              event.recurringEventId == series else { return false }
        // "This and following": the instances from this one on.
        return scope == .allEvents || event.startAt >= record.startAt
    }
}

/// A delete waiting out its "Event deleted · Undo" notice, until
/// `deadline`.
struct CalendarPanelUndo: Sendable {
    let delete: CalendarPanelPendingDelete
    let send: CalendarClient.SendUpdates
    let deadline: Date
}

/// A write's failure for the panel's banner, with its account: a
/// disconnect or a removal drops it (`CalendarIntegration.forget`).
struct CalendarPanelNotice: Equatable, Sendable {
    var accountId: String
    var text: String
}

enum CalendarPanelStore {
    static let maxAttendees = 100
    /// As `CalendarInvitePlan.importBody`'s description.
    static let maxDetails = 8_000
    static let maxLine = 500
    static let busyTitle = "Busy"
    static let untitled = "(No title)"
    /// Days before and after today kept offline (DEC-110).
    static let daysBefore = 7
    static let daysAfter = 30

    static func createTables(_ db: Database) throws {
        try db.create(table: CalendarPanelCalendarRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("calendarId", .text).notNull()
            t.column("name", .text).notNull()
            t.column("colorHex", .text).notNull()
            t.column("textHex", .text)
            t.column("accessRole", .text)
            t.column("timeZone", .text)
            t.column("isPrimary", .boolean).notNull().defaults(to: false)
            t.column("googleSelected", .boolean).notNull().defaults(to: false)
            t.column("userShown", .boolean)
            t.column("position", .integer).notNull().defaults(to: 0)
            t.column("refreshedAt", .datetime)
            t.primaryKey(["accountId", "calendarId"])
        }
        try db.create(table: CalendarPanelEventRecord.databaseTableName) { t in
            t.column("accountId", .text).notNull()
                .references("account", onDelete: .cascade)
            t.column("calendarId", .text).notNull()
            t.column("eventId", .text).notNull()
            t.column("startAt", .datetime).notNull()
            t.column("endAt", .datetime).notNull()
            t.column("isAllDay", .boolean).notNull()
            t.column("title", .text).notNull()
            t.column("location", .text).notNull()
            t.column("details", .text).notNull()
            t.column("organizerEmail", .text)
            t.column("organizerIsSelf", .boolean).notNull()
            t.column("attendees", .text).notNull()
            t.column("attendeesOmitted", .boolean).notNull()
            t.column("guestsHidden", .boolean).notNull()
            t.column("selfResponse", .text)
            t.column("colorId", .text)
            t.column("colorHex", .text).notNull()
            t.column("textHex", .text)
            t.column("eventType", .text)
            t.column("recurringEventId", .text)
            t.column("hangoutLink", .text)
            t.column("entryPoints", .text).notNull()
            t.column("htmlLink", .text)
            t.column("busyOnly", .boolean).notNull()
            t.primaryKey(["accountId", "calendarId", "eventId"])
            // A calendar that goes takes its events with it.
            t.foreignKey(["accountId", "calendarId"],
                         references: CalendarPanelCalendarRecord.databaseTableName,
                         onDelete: .cascade)
        }
        try db.create(index: "calendarPanelEvent_time", on: CalendarPanelEventRecord.databaseTableName,
                      columns: ["startAt", "endAt"])
    }

    /// Migration v81: what editing needs (§7.2, left out of v80 on
    /// purpose). The cached events go, and their calendars count as never
    /// refreshed: every row read again has its ETag, so no write is sent
    /// without one, and the staleness note does not vouch for an empty grid.
    static func addEditColumns(_ db: Database) throws {
        try db.alter(table: CalendarPanelEventRecord.databaseTableName) { t in
            t.add(column: "etag", .text)
            t.add(column: "guestsCanModify", .boolean).notNull().defaults(to: false)
            t.add(column: "locked", .boolean).notNull().defaults(to: false)
            t.add(column: "privateCopy", .boolean).notNull().defaults(to: false)
            t.add(column: "conferenceStatus", .text)
            t.add(column: "timeZone", .text)
            t.add(column: "titleLossy", .boolean).notNull().defaults(to: false)
            t.add(column: "locationLossy", .boolean).notNull().defaults(to: false)
            t.add(column: "detailsLossy", .boolean).notNull().defaults(to: false)
        }
        try db.execute(sql: "DELETE FROM calendarPanelEvent")
        try db.execute(sql: "UPDATE calendarPanelCalendar SET refreshedAt = NULL")
    }

    /// Migration v82: whether an event is a copy Google answers nobody for
    /// (the panel's RSVP, PR 4). Emptied as v81 did, so every row read
    /// again has it.
    static func addAnswerColumns(_ db: Database) throws {
        try db.alter(table: CalendarPanelEventRecord.databaseTableName) { t in
            t.add(column: "importedCopy", .boolean).notNull().defaults(to: false)
        }
        try db.execute(sql: "DELETE FROM calendarPanelEvent")
        try db.execute(sql: "UPDATE calendarPanelCalendar SET refreshedAt = NULL")
    }

    /// Migration v87: the editor's Busy / Free, visibility and
    /// notifications (DEC-131), and each calendar's default notifications.
    /// Emptied as v81 did, so every row read again has them; the calendar
    /// list fills its column at its next read.
    static func addSettingsColumns(_ db: Database) throws {
        try db.alter(table: CalendarPanelEventRecord.databaseTableName) { t in
            t.add(column: "transparency", .text)
            t.add(column: "visibility", .text)
            t.add(column: "reminders", .text)
            t.add(column: "remindersLossy", .boolean).notNull().defaults(to: false)
        }
        try db.alter(table: CalendarPanelCalendarRecord.databaseTableName) { t in
            t.add(column: "defaultReminders", .text)
        }
        try db.execute(sql: "DELETE FROM calendarPanelEvent")
        try db.execute(sql: "UPDATE calendarPanelCalendar SET refreshedAt = NULL")
    }

    // MARK: Window

    /// Today −7 to +30 days in the display zone, whole days.
    static func window(around now: Date, calendar: Calendar) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -daysBefore, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: daysAfter + 1, to: today) ?? today
        return DateInterval(start: start, end: end)
    }

    // MARK: Writes

    /// The account still has its Calendar grant: a refresh that finishes
    /// after a disconnect (or an account removal) writes nothing back.
    private static func isConnected(_ db: Database, accountId: String) throws -> Bool {
        try CalendarGrantRecord.fetchOne(db, key: accountId) != nil
    }

    /// The calendar list read again: new calendars follow Google's
    /// `selected`, known ones keep the user's choice and their last refresh,
    /// calendars no longer listed go with their events.
    static func saveCalendarList(_ db: Database, accountId: String, entries: [GCalendarListEntry],
                                 palette: GColors?) throws {
        guard try isConnected(db, accountId: accountId) else { return }
        let existing = Dictionary(
            try CalendarPanelCalendarRecord.filter(Column("accountId") == accountId).fetchAll(db)
                .map { ($0.calendarId, $0) },
            uniquingKeysWith: { a, _ in a })
        let listed = Set(entries.map(\.id))
        for gone in existing.keys where !listed.contains(gone) {
            _ = try CalendarPanelCalendarRecord.deleteOne(db, key: ["accountId": accountId, "calendarId": gone])
        }
        var seen = Set<String>()
        for (index, entry) in entries.enumerated() where seen.insert(entry.id).inserted {
            let colours = CalendarPanelColors.calendar(entry, palette: palette)
            let name = [entry.summaryOverride, entry.summary]
                .compactMap { $0 }.first { !$0.isEmpty } ?? entry.id
            let old = existing[entry.id]
            try CalendarPanelCalendarRecord(
                accountId: accountId, calendarId: entry.id,
                name: CalendarInvite.displaySafe(name, limit: maxLine),
                colorHex: colours.background, textHex: colours.foreground,
                accessRole: entry.accessRole, timeZone: entry.timeZone,
                isPrimary: entry.primary ?? false, googleSelected: entry.selected ?? false,
                userShown: old?.userShown, position: index, refreshedAt: old?.refreshedAt,
                defaultReminders: CalendarReminders.cachedDefaults(entry.defaultReminders)
            ).save(db)
        }
    }

    /// The panel's choice for one calendar, kept on this Mac only. A
    /// calendar hidden here keeps no cached event (§7.2).
    static func setShown(_ db: Database, accountId: String, calendarId: String, shown: Bool) throws {
        try db.execute(sql: """
            UPDATE calendarPanelCalendar SET userShown = ? WHERE accountId = ? AND calendarId = ?
            """, arguments: [shown, accountId, calendarId])
        if !shown { try clearEvents(db, accountId: accountId, calendarId: calendarId) }
    }

    /// At each refresh: no cached event of a calendar that is not shown, no
    /// event details the current grant no longer allows (a reconnect with
    /// `calendar.events` unticked), no busy block without free/busy.
    static func prune(_ db: Database, accountId: String, canReadEvents: Bool,
                      canReadAvailability: Bool) throws {
        for calendar in try CalendarPanelCalendarRecord.filter(Column("accountId") == accountId).fetchAll(db)
        where !calendar.shown {
            try clearEvents(db, accountId: accountId, calendarId: calendar.calendarId)
        }
        if !canReadEvents {
            try db.execute(sql: "DELETE FROM calendarPanelEvent WHERE accountId = ? AND busyOnly = 0",
                           arguments: [accountId])
        }
        if !canReadAvailability {
            try db.execute(sql: "DELETE FROM calendarPanelEvent WHERE accountId = ? AND busyOnly = 1",
                           arguments: [accountId])
        }
    }

    /// One calendar's window, replaced whole: what Google no longer lists
    /// (deleted, moved, outside the window) goes without tombstones.
    /// `keeping`: the panel's own recent writes on this calendar, which the
    /// read may not show yet (`merged`).
    static func replaceWindow(_ db: Database, accountId: String, calendarId: String,
                              events: [CalendarPanelEventRecord], at date: Date,
                              keeping writes: [CalendarPanelLocalWrite] = []) throws {
        guard try isConnected(db, accountId: accountId),
              try CalendarPanelCalendarRecord.exists(
                  db, key: ["accountId": accountId, "calendarId": calendarId]) else { return }
        try clearEvents(db, accountId: accountId, calendarId: calendarId)
        for event in merged(events, keeping: writes)
        where event.accountId == accountId && event.calendarId == calendarId {
            try event.save(db)
        }
        try db.execute(sql: """
            UPDATE calendarPanelCalendar SET refreshedAt = ? WHERE accountId = ? AND calendarId = ?
            """, arguments: [date, accountId, calendarId])
    }

    /// A window as read, with the panel's own recent writes on top: a read
    /// that began before a write, or a list Google has not updated yet,
    /// neither brings back what was deleted or moved away, nor removes or
    /// rolls back what was created, changed or moved in. A read carrying a
    /// version newer than the write (another ETag than the ones before it)
    /// wins: Google changed the event since (a Meet link made, an edit on
    /// the web).
    static func merged(_ read: [CalendarPanelEventRecord],
                       keeping writes: [CalendarPanelLocalWrite]) -> [CalendarPanelEventRecord] {
        guard !writes.isEmpty else { return read }
        var gone = Set<String>(), goneSeries = Set<String>()
        var put: [String: (record: CalendarPanelEventRecord, older: Set<String>)] = [:]
        for write in writes {
            switch write.change {
            case .gone: gone.insert(write.key.eventId)
            case .seriesGone: goneSeries.insert(write.key.eventId)
            case .put(let record, let older): put[write.key.eventId] = (record, older)
            }
        }
        var out: [CalendarPanelEventRecord] = read.compactMap { event in
            if gone.contains(event.eventId) { return nil }
            if let series = event.recurringEventId, goneSeries.contains(series) { return nil }
            if let mine = put[event.eventId], let etag = event.etag, mine.older.contains(etag) { return mine.record }
            return event
        }
        let readIds = Set(read.map(\.eventId))
        out += put.values.map { $0.record }.filter { record in
            !readIds.contains(record.eventId) && !(record.recurringEventId.map(goneSeries.contains) ?? false)
        }
        return out
    }

    /// The cached instances of one series (an "All events" delete).
    static func deleteSeries(_ db: Database, accountId: String, calendarId: String, seriesId: String) throws {
        _ = try CalendarPanelEventRecord
            .filter(Column("accountId") == accountId && Column("calendarId") == calendarId
                && Column("recurringEventId") == seriesId)
            .deleteAll(db)
    }

    /// One event a write returned, put in the cache at once (§7.1: no
    /// window read after a write). Only for a connected account and a shown
    /// calendar, and only inside the cached window (DEC-110); an event that
    /// moved out of it leaves the cache.
    static func upsert(_ db: Database, _ event: CalendarPanelEventRecord, window: DateInterval) throws {
        guard try isConnected(db, accountId: event.accountId),
              let calendar = try CalendarPanelCalendarRecord.fetchOne(
                  db, key: ["accountId": event.accountId, "calendarId": event.calendarId]),
              calendar.shown else { return }
        guard event.startAt < window.end, event.endAt >= window.start else {
            try deleteEvent(db, accountId: event.accountId, calendarId: event.calendarId,
                            eventId: event.eventId)
            return
        }
        try event.save(db)
    }

    static func deleteEvent(_ db: Database, accountId: String, calendarId: String, eventId: String) throws {
        _ = try CalendarPanelEventRecord.deleteOne(
            db, key: ["accountId": accountId, "calendarId": calendarId, "eventId": eventId])
    }

    static func clearEvents(_ db: Database, accountId: String, calendarId: String) throws {
        _ = try CalendarPanelEventRecord
            .filter(Column("accountId") == accountId && Column("calendarId") == calendarId)
            .deleteAll(db)
    }

    /// Disconnect and account removal (`CalendarStore.forget`).
    static func forget(_ db: Database, accountId: String) throws {
        _ = try CalendarPanelEventRecord.filter(Column("accountId") == accountId).deleteAll(db)
        _ = try CalendarPanelCalendarRecord.filter(Column("accountId") == accountId).deleteAll(db)
    }

    static func purgeOrphans(_ db: Database) throws {
        // Events first: a calendar row they hang on may go in the second.
        try db.execute(sql: """
            DELETE FROM calendarPanelEvent
            WHERE accountId NOT IN (SELECT accountId FROM calendarGrant)
            """)
        try db.execute(sql: """
            DELETE FROM calendarPanelCalendar
            WHERE accountId NOT IN (SELECT accountId FROM calendarGrant)
            """)
    }

    // MARK: Reads

    static func calendars(_ db: Database) throws -> [CalendarPanelCalendarRecord] {
        try CalendarPanelCalendarRecord.order(Column("accountId"), Column("position")).fetchAll(db)
    }

    /// Cached events overlapping `interval` of the given calendars.
    static func events(_ db: Database, in interval: DateInterval,
                       calendars: [CalendarPanelCalendarRecord]) throws -> [CalendarPanelEventRecord] {
        guard !calendars.isEmpty else { return [] }
        let wanted = Set(calendars.map { CalendarKey(accountId: $0.accountId, calendarId: $0.calendarId) })
        return try CalendarPanelEventRecord
            .filter(Column("startAt") < interval.end && Column("endAt") >= interval.start)
            .order(Column("startAt"))
            .fetchAll(db)
            .filter { wanted.contains(CalendarKey(accountId: $0.accountId, calendarId: $0.calendarId)) }
    }

    struct CalendarKey: Hashable, Sendable {
        var accountId: String
        var calendarId: String
    }

    // MARK: Mapping (pure)

    /// Google's event as the cache keeps it; nil for a cancelled one or one
    /// without a readable time. Every text is display-safe and bounded.
    static func record(_ event: GCalendarEvent, accountId: String, calendar: CalendarPanelCalendarRecord,
                       calendarTimeZone: String?, fallback: TimeZone,
                       palette: GColors?) -> CalendarPanelEventRecord? {
        guard event.status != "cancelled",
              let span = CalendarSpan.from(start: event.start, end: event.end,
                                           calendarTimeZone: calendarTimeZone ?? calendar.timeZone,
                                           fallback: fallback) else { return nil }
        let organizerIsSelf = event.organizer?.isSelf == true
        let hidden = event.guestsCanSeeOtherGuests == false && !organizerIsSelf
        let organizerEmail = event.organizer?.email?.lowercased()
        var attendees = (event.attendees ?? []).compactMap { a -> CalendarPanelAttendee? in
            guard let email = a.email, !email.isEmpty, a.resource != true else { return nil }
            if hidden, a.isSelf != true { return nil }
            return CalendarPanelAttendee(
                email: CalendarInvite.displaySafe(email, limit: maxLine),
                name: a.displayName.map { CalendarInvite.displaySafe($0, limit: maxLine) },
                response: a.responseStatus,
                isOrganizer: a.organizer == true || email.lowercased() == organizerEmail,
                isSelf: a.isSelf == true)
        }
        // Organizer first, then the order Google gives.
        attendees = attendees.filter(\.isOrganizer) + attendees.filter { !$0.isOrganizer }
        let colours = CalendarPanelColors.event(colorId: event.colorId,
                                                calendar: (calendar.colorHex, calendar.textHex),
                                                palette: palette)
        let points = (event.conferenceData?.entryPoints ?? []).prefix(10).map {
            GEntryPoint(entryPointType: $0.entryPointType,
                        uri: $0.uri.map { CalendarInvite.displaySafe($0, limit: maxLine) },
                        label: $0.label.map { CalendarInvite.displaySafe($0, limit: maxLine) })
        }
        let title = CalendarInvite.displaySafe(event.summary ?? "", limit: maxLine)
        let location = CalendarInvite.displaySafe(event.location ?? "", limit: maxLine)
        let details = CalendarPanelText.plain(event.description ?? "")
        let reminders = CalendarReminders(google: event.reminders)
        return CalendarPanelEventRecord(
            accountId: accountId, calendarId: calendar.calendarId, eventId: event.id,
            startAt: span.start, endAt: span.end, isAllDay: span.isAllDay,
            title: title.isEmpty ? untitled : title,
            location: location,
            details: details,
            organizerEmail: event.organizer?.email.map { CalendarInvite.displaySafe($0, limit: maxLine) },
            organizerIsSelf: organizerIsSelf,
            attendees: json(Array(attendees.prefix(maxAttendees))),
            attendeesOmitted: event.attendeesOmitted == true || attendees.count > maxAttendees,
            guestsHidden: hidden,
            selfResponse: event.selfResponse,
            colorId: event.colorId, colorHex: colours.background, textHex: colours.foreground,
            eventType: event.eventType, recurringEventId: event.recurringEventId,
            hangoutLink: event.hangoutLink.map { CalendarInvite.displaySafe($0, limit: maxLine) },
            entryPoints: json(Array(points)),
            htmlLink: event.htmlLink.map { CalendarInvite.displaySafe($0, limit: maxLine) },
            busyOnly: false,
            etag: event.etag.map { String($0.prefix(maxLine)) },
            guestsCanModify: event.guestsCanModify == true,
            locked: event.locked == true,
            privateCopy: event.privateCopy == true,
            conferenceStatus: event.conferenceData?.createRequest?.status?.statusCode
                .flatMap { ["pending", "failure"].contains($0) ? $0 : nil },
            timeZone: event.start?.timeZone.map { CalendarInvite.displaySafe($0, limit: 100) },
            titleLossy: title != (event.summary ?? ""),
            locationLossy: location != (event.location ?? ""),
            // A description typed here comes back HTML-escaped: not lossy.
            detailsLossy: details != (event.description ?? "")
                && CalendarEventBody.description(details) != (event.description ?? ""),
            importedCopy: event.isImportedCopy,
            transparency: event.transparency == "transparent" ? "transparent" : nil,
            visibility: event.visibility.flatMap { ["public", "private", "confidential"].contains($0) ? $0 : nil },
            reminders: reminders?.cached,
            remindersLossy: reminders == nil)
    }

    /// A busy period of a calendar whose events cannot be read.
    static func busyRecord(_ interval: DateInterval, index: Int, accountId: String,
                           calendar: CalendarPanelCalendarRecord) -> CalendarPanelEventRecord {
        CalendarPanelEventRecord(
            accountId: accountId, calendarId: calendar.calendarId, eventId: "busy-\(index)",
            startAt: interval.start, endAt: interval.end, isAllDay: false, title: busyTitle,
            location: "", details: "", organizerEmail: nil, organizerIsSelf: false, attendees: "[]", attendeesOmitted: false, guestsHidden: false,
            selfResponse: nil, colorId: nil, colorHex: CalendarPanelColors.busyHex, textHex: nil,
            eventType: nil, recurringEventId: nil, hangoutLink: nil, entryPoints: "[]", htmlLink: nil,
            busyOnly: true)
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

// MARK: - Colours

/// Google's colours, as the owner asked (DEC-109): an event's `colorId`
/// from the event palette, else its calendar's `backgroundColor` and
/// `foregroundColor` (which supersede the calendar's `colorId`). Same in
/// light and dark mode. Only valid `#rrggbb` values are kept.
enum CalendarPanelColors {
    /// Google Calendar's "Peacock", for a calendar without a colour.
    static let fallbackHex = "#039be5"
    static let busyHex = "#9e9e9e"

    static func calendar(_ entry: GCalendarListEntry,
                         palette: GColors?) -> (background: String, foreground: String?) {
        let fromPalette = entry.colorId.flatMap { palette?.calendar?[$0] }
        let background = LabelRGB.normalizedHex(entry.backgroundColor)
            ?? LabelRGB.normalizedHex(fromPalette?.background) ?? fallbackHex
        let foreground = LabelRGB.normalizedHex(entry.foregroundColor)
            ?? LabelRGB.normalizedHex(fromPalette?.foreground)
        return (background, foreground)
    }

    static func event(colorId: String?, calendar: (background: String, foreground: String?),
                      palette: GColors?) -> (background: String, foreground: String?) {
        if let pair = colorId.flatMap({ palette?.event?[$0] }),
           let background = LabelRGB.normalizedHex(pair.background) {
            return (background, LabelRGB.normalizedHex(pair.foreground))
        }
        return calendar
    }
}

// MARK: - Unified and single-account views

/// Which calendars the grid draws (DEC-109): in the unified view the shown
/// calendars of every account, a calendar seen by two accounts once, under
/// the account with the higher access (owner > writer > reader > free/busy;
/// a tie goes to the first account in the rail); in one account's view only
/// that account's shown calendars.
enum CalendarPanelMerge {
    static func rank(_ role: String?) -> Int {
        switch role {
        case "owner": return 5
        case "writer": return 4
        case "writerWithoutPrivateAccess": return 3
        case "reader": return 2
        case "freeBusyReader": return 1
        default: return 0
        }
    }

    /// `readsEvents`: the accounts whose grant reads event details (nil:
    /// all). Access counts as it is in effect: a calendar of an account that
    /// gets only busy periods ranks as free/busy whatever its role, so the
    /// unified view shows details whenever any account can read them.
    static func visible(_ calendars: [CalendarPanelCalendarRecord], accountOrder: [String],
                        scope: String?, readsEvents: Set<String>? = nil) -> [CalendarPanelCalendarRecord] {
        let shown = calendars.filter { $0.shown && accountOrder.contains($0.accountId) }
        if let scope { return shown.filter { $0.accountId == scope } }
        func order(_ id: String) -> Int { accountOrder.firstIndex(of: id) ?? Int.max }
        func rank(_ calendar: CalendarPanelCalendarRecord) -> Int {
            if let readsEvents, !readsEvents.contains(calendar.accountId) {
                return Self.rank("freeBusyReader")
            }
            return Self.rank(calendar.accessRole)
        }
        var best: [String: CalendarPanelCalendarRecord] = [:]
        for calendar in shown {
            guard let current = best[calendar.calendarId] else {
                best[calendar.calendarId] = calendar
                continue
            }
            let (a, b) = (rank(calendar), rank(current))
            if a > b || (a == b && order(calendar.accountId) < order(current.accountId)) {
                best[calendar.calendarId] = calendar
            }
        }
        return shown.filter { best[$0.calendarId] == $0 }
    }
}

// MARK: - Staleness

/// The header's note (§3.3): "Updated 10:42" when the oldest account's last
/// refresh is older than two polling periods, "Offline · events as of
/// 10:42" offline. The tooltip names each account.
enum CalendarPanelStaleness {
    static func note(refreshed: [(accountId: String, at: Date?)], offline: Bool, now: Date,
                     time: (Date) -> String) -> (text: String, help: String)? {
        guard !refreshed.isEmpty else { return offline ? ("Offline", "") : nil }
        let help = refreshed.map { entry in
            "\(entry.accountId): " + (entry.at.map { "updated \(time($0))" } ?? "not updated yet")
        }.joined(separator: "\n")
        let known = refreshed.compactMap(\.at)
        let oldest = known.count == refreshed.count ? known.min() : nil
        if offline {
            return (oldest.map { "Offline · events as of \(time($0))" } ?? "Offline", help)
        }
        guard let oldest else { return nil }
        guard now.timeIntervalSince(oldest) > 2 * CalendarPanelPolling.period else { return nil }
        return ("Updated \(time(oldest))", help)
    }
}

// MARK: - Polling and backoff

/// Every 5 minutes ±25 % while the panel is open (Google's advice to vary
/// schedules), and a truncated exponential backoff after a rate limit.
enum CalendarPanelPolling {
    static let period: TimeInterval = 5 * 60
    static let maxBackoff: TimeInterval = 64

    /// `fraction` in −1…1 (random in the app).
    static func nextDelay(fraction: Double) -> TimeInterval {
        period * (1 + 0.25 * min(max(fraction, -1), 1))
    }

    /// The pause after the `attempt`-th rate limit in a row (1, 2, …):
    /// Google's `Retry-After` when it sends one, else 2, 4, 8 … 64 s, plus
    /// up to a second of `jitter` (0…1).
    static func backoff(attempt: Int, retryAfter: TimeInterval?, jitter: Double) -> TimeInterval {
        if let retryAfter, retryAfter > 0 { return min(retryAfter, 3_600) }
        let base = min(pow(2, Double(min(max(attempt, 1), 10))), maxBackoff)
        return base + min(max(jitter, 0), 1)
    }
}

// MARK: - Text and links

/// Event descriptions come from whoever wrote the event (an invitation's
/// sender): shown as plain text only, never as HTML. A link keeps its real
/// address in view.
enum CalendarPanelText {
    static func plain(_ description: String) -> String {
        // Bounded before anything runs: a sender's huge description costs
        // little, and the one pass below is linear (no backtracking regex).
        let bounded = String(description.unicodeScalars.prefix(4 * CalendarPanelStore.maxDetails))
        let text = bounded.contains("<") ? stripTags(bounded) : bounded
        return CalendarInvite.textSafe(decodeEntities(text), limit: CalendarPanelStore.maxDetails)
    }

    /// One pass over the scalars. `<a href="X">T</a>` → "T (X)", or X alone
    /// when T is X or empty; `<br>`, `</p>`, `</div>`, `</li>` → a line
    /// break; any other tag goes. A `<` with no `>` after it is text.
    static func stripTags(_ html: String) -> String {
        let chars = Array(html.unicodeScalars)
        // Where the next ">" is, from each position: one backward pass, so a
        // run of unclosed "<" never rescans the rest.
        var nextClose = [Int](repeating: -1, count: chars.count + 1)
        for i in stride(from: chars.count - 1, through: 0, by: -1) {
            let closer: Unicode.Scalar = ">"
            nextClose[i] = chars[i] == closer ? i : nextClose[i + 1]
        }
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(chars.count)
        var anchor: (href: String, labelStart: Int)?
        func emit(_ string: String) { out.append(contentsOf: string.unicodeScalars) }
        var i = 0
        while i < chars.count {
            let c: Unicode.Scalar = chars[i]
            // A tag starts with a letter or "/" ("1 < 2" is text).
            var opensTag = false
            if c == "<", i + 1 < chars.count {
                let after: Unicode.Scalar = chars[i + 1]
                opensTag = after == "/" || after.properties.isAlphabetic
            }
            guard opensTag, nextClose[i] >= 0 else {
                out.append(c)
                i += 1
                continue
            }
            let close = nextClose[i]
            let tag = String(String.UnicodeScalarView(chars[(i + 1)..<close]))
            i = close + 1
            let name = tag.prefix { !$0.isWhitespace && $0 != ">" }.lowercased()
            switch name {
            case "a":
                if let href = attribute("href", in: tag) {
                    anchor = (decodeEntities(href), out.count)
                }
            case "/a":
                guard let open = anchor else { break }
                anchor = nil
                // Only the label is copied: labels never overlap, so the
                // whole pass stays linear.
                let label = String(String.UnicodeScalarView(out[open.labelStart...]))
                let shown = decodeEntities(label).trimmingCharacters(in: .whitespaces)
                if shown.isEmpty || shown == open.href {
                    out.removeSubrange(open.labelStart...)
                    emit(open.href)
                } else {
                    emit(" (\(open.href))")
                }
            case "br", "br/", "/p", "/div", "/li":
                emit("\n")
            default:
                break
            }
        }
        return String(String.UnicodeScalarView(out))
    }

    /// An attribute's value in a tag's text, quoted or not. Linear.
    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = tag.range(of: name + "=", options: .caseInsensitive)
                ?? tag.range(of: name + " =", options: .caseInsensitive) else { return nil }
        var rest = tag[range.upperBound...].drop { $0 == " " }
        guard let first = rest.first else { return nil }
        if first == "\"" || first == "'" {
            rest = rest.dropFirst()
            return String(rest.prefix { $0 != first })
        }
        return String(rest.prefix { !$0.isWhitespace })
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                ("&apos;", "'"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: value, options: .caseInsensitive)
        }
        out = replace(#"&#(x?)([0-9A-Fa-f]{1,6});"#, in: out) { groups in
            let value = UInt32(groups[1], radix: groups[0].isEmpty ? 10 : 16)
            guard let value, let scalar = Unicode.Scalar(value) else { return "" }
            return String(Character(scalar))
        }
        // Last, so "&amp;lt;" stays "&lt;".
        return out.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    private static func replace(_ pattern: String, in text: String,
                                with make: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let groups = (1..<max(match.numberOfRanges, 1)).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            out += make(groups)
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

/// Which links the popover opens (§12): "Join" only for `https` on
/// `meet.google.com`; other video links as plain links (`https` only);
/// "Open in Google Calendar" only for Google's own `https` event page.
enum CalendarPanelLinks {
    static func meetJoin(hangoutLink: String?, entryPoints: [GEntryPoint]) -> URL? {
        let candidates = [hangoutLink] + entryPoints.filter { $0.entryPointType == "video" }.map(\.uri)
        return candidates.lazy.compactMap { $0.flatMap(https) }
            .first { $0.host?.lowercased() == "meet.google.com" }
    }

    /// A video link that is not Meet (Zoom, Teams…), shown as a plain link.
    static func otherVideo(entryPoints: [GEntryPoint]) -> URL? {
        entryPoints.filter { $0.entryPointType == "video" }.lazy.compactMap { $0.uri.flatMap(https) }
            .first { $0.host?.lowercased() != "meet.google.com" }
    }

    /// Phone entry points as text ("+1 555 0100", PIN in the label).
    static func phones(entryPoints: [GEntryPoint]) -> [String] {
        entryPoints.filter { $0.entryPointType == "phone" }.compactMap { point in
            let number = point.label ?? point.uri.map { $0.replacingOccurrences(of: "tel:", with: "") }
            return number?.isEmpty == false ? number : nil
        }
    }

    /// The event in Google Calendar on the web, in the right Google account
    /// of the browser (`authuser`). Nil unless it is Google's own page.
    static func googleCalendar(_ htmlLink: String?, accountId: String) -> URL? {
        guard let url = htmlLink.flatMap(https),
              let host = url.host?.lowercased(),
              host == "calendar.google.com" || host == "www.google.com",
              url.path.hasPrefix("/calendar"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "authuser" }
            + [URLQueryItem(name: "authuser", value: accountId)]
        return parts.url
    }

    private static func https(_ string: String) -> URL? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespaces)),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
