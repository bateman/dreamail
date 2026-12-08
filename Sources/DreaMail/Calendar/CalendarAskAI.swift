import Foundation

/// Ask AI's Google Calendar tools (DEC-171), as Gemini in Gmail: the model
/// proposes an event, the user sees it on the confirm card and adds it;
/// nothing is written before that click. Free/busy reads run freely.
///
/// Ask AI-only, like `send_draft`: an external MCP client never gets them.
/// Offered only with the Calendar switch on and an account whose grant
/// allows the call; otherwise the system prompt tells the model why.
/// Creation goes through the side panel's own write (`panelCreate`), so the
/// event lands in the panel's cache and follows its rules (writable
/// calendars only, the guests' invitations, a retry never a duplicate).
enum AskAICalendar {
    static let createToolName = "create_calendar_event"
    static let availabilityToolName = "check_calendar_availability"

    static let createTool = MCPTools.ToolDefinition(
        name: createToolName,
        description: """
            Propose a new event in the user's Google Calendar. DreaMail shows it to the user, \
            and adds it only if the user confirms. Times are wall-clock times in time_zone.
            """,
        inputSchema: MCPTools.objectSchema(
            properties: [
                "title": MCPTools.stringSchema(description: "Event title"),
                "start": MCPTools.stringSchema(
                    description: "Start: YYYY-MM-DDTHH:MM (local time in time_zone), or YYYY-MM-DD when all_day"),
                "end": MCPTools.stringSchema(
                    description: "End, same form as start. Timed events default to one hour; for all_day it is the last day (inclusive), default the start day"),
                "all_day": MCPTools.booleanSchema(description: "True for an all-day event"),
                "time_zone": MCPTools.stringSchema(
                    description: "IANA time zone, e.g. Europe/Rome. Default: the Mac's time zone"),
                "calendar": MCPTools.stringSchema(
                    description: "Name of the calendar, as the user calls it. Default: the account's primary calendar"),
                "account": MCPTools.stringSchema(description: "Account email whose calendar to use (optional)"),
                "location": MCPTools.stringSchema(description: "Place (optional)"),
                "description": MCPTools.stringSchema(description: "Notes, plain text (optional)"),
                "guests": MCPTools.arrayOfStringsSchema(
                    description: "Guest email addresses (optional). Google emails each one an invitation"),
            ],
            required: ["title", "start"]))

    static let availabilityTool = MCPTools.ToolDefinition(
        name: availabilityToolName,
        description: """
            Busy times in the user's Google Calendar between start and end (at most 31 days): \
            the calendars the user shows in DreaMail, as free/busy only (no event details).
            """,
        inputSchema: MCPTools.objectSchema(
            properties: [
                "start": MCPTools.stringSchema(description: "YYYY-MM-DDTHH:MM, local time in time_zone"),
                "end": MCPTools.stringSchema(description: "YYYY-MM-DDTHH:MM, local time in time_zone"),
                "time_zone": MCPTools.stringSchema(description: "IANA time zone. Default: the Mac's"),
                "account": MCPTools.stringSchema(description: "Account email (optional; default all connected)"),
            ],
            required: ["start", "end"]))

    // MARK: - Access

    /// Which Calendar tools the model gets, and a line for the system
    /// prompt saying what is missing.
    struct Access: Equatable {
        var canCreate = false
        var canCheck = false
        var note: String
    }

    /// `statuses`: one per account. `switchOn`: `CalendarFeatures.isEnabled`
    /// (the demo's integration is on whatever the switch says).
    static func access(switchOn: Bool, statuses: [CalendarAccountStatus]) -> Access {
        guard switchOn else {
            return Access(note: "Calendar tools are not available: this DreaMail build does not include Google Calendar.")
        }
        let grants = statuses.compactMap(\.grant)
        let canCreate = grants.contains { $0.canWriteEvents }
        let canCheck = grants.contains { $0.canReadAvailability }
        let reason: String
        if grants.isEmpty {
            reason = statuses.contains(.needsConsent)
                ? "Google Calendar must be connected again in Settings → Accounts."
                : "no account is connected to Google Calendar (Settings → Accounts → Connect Google Calendar)."
        } else {
            reason = "Google Calendar was connected without the permission this needs; reconnect it in Settings → Accounts and grant it."
        }
        let use = """
            Calendar: \(createToolName) proposes an event; the user confirms it on a card before \
            anything is written, so never say an event was added unless the tool result says so. \
            Use the calendar the user names. \(availabilityToolName) reads busy times.
            """
        switch (canCreate, canCheck) {
        case (true, true): return Access(canCreate: true, canCheck: true, note: use)
        case (true, false):
            return Access(canCreate: true, note: use + " Checking availability is not available: " + reason)
        case (false, true):
            return Access(canCheck: true, note: use + " Creating events is not available: " + reason)
        case (false, false):
            return Access(note: "Calendar tools are not available: " + reason
                          + " If the user asks for a calendar action, say so in one sentence.")
        }
    }

