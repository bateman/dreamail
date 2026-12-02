import Foundation
import GRDB

// The side panel's writes (PR 3 of `docs/calendar-side-panel-analysis.md`,
// §10.3 and §10.4): create, edit, move and delete single events, behind
// `DREAMAIL_CALENDAR`. Recurring events stay read-only here (PR 4 and 5).
//
// - Every patch, move and delete sends the cached ETag as `If-Match`: a
//   change made elsewhere fails with 412, the account is read again and the
//   panel says so; nothing is overwritten silently.
// - Guests are told only on the user's choice (`sendUpdates`), asked with
//   Gmail's prompt; colour changes and removing one's own copy tell nobody.
// - No write offline and no queue (DEC-110); no undo (§16).
// - `calendar.events`, already granted, covers every call: no new scope
//   (DEC-112).
// - Nothing logs; errors carry no response body (DEC-113).

/// Whether guests hear of a write (`sendUpdates`): the panel's name for it,
/// so the views need not name the client (only the Calendar folder does).
typealias CalendarSendUpdates = CalendarClient.SendUpdates

// MARK: - Draft

/// An event as the quick-create popover and the full editor hold it. Times
/// are absolute; an all-day event's `end` is the midnight after its last
/// day, as Google's exclusive end date.
struct CalendarEventDraft: Equatable, Sendable {
    var accountId: String
    var calendarId: String
    var title = ""
    var isAllDay = false
    var start: Date
    var end: Date
    var location = ""
    var details = ""
    /// Guests' addresses, the user's own entry left out.
    var guests: [String] = []
    /// A new Google Meet link (`conferenceData.createRequest`).
    var addMeet = false
    /// The event palette's key; nil is the calendar's colour.
    var colorId: String?
    /// A timed event's zone: the event's own when editing, else the
    /// display zone (the Mac's, DEC-112).
    var timeZone: String
    /// A new event's id, made here and sent with the insert: a retry after
    /// a timeout finds the event already there (409) instead of making a
    /// second one. Lower-case hex, within Google's base32hex (a–v, 0–9).
    var newEventId = CalendarEventDraft.makeEventId()

    init(accountId: String, calendarId: String, start: Date, end: Date, timeZone: String) {
        self.accountId = accountId
        self.calendarId = calendarId
        self.start = start
        self.end = end
        self.timeZone = timeZone
    }

    static func makeEventId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The start moved, the length kept: in whole days for an all-day event
    /// (a 23- or 25-hour day in between changes nothing), else in seconds.
    func movingStart(to newStart: Date, calendar: Calendar) -> CalendarEventDraft {
        var moved = self
        if isAllDay {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start),
                                               to: calendar.startOfDay(for: end)).day ?? 1
            moved.start = calendar.startOfDay(for: newStart)
            moved.end = calendar.date(byAdding: .day, value: max(days, 0), to: moved.start) ?? moved.start
        } else {
            moved.start = newStart
            moved.end = newStart.addingTimeInterval(max(end.timeIntervalSince(start), 0))
        }
        return moved
    }

    /// The cached event, as the editor opens it. An all-day event's days
    /// are read in its own zone (else its calendar's, `calendarZone`) and
    /// held as midnights in the display zone, where the editor shows them
    /// and the patch writes them: never a day off when the zones differ.
    init(_ record: CalendarPanelEventRecord, zone: TimeZone, calendarZone: String? = nil) {
        var start = record.startAt, end = record.endAt
        if record.isAllDay {
            let source = [record.timeZone, calendarZone].lazy.compactMap { $0 }
                .compactMap(TimeZone.init(identifier:)).first ?? zone
            start = Self.sameDay(record.startAt, from: source, to: zone)
            end = Self.sameDay(record.endAt, from: source, to: zone)
        }
        self.init(accountId: record.accountId, calendarId: record.calendarId, start: start,
                  end: end, timeZone: record.timeZone ?? calendarZone ?? zone.identifier)
        title = record.title == CalendarPanelStore.untitled ? "" : record.title
        isAllDay = record.isAllDay
        location = record.location
        details = record.details
        guests = record.attendeeList.filter { !$0.isSelf }.map(\.email)
        addMeet = false
        colorId = record.colorId
    }

    /// Midnight in `to` of the calendar day `date` falls on in `from`.
    static func sameDay(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        var target = Calendar(identifier: .gregorian)
        target.timeZone = to
        let day = source.dateComponents([.year, .month, .day], from: date)
        return target.date(from: day) ?? date
    }
}