    // MARK: - Arguments → draft

    /// The event the arguments describe, on one of `writable` (already
    /// filtered to calendars the user can add to). Throws a sentence the
    /// model can act on.
    static func draft(argumentsJSON: String, writable: [CalendarPanelCalendarRecord],
                      preferredAccount: String?, accountOrder: [String],
                      displayZone: TimeZone) throws -> CalendarEventDraft {
        let args = try AskAITools.decodeArguments(argumentsJSON)
        guard let title = text(args, "title") else { throw MCPToolError("title is required") }
        guard let startText = text(args, "start") else { throw MCPToolError("start is required") }
        let calendar = try pickCalendar(name: text(args, "calendar"), account: text(args, "account"),
                                        writable: writable, preferredAccount: preferredAccount,
                                        accountOrder: accountOrder)
        // A bare time is the Mac's, as a new event in the panel (DEC-112).
        let zoneName = text(args, "time_zone") ?? displayZone.identifier
        guard let zone = TimeZone(identifier: zoneName) else {
            throw MCPToolError("time_zone \(zoneName) is not an IANA time zone")
        }
        let allDay: Bool
        if case .bool(let flag)? = args["all_day"] { allDay = flag } else { allDay = false }
        let start: Date, end: Date
        if allDay {
            // All-day days are midnights in the display zone (CalendarEventBody.time).
            var days = Calendar(identifier: .gregorian)
            days.timeZone = displayZone
            guard let first = day(startText, in: displayZone) else {
                throw MCPToolError("start must be YYYY-MM-DD for an all-day event")
            }
            let lastText = text(args, "end") ?? startText
            guard let last = day(lastText, in: displayZone) else {
                throw MCPToolError("end must be YYYY-MM-DD for an all-day event")
            }
            start = first
            end = days.date(byAdding: .day, value: 1, to: last) ?? last
        } else {
            guard let s = dateTime(startText, in: zone) else {
                throw MCPToolError("start must be YYYY-MM-DDTHH:MM")
            }
            start = s
            if let endText = text(args, "end") {
                guard let e = dateTime(endText, in: zone) else { throw MCPToolError("end must be YYYY-MM-DDTHH:MM") }
                end = e
            } else {
                end = s.addingTimeInterval(3_600)
            }
        }
        guard end > start else { throw MCPToolError("The event must end after it starts.") }
        var draft = CalendarEventDraft(accountId: calendar.accountId, calendarId: calendar.calendarId,
                                       start: start, end: end, timeZone: zone.identifier)
        draft.title = title
        draft.isAllDay = allDay
        draft.location = text(args, "location") ?? ""
        // Single-line fields in Google: a line break here could push the
        // guests below what the user reads on the card.
        for (field, value) in [("title", draft.title), ("location", draft.location)]
        where value.unicodeScalars.contains(where: {
            CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) {
            throw MCPToolError("\(field) must be one line, without control characters")
        }
        if draft.location.count > CalendarPanelStore.maxLine { throw MCPToolError("The location is too long.") }
        draft.details = text(args, "description") ?? ""
        draft.guests = strings(args, "guests")
        if let problem = CalendarEventBody.problem(draft) { throw MCPToolError(problem) }
        return draft
    }

    /// The calendar by name (exact, then a unique partial match), else the
    /// default one (DEC-109).
    static func pickCalendar(name: String?, account: String?, writable: [CalendarPanelCalendarRecord],
                             preferredAccount: String?, accountOrder: [String]) throws -> CalendarPanelCalendarRecord {
        var candidates = writable
        if let account {
            candidates = writable.filter { $0.accountId.caseInsensitiveCompare(account) == .orderedSame }
            guard !candidates.isEmpty else {
                throw MCPToolError("\(account) has no calendar you can add events to. " + listed(writable))
            }
        }
        guard let name else {
            guard let fallback = CalendarPanelNewEvent.defaultCalendar(
                candidates, preferredAccount: account ?? preferredAccount, accountOrder: accountOrder) else {
                throw MCPToolError("There is no calendar you can add events to.")
            }
            return fallback
        }
        func key(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let wanted = key(name)
        var matches = candidates.filter { key($0.name) == wanted }
        if matches.isEmpty { matches = candidates.filter { key($0.name).contains(wanted) } }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty {
            throw MCPToolError("No calendar you can add events to is named “\(name)”. " + listed(candidates))
        }
        throw MCPToolError("Several calendars match “\(name)”. Say which account or name. " + listed(matches))
    }

    private static func listed(_ calendars: [CalendarPanelCalendarRecord]) -> String {
        guard !calendars.isEmpty else { return "" }
        let names = calendars.prefix(20).map { "\($0.name) (\($0.accountId))" }
        return "Calendars you can add events to: \(names.joined(separator: ", "))."
    }

    // MARK: - Confirm card

    /// What the card shows: the whole event, the guests named (Google
    /// emails each one), the text fields in the reviewed body.
    /// `threadAddresses`: From/To/Cc of the open thread, nil without one;
    /// guests not among them are flagged, as `create_draft`'s recipients.
    static func confirmContent(_ draft: CalendarEventDraft, calendarName: String,
                               displayZone: TimeZone, threadAddresses: [String]? = nil) -> AskAITools.ConfirmContent {
        var summary = "Add “\(draft.title)” to the calendar \(calendarName) (\(draft.accountId)), "
            + when(draft, displayZone: displayZone) + "."
        if !draft.guests.isEmpty {
            summary += " Google emails an invitation to \(draft.guests.count) guest\(draft.guests.count == 1 ? "" : "s"): "
                + draft.guests.joined(separator: ", ") + "."
            let outside = threadAddresses.map {
                AskAITools.offThreadRecipients(sending: draft.guests, threadAddresses: $0)
            } ?? []
            if !outside.isEmpty {
                summary += " Warning: guest\(outside.count == 1 ? "" : "s") not on the thread: "
                    + outside.joined(separator: ", ") + "."
            }
        }
        var lines: [String] = []
        if !draft.location.isEmpty { lines.append("Location: \(draft.location)") }
        if !draft.guests.isEmpty { lines.append("Guests: \(draft.guests.joined(separator: ", "))") }
        if !draft.details.isEmpty { lines.append((lines.isEmpty ? "" : "\n") + draft.details) }
        return AskAITools.ConfirmContent(summary: summary,
                                         bodyPreview: lines.isEmpty ? nil : lines.joined(separator: "\n"),
                                         requiresExplicitClick: true)
    }

    /// "Wed 10 Dec 2026, 10:00–11:00 (Europe/Rome)" or "…, all day".
    static func when(_ draft: CalendarEventDraft, displayZone: TimeZone) -> String {
        if draft.isAllDay {
            var days = Calendar(identifier: .gregorian)
            days.timeZone = displayZone
            let last = days.date(byAdding: .day, value: -1, to: draft.end) ?? draft.start
            let first = format(draft.start, "EEE d MMM yyyy", displayZone)
            let lastDay = format(last, "EEE d MMM yyyy", displayZone)
            return (first == lastDay ? first : "\(first) – \(lastDay)") + ", all day"
        }
        let zone = TimeZone(identifier: draft.timeZone) ?? displayZone
        let day = format(draft.start, "EEE d MMM yyyy", zone)
        let endDay = format(draft.end, "EEE d MMM yyyy", zone)
        let span = day == endDay
            ? "\(day), \(format(draft.start, "HH:mm", zone))–\(format(draft.end, "HH:mm", zone))"
            : "\(day) \(format(draft.start, "HH:mm", zone)) – \(endDay) \(format(draft.end, "HH:mm", zone))"
        return span + " (\(zone.identifier))"
    }

    // MARK: - Free/busy

    /// The range the availability tool reads, in `zone` (or the arguments' own).
    static func availabilityRange(argumentsJSON: String, displayZone: TimeZone) throws -> (DateInterval, TimeZone, String?) {
        let args = try AskAITools.decodeArguments(argumentsJSON)
        let zoneName = text(args, "time_zone") ?? displayZone.identifier
        guard let zone = TimeZone(identifier: zoneName) else {
            throw MCPToolError("time_zone \(zoneName) is not an IANA time zone")
        }
        guard let s = text(args, "start").flatMap({ dateTime($0, in: zone) ?? day($0, in: zone) }),
              let e = text(args, "end").flatMap({ dateTime($0, in: zone) ?? day($0, in: zone) }) else {
            throw MCPToolError("start and end must be YYYY-MM-DDTHH:MM")
        }
        guard e > s else { throw MCPToolError("end must be after start") }
        // Calendar days, so a month across a DST change still fits.
        var days = Calendar(identifier: .gregorian)
        days.timeZone = zone
        guard let limit = days.date(byAdding: .day, value: 31, to: s), e <= limit else {
            throw MCPToolError("Ask for at most 31 days at a time.")
        }
        return (DateInterval(start: s, end: e), zone, text(args, "account"))
    }

    /// One line per calendar: its busy periods in `zone`, or "free".
    /// `unread`: accounts not checked (paused, no grant, no calendar shown).
    static func busyReport(_ rows: [(calendar: CalendarPanelCalendarRecord, busy: CalendarFreeBusy)],
                           unread: [String] = [], range: DateInterval, zone: TimeZone) -> String {
        let header = "Busy times from \(format(range.start, "EEE d MMM yyyy HH:mm", zone)) to "
            + "\(format(range.end, "EEE d MMM yyyy HH:mm", zone)) (\(zone.identifier)):"
        let lines = rows.map { row -> String in
            let name = "\(row.calendar.name) (\(row.calendar.accountId))"
            if row.busy.failed { return "- \(name): could not be read" }
            if row.busy.busy.isEmpty { return "- \(name): free" }
            var periods = row.busy.busy.prefix(maxBusyPeriods).map { period -> String in
                let sameDay = format(period.start, "yyyyMMdd", zone) == format(period.end, "yyyyMMdd", zone)
                return "\(format(period.start, "EEE d MMM HH:mm", zone))–"
                    + format(period.end, sameDay ? "HH:mm" : "EEE d MMM HH:mm", zone)
            }
            if row.busy.busy.count > maxBusyPeriods {
                periods.append("…and \(row.busy.busy.count - maxBusyPeriods) more")
            }
            return "- \(name): busy \(periods.joined(separator: ", "))"
        } + unread.map { "- \($0): could not be read" }
        return ([header] + (lines.isEmpty ? ["- No calendar to check."] : lines)).joined(separator: "\n")
    }

    static let maxBusyPeriods = 100

    // MARK: - Parsing

    /// `YYYY-MM-DDTHH:MM[:SS]` as wall-clock time in `zone`; a value with
    /// its own offset (`Z`, `+01:00`) keeps it.
    static func dateTime(_ s: String, in zone: TimeZone) -> Date? {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: s) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: s) { return date }
        }
        return nil
    }

    /// `YYYY-MM-DD` as the midnight that starts it in `zone`.
    static func day(_ s: String, in zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: s)
    }

    private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private static func text(_ args: [String: JSONValue], _ key: String) -> String? {
        guard case .string(let s)? = args[key] else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func strings(_ args: [String: JSONValue], _ key: String) -> [String] {
        guard case .array(let items)? = args[key] else { return [] }
        return items.compactMap {
            guard case .string(let s) = $0 else { return nil }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}

extension CalendarIntegration {
    /// The tools and prompt line for this turn. Reads each account's grant
    /// from the database once; no request.
    func askAIAccess(accountIds: [String], switchOn: Bool = CalendarFeatures.isEnabled) async -> AskAICalendar.Access {
        guard switchOn, deps.enabled else { return AskAICalendar.access(switchOn: false, statuses: []) }
        for id in accountIds { await loadIfNeeded(accountId: id) }
        return AskAICalendar.access(switchOn: true, statuses: accountIds.map { status(for: $0) })
    }

    /// The panel's calendars of the connected accounts; read from Google
    /// once when the panel never ran (its cache is empty for them).
    private func askAICalendars(accountIds: [String], zone: TimeZone) async -> [CalendarPanelCalendarRecord] {
        var calendars = await panelCalendars(accountIds: accountIds)
        let missing = accountIds.filter { id in
            status(for: id).isConnected && !calendars.contains { $0.accountId == id }
        }
        if !missing.isEmpty {
            var days = Calendar(identifier: .gregorian)
            days.timeZone = zone
            await panelRefresh(accountIds: missing, window: CalendarPanelStore.window(around: now(), calendar: days),
                               zone: zone)
            calendars = await panelCalendars(accountIds: accountIds)
        }
        return calendars
    }

    /// `create_calendar_event`: the arguments become an event, `confirm`
    /// shows it and answers the user's choice, and only a yes writes it.
    /// Returns the tool result's text and whether it is an error.
    func askAICreateEvent(argumentsJSON: String, accountIds: [String], preferredAccount: String?,
                          threadAddresses: [String]? = nil, zone: TimeZone = .current,
                          confirm: (AskAITools.ConfirmContent) async -> Bool) async -> (text: String, isError: Bool) {
        guard deps.enabled else { return (CalendarFeatures.disabledMessage, true) }
        let calendars = await askAICalendars(accountIds: accountIds, zone: zone)
        let writable = panelWritableCalendars(calendars)
        let draft: CalendarEventDraft
        do {
            draft = try AskAICalendar.draft(argumentsJSON: argumentsJSON, writable: writable,
                                            preferredAccount: preferredAccount, accountOrder: accountIds,
                                            displayZone: zone)
        } catch {
            return (error.localizedDescription, true)
        }
        let name = writable.first { $0.accountId == draft.accountId && $0.calendarId == draft.calendarId }?.name
            ?? draft.calendarId
        let content = AskAICalendar.confirmContent(draft, calendarName: name, displayZone: zone,
                                                   threadAddresses: threadAddresses)
        guard await confirm(content) else { return ("The user declined this action.", true) }
        var days = Calendar(identifier: .gregorian)
        days.timeZone = zone
        let result = await panelCreate(draft, sendUpdates: .all, offline: false,
                                       window: CalendarPanelStore.window(around: now(), calendar: days), zone: zone)
        guard result.saved else { return (result.message ?? Self.notAllowedMessage, true) }
        var text = "Added “\(draft.title)” to the calendar \(name) (\(draft.accountId)), "
            + AskAICalendar.when(draft, displayZone: zone) + "."
        if let note = result.message { text += " " + note }
        return (text, false)
    }

    /// `check_calendar_availability`: free/busy of the calendars the panel
    /// shows, per connected account that may read it.
    func askAIAvailability(argumentsJSON: String, accountIds: [String],
                           zone: TimeZone = .current) async -> (text: String, isError: Bool) {
        guard deps.enabled else { return (CalendarFeatures.disabledMessage, true) }
        let parsed: (range: DateInterval, zone: TimeZone, account: String?)
        do {
            parsed = try AskAICalendar.availabilityRange(argumentsJSON: argumentsJSON, displayZone: zone)
        } catch {
            return (error.localizedDescription, true)
        }
        let (range, readZone, account) = parsed
        let ids = accountIds.filter { id in
            account.map { id.caseInsensitiveCompare($0) == .orderedSame } ?? true
        }
        let calendars = await askAICalendars(accountIds: ids, zone: zone)
        var rows: [(calendar: CalendarPanelCalendarRecord, busy: CalendarFreeBusy)] = []
        var unread: [String] = []
        for id in ids {
            let shown = calendars.filter { $0.accountId == id && $0.shown }
            guard let grant = status(for: id).grant, grant.canReadAvailability, !isPaused(id), !shown.isEmpty else {
                unread.append(id)
                continue
            }
            do {
                let periods = try await client(id, grant).freeBusy(calendarIds: shown.map(\.calendarId), in: range)
                for period in periods {
                    if let calendar = shown.first(where: { $0.calendarId == period.calendarId }) {
                        rows.append((calendar, period))
                    }
                }
            } catch {
                return (Self.message(for: error), true)
            }
        }
        return (AskAICalendar.busyReport(rows, unread: unread, range: range, zone: readZone), false)
    }
}