// MARK: - Permission table (§10.4)

/// What the panel offers on one event. Refused actions are not hidden: the
/// popover shows them dimmed with `note`.
struct CalendarPanelPermissions: Equatable, Sendable {
    /// Title, time, all-day, place, description.
    var editFields = false
    var editGuests = false
    var addMeet = false
    var changeColor = false
    /// To another calendar of the same account (`events.move`).
    var move = false
    var delete = false
    /// Delete takes the event off the user's calendar only: the organizer
    /// is not notified (`sendUpdates=none`).
    var deleteRemovesOwnCopyOnly = false
    /// Why something is not offered; nil when everything is.
    var note: String?

    var canEdit: Bool { editFields || editGuests || changeColor || move }

    static let offlineNote = "You're offline. Events can be changed once DreaMail is back online."
    static let noWriteNote = "Google Calendar access for this account does not allow changes. "
        + "Reconnect in Settings to grant it."
    static let busyOnlyNote = "Only free/busy times are shared for this calendar."
    static let recurringNote = "Recurring events can't be changed here yet. Use Open in Google Calendar."
    static let readOnlyNote = "This calendar is read-only."
    static let specialTypeNote = "This kind of event can't be changed here."
    static let specialTypeDeleteNote = "This kind of event can only be deleted here."
    static let lockedNote = "This event is locked: only its colour can be changed."
    static let privateCopyNote = "This is a private copy: only its colour can be changed."
    static let guestNote = "Only the organizer can change this event."

    /// Writable for the panel: owner, writer, or writer without private
    /// access (§10.4). Readers (holidays, subscribed and shared read-only
    /// calendars) and free/busy calendars are not.
    static func isWritable(_ calendar: CalendarPanelCalendarRecord) -> Bool {
        CalendarPanelMerge.rank(calendar.accessRole) >= CalendarPanelMerge.rank("writerWithoutPrivateAccess")
    }

    /// Pure: the table of §10.4. `canWrite`: the account's grant has
    /// `calendar.events`.
    static func of(_ event: CalendarPanelEventRecord, calendar: CalendarPanelCalendarRecord?,
                   canWrite: Bool, offline: Bool) -> CalendarPanelPermissions {
        var p = CalendarPanelPermissions()
        guard !offline else { p.note = offlineNote; return p }
        guard canWrite else { p.note = noWriteNote; return p }
        guard !event.busyOnly, calendar?.isBusyOnly != true else { p.note = busyOnlyNote; return p }
        guard event.recurringEventId == nil else { p.note = recurringNote; return p }
        guard let calendar, isWritable(calendar) else { p.note = readOnlyNote; return p }
        let organizer = event.organizerIsSelf
        switch event.eventType ?? "default" {
        case "default":
            break
        case "focusTime" where organizer, "outOfOffice" where organizer:
            p.delete = true
            p.note = specialTypeDeleteNote
            return p
        default:
            p.note = specialTypeNote
            return p
        }
        p.changeColor = true
        p.delete = true
        p.deleteRemovesOwnCopyOnly = !organizer
        if event.locked || event.privateCopy {
            p.note = event.locked ? lockedNote : privateCopyNote
            return p
        }
        if organizer {
            p.editFields = true
            p.editGuests = true
            p.addMeet = true
            p.move = true
        } else if event.guestsCanModify {
            // As the organizer, except what only the organizer may set
            // (guest permissions, §5) and taking the event elsewhere.
            p.editFields = true
            p.editGuests = !event.guestsHidden
        } else {
            p.note = guestNote
        }
        return p
    }
}

// MARK: - Guest prompt

/// Gmail's question before a write that guests would hear about, and what
/// each answer sends. Wording [A]: Google Calendar's create prompt as
/// reported (androidauthority.com), the update and cancel prompts by the
/// same pattern; to be checked on C-122.
enum CalendarGuestPrompt: Equatable, Sendable {
    case invite, update, cancel
    /// A guest's delete: off their own calendar, nobody told.
    case removeOwnCopy

    var title: String {
        switch self {
        case .invite: return "Would you like to send invitation emails to Google Calendar guests?"
        case .update: return "Would you like to send update emails to existing Google Calendar guests?"
        case .cancel: return "Would you like to send cancellation emails to Google Calendar guests?"
        case .removeOwnCopy: return "Remove this event from your calendar? The organizer is not notified."
        }
    }

    var backLabel: String { self == .removeOwnCopy || self == .cancel ? "Cancel" : "Back to editing" }

    /// The only question with two ways forward.
    var asksSend: Bool { self != .removeOwnCopy }

    /// No guest, no question: `sendUpdates=none`.
    static func forCreate(_ draft: CalendarEventDraft) -> CalendarGuestPrompt? {
        draft.guests.isEmpty ? nil : .invite
    }

    /// Only changes guests see (time, title, place, description, guests, a
    /// Meet link), and only with guests before or after. Colour and calendar
    /// never ask.
    static func forUpdate(from old: CalendarEventDraft, to new: CalendarEventDraft,
                          hadHiddenGuests: Bool = false) -> CalendarGuestPrompt? {
        guard CalendarEventBody.guestsSeeChange(from: old, to: new) else { return nil }
        let anyGuest = !old.guests.isEmpty || !new.guests.isEmpty || hadHiddenGuests
        return anyGuest ? .update : nil
    }

    static func forDelete(_ event: CalendarPanelEventRecord,
                          permissions: CalendarPanelPermissions) -> CalendarGuestPrompt? {
        if permissions.deleteRemovesOwnCopyOnly { return .removeOwnCopy }
        return CalendarEventBody.hasGuests(event) ? .cancel : nil
    }
}

// MARK: - Request bodies (pure)

enum CalendarEventBody {
    /// Guests per event, as the panel caches them (§7.2).
    static let maxGuests = CalendarPanelStore.maxAttendees
    static let maxTitle = CalendarPanelStore.maxLine
    static let maxDescription = CalendarPanelStore.maxDetails

    static func hasGuests(_ event: CalendarPanelEventRecord) -> Bool {
        event.guestsHidden || event.attendeesOmitted || event.attendeeList.contains { !$0.isSelf }
    }

    /// The draft can be saved: a time span forward, guests that are
    /// addresses, nothing over Google's or the cache's bounds.
    static func problem(_ draft: CalendarEventDraft) -> String? {
        // Google takes an event that ends as it starts (a reminder).
        if draft.end < draft.start {
            return "The event must end after it starts."
        }
        if draft.guests.count > maxGuests { return "An event can have at most \(maxGuests) guests here." }
        if let bad = draft.guests.first(where: { !isAddress($0) }) { return "“\(bad)” is not an email address." }
        if draft.title.count > maxTitle { return "The title is too long." }
        if draft.details.count > maxDescription { return "The description is too long." }
        return nil
    }

    /// Guests typed as text: separated by commas, semicolons or spaces;
    /// "Name <a@example.com>" keeps the address. Lower-cased, each once.
    static func addresses(_ text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for part in text.components(separatedBy: CharacterSet(charactersIn: ",;\n")) {
            let tokens: [String]
            if let open = part.lastIndex(of: "<") {
                // "Name <address>": the address only.
                tokens = [String(part[part.index(after: open)...].prefix { $0 != ">" })]
            } else {
                tokens = part.components(separatedBy: .whitespaces)
            }
            for token in tokens {
                let address = token.trimmingCharacters(in: .whitespaces).lowercased()
                if !address.isEmpty, seen.insert(address).inserted { out.append(address) }
            }
        }
        return out
    }

    /// One `@`, a dotted domain, no space, control or angle bracket.
    static func isAddress(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."), s.count <= 254 else { return false }
        return s.unicodeScalars.allSatisfy {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
                && $0 != "<" && $0 != ">" && $0 != "," && $0 != "\""
        }
    }

    /// `yyyy-MM-dd` of `date` in `zone`.
    static func day(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// `start`/`end`. On a patch the other form is cleared (`clearing`), or
    /// Google would keep both a date and a time.
    static func time(_ date: Date, allDay: Bool, eventZone: String, displayZone: TimeZone,
                     clearing: Bool) -> [String: Any] {
        if allDay {
            var field: [String: Any] = ["date": day(date, in: displayZone)]
            if clearing { field["dateTime"] = NSNull() }
            return field
        }
        var field: [String: Any] = ["dateTime": CalendarClient.rfc3339(date), "timeZone": eventZone]
        if clearing { field["date"] = NSNull() }
        return field
    }

    /// A description the user typed: Calendar reads descriptions as HTML,
    /// so it is escaped (as `CalendarInvitePlan.importBody`); line breaks stay.
    static func description(_ text: String) -> String {
        CalendarMeetingLink.escapeHTML(text)
    }

    static func meetRequest(_ requestId: String) -> [String: Any] {
        ["createRequest": ["requestId": requestId, "conferenceSolutionKey": ["type": "hangoutsMeet"]]]
    }

    /// events.insert: the client-made id and the fields the user filled.
    static func insert(_ d: CalendarEventDraft, displayZone: TimeZone, requestId: String) -> [String: Any] {
        var body: [String: Any] = [
            "id": d.newEventId,
            "start": time(d.start, allDay: d.isAllDay, eventZone: d.timeZone, displayZone: displayZone,
                          clearing: false),
            "end": time(d.end, allDay: d.isAllDay, eventZone: d.timeZone, displayZone: displayZone,
                        clearing: false),
        ]
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { body["summary"] = title }
        let place = d.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !place.isEmpty { body["location"] = place }
        if !d.details.isEmpty { body["description"] = description(d.details) }
        if !d.guests.isEmpty { body["attendees"] = d.guests.map { ["email": $0] } }
        if let colorId = d.colorId { body["colorId"] = colorId }
        if d.addMeet { body["conferenceData"] = meetRequest(requestId) }
        return body
    }

    static func timeChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        old.isAllDay != new.isAllDay || old.start != new.start || old.end != new.end
    }

    static func fieldsChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        timeChanged(from: old, to: new) || trimmed(old.title) != trimmed(new.title)
            || trimmed(old.location) != trimmed(new.location) || old.details != new.details
    }

    static func guestsChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        Set(old.guests.map { $0.lowercased() }) != Set(new.guests.map { $0.lowercased() })
    }

    static func guestsSeeChange(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        fieldsChanged(from: old, to: new) || guestsChanged(from: old, to: new) || (new.addMeet && !old.addMeet)
    }

    /// events.patch: only what changed; guests apart (`mergedAttendees`).
    static func patch(from old: CalendarEventDraft, to new: CalendarEventDraft, displayZone: TimeZone,
                      requestId: String) -> [String: Any] {
        var body: [String: Any] = [:]
        if timeChanged(from: old, to: new) {
            let clearing = old.isAllDay != new.isAllDay
            body["start"] = time(new.start, allDay: new.isAllDay, eventZone: new.timeZone,
                                 displayZone: displayZone, clearing: clearing)
            body["end"] = time(new.end, allDay: new.isAllDay, eventZone: new.timeZone,
                               displayZone: displayZone, clearing: clearing)
        }
        if trimmed(old.title) != trimmed(new.title) { body["summary"] = trimmed(new.title) }
        if trimmed(old.location) != trimmed(new.location) { body["location"] = trimmed(new.location) }
        if old.details != new.details { body["description"] = description(new.details) }
        if old.colorId != new.colorId { body["colorId"] = new.colorId.map { $0 as Any } ?? NSNull() }
        if new.addMeet, !old.addMeet { body["conferenceData"] = meetRequest(requestId) }
        return body
    }

    /// Google's attendee entries, whole, minus the guests the user removed,
    /// plus the ones added: rooms, guests past the panel's cap and every
    /// answer stay as they are.
    static func mergedAttendees(_ current: [[String: Any]], oldGuests: [String],
                                newGuests: [String]) -> [[String: Any]] {
        let before = Set(oldGuests.map { $0.lowercased() })
        let after = Set(newGuests.map { $0.lowercased() })
        let removed = before.subtracting(after)
        let added = after.subtracting(before)
        var kept = current.filter { entry in
            guard let email = (entry["email"] as? String)?.lowercased() else { return true }
            return !removed.contains(email) || (entry["self"] as? Bool) == true
        }
        var present = Set(kept.compactMap { ($0["email"] as? String)?.lowercased() })
        for email in newGuests where added.contains(email.lowercased())
            && present.insert(email.lowercased()).inserted {
            kept.append(["email": email])
        }
        return kept
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Quick create (§10.3)

/// Where a new event goes and when, from a click or a drag on the grid.
enum CalendarPanelNewEvent {
    /// Google Calendar's default length [A]: not readable without
    /// `calendar.settings.readonly` (DEC-112).
    static let defaultLength: TimeInterval = 60 * 60

    /// A click (`fromY == toY`, give or take `clickSlop`) makes an hour
    /// from the half hour clicked; a drag makes its span in 15-minute steps.
    /// `y` is the grid's offset from the day's midnight (`CalendarDayLayout`).
    static func span(fromY: CGFloat, toY: CGFloat, day: DateInterval,
                     hourHeight: CGFloat = CalendarDayLayout.hourHeight) -> DateInterval {
        func seconds(_ y: CGFloat) -> TimeInterval {
            min(max(TimeInterval(y / hourHeight) * 3_600, 0), day.duration)
        }
        let a = seconds(min(fromY, toY)), b = seconds(max(fromY, toY))
        if abs(toY - fromY) < clickSlop {
            let start = min((a / 1_800).rounded(.down) * 1_800, max(day.duration - defaultLength, 0))
            return DateInterval(start: day.start.addingTimeInterval(start), duration: defaultLength)
        }
        let start = (a / 900).rounded(.down) * 900
        let end = min(max((b / 900).rounded(.up) * 900, start + 900), day.duration)
        return DateInterval(start: day.start.addingTimeInterval(start), end: day.start.addingTimeInterval(end))
    }

    static let clickSlop: CGFloat = 4

    /// The calendar a new event defaults to (DEC-109): the primary calendar
    /// of the account of the open conversation, else of the first account
    /// in the rail that has one writable, else the first writable calendar.
    static func defaultCalendar(_ writable: [CalendarPanelCalendarRecord], preferredAccount: String?,
                                accountOrder: [String]) -> CalendarPanelCalendarRecord? {
        let order = (preferredAccount.map { [$0] } ?? []) + accountOrder
        for account in order {
            if let primary = writable.first(where: { $0.accountId == account && $0.isPrimary }) { return primary }
        }
        return writable.first
    }
}

// MARK: - Writes

/// What a write did, for the panel's banner.
struct CalendarPanelWriteResult: Equatable, Sendable {
    /// Google took it (all of it, or the part `message` does not name).
    var saved: Bool
    /// One sentence without any response body, or nil.
    var message: String?

    static func refused(_ message: String) -> Self { Self(saved: false, message: message) }
}

extension CalendarIntegration {
    static let changedElsewhereMessage = "This event changed in Google Calendar. Check it and try again."
    static let goneMessage = "This event is no longer in Google Calendar."
    /// The request may have reached Google: never "nothing was changed".
    static let unconfirmedMessage = "Couldn't confirm the change. Check Google Calendar."
    static let meetFailedMessage = "The event was saved without a Google Meet link."
    static let notAllowedMessage = "This change isn't allowed for this event."
    static let lossyTextMessage = "This text has formatting or length DreaMail can't keep. "
        + "Change it in Google Calendar."

    /// Calendars a new event can go to: writable, of an account whose
    /// grant writes events (§10.3, grouped by account in the picker).
    func panelWritableCalendars(_ calendars: [CalendarPanelCalendarRecord]) -> [CalendarPanelCalendarRecord] {
        calendars.filter {
            CalendarPanelPermissions.isWritable($0) && status(for: $0.accountId).grant?.canWriteEvents == true
        }
    }

    /// The permission table for one event as it stands now.
    func panelPermissions(_ event: CalendarPanelEventRecord, calendars: [CalendarPanelCalendarRecord],
                          offline: Bool) -> CalendarPanelPermissions {
        let calendar = calendars.first { $0.accountId == event.accountId && $0.calendarId == event.calendarId }
        return CalendarPanelPermissions.of(event, calendar: calendar,
                                           canWrite: status(for: event.accountId).grant?.canWriteEvents == true,
                                           offline: offline)
    }

    /// Quick create and "More options" → Save. The draft's own event id
    /// makes a retry safe: Google answers 409 for an id it already has.
    func panelCreate(_ draft: CalendarEventDraft, sendUpdates: CalendarClient.SendUpdates, offline: Bool,
                     window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        let setup: WriteSetup
        do { setup = try await writeSetup(accountId: draft.accountId, offline: offline) } catch {
            return Self.refusal(error)
        }
        guard let calendar = await panelCalendar(draft.accountId, draft.calendarId),
              CalendarPanelPermissions.isWritable(calendar) else {
            return .refused(CalendarPanelPermissions.readOnlyNote)
        }
        if let problem = CalendarEventBody.problem(draft) { return .refused(problem) }
        let notify: CalendarClient.SendUpdates = draft.guests.isEmpty ? .none : sendUpdates
        var body = CalendarEventBody.insert(draft, displayZone: zone, requestId: UUID().uuidString)
        var message: String?
        do {
            let event: GCalendarEvent
            do {
                event = try await setup.client.insertEvent(calendarId: draft.calendarId, body: Self.json(body),
                                                           sendUpdates: notify, conference: draft.addMeet)
            } catch CalendarError.http(let code, _) where draft.addMeet && (code == 400 || code == 403) {
                // Google refused the Meet link: the event without it, as
                // "Add to Calendar" does (`CalendarClient.importEvent`).
                body["conferenceData"] = nil
                event = try await setup.client.insertEvent(calendarId: draft.calendarId, body: Self.json(body),
                                                           sendUpdates: notify, conference: false)
                message = Self.meetFailedMessage
            }
            let record = await cache(event, accountId: draft.accountId, calendar: calendar, zone: zone,
                                     window: window, started: setup.started)
            if record?.conferenceStatus == "failure" { message = Self.meetFailedMessage }
            return CalendarPanelWriteResult(saved: true, message: message)
        } catch CalendarError.http(409, _) {
            // A retry of a create that went: it is there already.
            await panelRefresh(accountId: draft.accountId, window: window, zone: zone)
            return CalendarPanelWriteResult(saved: true, message: nil)
        } catch {
            return await writeFailure(error, accountId: draft.accountId, window: window, zone: zone)
        }
    }

    /// The editor's Save on an existing event: a patch of what changed
    /// (guests merged into Google's own list by the client), then a move
    /// when the calendar changed, each under the ETag it was read with.
    func panelUpdate(_ event: CalendarPanelEventRecord, to draft: CalendarEventDraft,
                     sendUpdates: CalendarClient.SendUpdates, offline: Bool,
                     window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        let setup: WriteSetup
        do { setup = try await writeSetup(accountId: event.accountId, offline: offline) } catch {
            return Self.refusal(error)
        }
        let sourceCalendar = await panelCalendar(event.accountId, event.calendarId)
        let p = CalendarPanelPermissions.of(event, calendar: sourceCalendar,
                                            canWrite: setup.grant.canWriteEvents, offline: offline)
        let old = CalendarEventDraft(event, zone: zone, calendarZone: sourceCalendar?.timeZone)
        let moved = draft.calendarId != event.calendarId
        let fields = CalendarEventBody.fieldsChanged(from: old, to: draft)
        let guests = CalendarEventBody.guestsChanged(from: old, to: draft)
        let meet = draft.addMeet && !old.addMeet
        let refused = (fields && !p.editFields) || (guests && !p.editGuests) || (meet && !p.addMeet)
            || (old.colorId != draft.colorId && !p.changeColor) || (moved && !p.move)
            || draft.accountId != event.accountId
        if refused { return .refused(p.note ?? Self.notAllowedMessage) }
        // Never the cache's plain, shortened copy over Google's text.
        if (event.titleLossy && old.title != draft.title) || (event.locationLossy && old.location != draft.location)
            || (event.detailsLossy && old.details != draft.details) {
            return .refused(Self.lossyTextMessage)
        }
        var destination: CalendarPanelCalendarRecord?
        if moved {
            guard let target = await panelCalendar(event.accountId, draft.calendarId),
                  CalendarPanelPermissions.isWritable(target) else {
                return .refused(CalendarPanelPermissions.readOnlyNote)
            }
            destination = target
        }
        if let problem = CalendarEventBody.problem(draft) { return .refused(problem) }
        guard let etag = event.etag, let source = sourceCalendar else {
            await panelRefresh(accountId: event.accountId, window: window, zone: zone)
            return .refused(Self.changedElsewhereMessage)
        }
        let notify: CalendarClient.SendUpdates =
            CalendarGuestPrompt.forUpdate(from: old, to: draft, hadHiddenGuests: event.guestsHidden
                                              || event.attendeesOmitted) == nil ? .none : sendUpdates
        let body = CalendarEventBody.patch(from: old, to: draft, displayZone: zone, requestId: UUID().uuidString)
        var current = etag
        var patched = false
        if !body.isEmpty || guests {
            do {
                let written = try await setup.client.patchEvent(
                    calendarId: event.calendarId, eventId: event.eventId, etag: etag, body: Self.json(body),
                    guests: guests ? (old: old.guests, new: draft.guests) : nil,
                    sendUpdates: notify, conference: meet)
                patched = true
                current = written.etag ?? etag
                await cache(written, accountId: event.accountId, calendar: source, zone: zone,
                            window: window, started: setup.started)
            } catch {
                return await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                          event: event)
            }
        }
        guard let destination else { return CalendarPanelWriteResult(saved: true, message: nil) }
        do {
            let written = try await setup.client.moveEvent(calendarId: event.calendarId, eventId: event.eventId,
                                                           etag: current, destination: destination.calendarId,
                                                           sendUpdates: .none)
            await dropCached(event, started: setup.started, window: window, zone: zone)
            await cache(written, accountId: event.accountId, calendar: destination, zone: zone,
                        window: window, started: setup.started)
            return CalendarPanelWriteResult(saved: true, message: nil)
        } catch {
            let failure = await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                             event: event)
            guard patched else { return failure }
            // The changes went; only the move did not.
            return CalendarPanelWriteResult(
                saved: true, message: "Saved, but not moved to \(destination.name). " + (failure.message ?? ""))
        }
    }

    /// Delete, or a guest's "remove from my calendar" (`sendUpdates=none`).
    /// The panel sends it once its "Event deleted · Undo" notice ends.
    func panelDelete(_ event: CalendarPanelEventRecord, sendUpdates: CalendarClient.SendUpdates,
                     offline: Bool, window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        let setup: WriteSetup
        do { setup = try await writeSetup(accountId: event.accountId, offline: offline) } catch {
            return Self.refusal(error)
        }
        let calendar = await panelCalendar(event.accountId, event.calendarId)
        let p = CalendarPanelPermissions.of(event, calendar: calendar, canWrite: setup.grant.canWriteEvents,
                                            offline: offline)
        guard p.delete else { return .refused(p.note ?? Self.notAllowedMessage) }
        guard let etag = event.etag else {
            await panelRefresh(accountId: event.accountId, window: window, zone: zone)
            return .refused(Self.changedElsewhereMessage)
        }
        let notify: CalendarClient.SendUpdates =
            CalendarGuestPrompt.forDelete(event, permissions: p) == .cancel ? sendUpdates : .none
        do {
            try await setup.client.deleteEvent(calendarId: event.calendarId, eventId: event.eventId, etag: etag,
                                               sendUpdates: notify)
        } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
            // Already gone: what the user wanted.
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                      event: event)
        }
        await dropCached(event, started: setup.started, window: window, zone: zone)
        return CalendarPanelWriteResult(saved: true, message: nil)
    }

    // MARK: Plumbing

    struct WriteSetup {
        let client: CalendarClient
        let grant: CalendarGrant
        let started: Int
    }

    /// A write refused before any request, with the panel's sentence.
    struct WriteRefusal: Error {
        let message: String
    }

    static func refusal(_ error: Error) -> CalendarPanelWriteResult {
        .refused((error as? WriteRefusal)?.message ?? notAllowedMessage)
    }

    /// A body for the client: JSON bytes, so no dictionary crosses into its
    /// actor.
    static func json(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body)
    }

    /// Every write's first checks, before any request: the switch, no
    /// network (DEC-110: no queue), a connected account whose grant writes
    /// events, no rate-limit pause.
    private func writeSetup(accountId: String, offline: Bool) async throws -> WriteSetup {
        guard deps.enabled else { throw WriteRefusal(message: CalendarFeatures.disabledMessage) }
        guard !offline else { throw WriteRefusal(message: CalendarPanelPermissions.offlineNote) }
        if !loaded.contains(accountId) { await load(accountId: accountId) }
        guard case .connected(let grant) = status(for: accountId) else {
            throw WriteRefusal(message: CalendarError.notGranted(nil).errorDescription ?? Self.notAllowedMessage)
        }
        guard grant.canWriteEvents else { throw WriteRefusal(message: CalendarPanelPermissions.noWriteNote) }
        guard !isPaused(accountId) else { throw WriteRefusal(message: Self.slowDownMessage) }
        return WriteSetup(client: client(accountId, grant), grant: grant, started: generation[accountId, default: 0])
    }

    private func panelCalendar(_ accountId: String, _ calendarId: String) async -> CalendarPanelCalendarRecord? {
        try? await deps.database().read {
            try CalendarPanelCalendarRecord.fetchOne($0, key: ["accountId": accountId, "calendarId": calendarId])
        }
    }

    /// A refresh under way read the window before this write: it would put
    /// the old version back, so the account is read once more after it.
    private func refreshAgainIfRunning(_ accountId: String, window: DateInterval, zone: TimeZone) {
        if panelRefreshing.contains(accountId) { panelRefreshAgain[accountId] = (window, zone) }
    }

    /// The written event into the cache at once, unless the account was
    /// disconnected meanwhile.
    @discardableResult
    private func cache(_ event: GCalendarEvent, accountId: String, calendar: CalendarPanelCalendarRecord,
                       zone: TimeZone, window: DateInterval, started: Int) async -> CalendarPanelEventRecord? {
        let record = CalendarPanelStore.record(event, accountId: accountId, calendar: calendar,
                                               calendarTimeZone: nil, fallback: zone,
                                               palette: panelPalettes[accountId])
        guard let record, generation[accountId, default: 0] == started else { return record }
        try? await deps.database().write { try CalendarPanelStore.upsert($0, record, window: window) }
        refreshAgainIfRunning(accountId, window: window, zone: zone)
        panelRevision += 1
        return record
    }

    private func dropCached(_ event: CalendarPanelEventRecord, started: Int, window: DateInterval,
                            zone: TimeZone) async {
        guard generation[event.accountId, default: 0] == started else { return }
        try? await deps.database().write {
            try CalendarPanelStore.deleteEvent($0, accountId: event.accountId, calendarId: event.calendarId,
                                               eventId: event.eventId)
        }
        refreshAgainIfRunning(event.accountId, window: window, zone: zone)
        panelRevision += 1
    }

    /// A failed write: 412 reads the account again and says the event
    /// changed; a vanished event leaves the cache; a rate limit pauses the
    /// account; a timeout, a lost connection or a server error may have
    /// reached Google, so the account is read again and the panel says it
    /// could not confirm. Nothing is retried.
    private func writeFailure(_ error: Error, accountId: String, window: DateInterval, zone: TimeZone,
                              event: CalendarPanelEventRecord? = nil) async -> CalendarPanelWriteResult {
        switch error as? CalendarError {
        case .http(412, _)?:
            await panelRefresh(accountId: accountId, window: window, zone: zone)
            return .refused(Self.changedElsewhereMessage)
        case .http(let code, _)? where code == 404 || code == 410:
            if let event {
                await dropCached(event, started: generation[accountId, default: 0], window: window, zone: zone)
            }
            return .refused(Self.goneMessage)
        case .http(let code, _)? where code >= 500:
            await panelRefresh(accountId: accountId, window: window, zone: zone)
            return .refused(Self.unconfirmedMessage)
        case .rateLimited?:
            notePanelFailure(error, accountId: accountId)
            return .refused(Self.slowDownMessage)
        case .notGranted(.none)?:
            notePanelFailure(error, accountId: accountId)
            return .refused(Self.message(for: error))
        case nil where TransientNetworkError.isTransient(error):
            await panelRefresh(accountId: accountId, window: window, zone: zone)
            return .refused(Self.unconfirmedMessage)
        default:
            return .refused(Self.message(for: error))
        }
    }
}
