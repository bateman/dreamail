import Foundation
import AppKit
import GRDB

// The side panel's writes (PR 3 of `docs/calendar-side-panel-analysis.md`,
// §10.3 and §10.4): create, edit, move and delete single events, behind
// `DREAMAIL_CALENDAR`. PR 4 (§10.5, §10.6, §13): RSVP, drag, and recurring
// events for "This event" or "All events". PR 5: "This and following
// events" (`CalendarPanelSplit.swift`).
//
// - An RSVP takes the invitation card's own calendar path
//   (`CalendarClient.respond`, DEC-100): Google tells the organizer once;
//   no e-mail goes, and copies Google answers nobody for are refused here.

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

/// Which events of a series a write touches (§10.5).
enum CalendarRecurrenceScope: Equatable, Sendable {
    /// The instance only: its own id (`events.patch`/`delete` of it).
    case thisEvent
    /// The instance and those after it: the series is split, with no API
    /// operation for it (PR 5, `CalendarRecurrenceSplit`). Edit and delete
    /// only; never offered on a series' first event.
    case thisAndFollowing
    /// The series: its master (`recurringEventId`), under the master's
    /// own ETag. Instances changed on their own keep their changes.
    case allEvents
}

// MARK: - Draft

/// An event as the editor (in the panel or expanded) holds it. Times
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
    /// How a new event repeats ("Does not repeat" menu); for an existing
    /// event, the rule chosen in its menu when `repeatEdited`.
    var repeats: CalendarRepeat = .never
    /// The rule made in "Custom recurrence" (DEC-132), in place of a
    /// preset; nil when a preset (or the series' own rule) applies.
    var custom: CalendarCustomRecurrence?
    /// An existing event's `recurrence` lines, its series' master's, read
    /// when the editor opens (`panelSeriesRecurrence`); nil for a single
    /// event or lines not read. Only the menu's words come from it: a
    /// series' write reads the master again.
    var recurrence: [String]?
    /// The user picked a rule for an existing event (DEC-129): a single
    /// event becomes a series, a series takes the rule ("All events").
    var repeatEdited = false
    /// Busy (Google's `opaque`, the default) or Free (`transparent`).
    var busy = true
    var visibility: CalendarVisibility = .default
    /// The calendar's notifications (Google's default) or the event's own.
    var reminders: CalendarReminders = .calendarDefault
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

    /// The menu makes the event repeat: a preset or a custom rule.
    var repeatsAtAll: Bool { custom != nil || repeats != .never }

    /// The rule the "Repeat" menu sets, the weekday and day the start's in
    /// `calendar` (the event's zone); nil for "Does not repeat".
    func repeatRule(calendar: Calendar) -> String? {
        if let custom { return custom.rule(start: start, zone: calendar.timeZone, allDay: isAllDay) }
        return repeats.rule(start: start, calendar: calendar)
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
        busy = record.transparency != "transparent"
        visibility = CalendarVisibility(google: record.visibility)
        reminders = CalendarReminders.fromCache(record.reminders)
    }

    /// Moved to another zone as Google Calendar does (the editor's time
    /// zone link): a timed event's start and end keep their date and clock
    /// time, now in `id`. An all-day event only takes the zone.
    func movingZone(to id: String, fallback: TimeZone = .current) -> CalendarEventDraft {
        var moved = self
        moved.timeZone = id
        guard !isAllDay, let target = TimeZone(identifier: id) else { return moved }
        let source = TimeZone(identifier: timeZone) ?? fallback
        moved.start = Self.sameClock(start, from: source, to: target)
        moved.end = Self.sameClock(end, from: source, to: target)
        return moved
    }

    /// The same date and clock time as `date` in `from`, read in `to`.
    static func sameClock(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        var target = Calendar(identifier: .gregorian)
        target.timeZone = to
        let parts = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return target.date(from: parts) ?? date
    }

    /// Something the user would lose on Cancel, Esc or close: anything but
    /// the lines read for the "Repeat" menu meanwhile.
    static func hasUnsavedChanges(from initial: CalendarEventDraft, to current: CalendarEventDraft) -> Bool {
        var a = initial, b = current
        a.recurrence = nil
        b.recurrence = nil
        // The editor's chips are bare lower-case addresses; the cache's
        // guests are as Google spells them.
        a.guests = CalendarGuestChips.guests(chips: a.guests)
        b.guests = CalendarGuestChips.guests(chips: b.guests)
        return a != b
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
    /// The user is a guest: the popover shows Yes / No / Maybe (§10.2).
    var isGuest = false
    /// The answer can be set here (`respondNote` says why not).
    var respond = false
    var respondNote: String?

    var canEdit: Bool { editFields || editGuests || changeColor || move }

    static let offlineNote = "You're offline. Events can be changed once DreaMail is back online."
    static let noWriteNote = "Google Calendar access for this account does not allow changes. "
        + "Reconnect in Settings to grant it."
    static let busyOnlyNote = "Only free/busy times are shared for this calendar."
    static let copyAnswerNote = "This copy was added from an invitation email. Answer from that email, "
        + "so the organizer hears from you once."
    static let otherCalendarAnswerNote = "Invitations are answered here only on your primary calendar."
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
        let attendees = event.attendeeList
        p.isGuest = isGuest(event, attendees: attendees)
        p.respondNote = answerRefusal(event, attendees: attendees, calendar: calendar, canWrite: canWrite,
                                      offline: offline)
        p.respond = p.isGuest && p.respondNote == nil
        guard !offline else { p.note = offlineNote; return p }
        guard canWrite else { p.note = noWriteNote; return p }
        guard !event.busyOnly, calendar?.isBusyOnly != true else { p.note = busyOnlyNote; return p }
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
            // To another writable calendar: an instance takes its whole
            // series along, as Google Calendar (DEC-129).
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

    /// Invited, not organizing: the user's own attendee entry is there.
    static func isGuest(_ event: CalendarPanelEventRecord, attendees: [CalendarPanelAttendee]? = nil) -> Bool {
        !event.busyOnly && !event.organizerIsSelf && (attendees ?? event.attendeeList).contains { $0.isSelf }
    }

    /// Why the user cannot answer here, as the invitation card's rules
    /// (`CalendarRSVPRoute`, DEC-100): only on the primary calendar, where
    /// Google's `self` is the user, and never on a copy, which Google
    /// answers nobody for (the invitation's e-mail answers instead). Nil
    /// for an event the user is not a guest of.
    static func answerRefusal(_ event: CalendarPanelEventRecord, attendees: [CalendarPanelAttendee]? = nil,
                              calendar: CalendarPanelCalendarRecord?, canWrite: Bool, offline: Bool) -> String? {
        let attendees = attendees ?? event.attendeeList
        guard isGuest(event, attendees: attendees) else { return nil }
        if offline { return offlineNote }
        if !canWrite { return noWriteNote }
        if event.importedCopy { return copyAnswerNote }
        let mine = attendees.contains {
            $0.isSelf && $0.email.caseInsensitiveCompare(event.accountId) == .orderedSame
        }
        guard calendar?.isPrimary == true, mine else { return otherCalendarAnswerNote }
        return nil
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
    static let repeatEndMessage = "The repeat must not end before the event starts."

    static func problem(_ draft: CalendarEventDraft) -> String? {
        if let problem = draft.reminders.problem { return problem }
        // Google takes an event that ends as it starts (a reminder).
        if draft.end < draft.start {
            return "The event must end after it starts."
        }
        if let custom = draft.custom {
            // An all-day event's days are the display zone's (the Mac's).
            let zone = draft.isAllDay ? TimeZone.current : TimeZone(identifier: draft.timeZone) ?? .current
            if !custom.isValid(start: draft.start, zone: zone) { return repeatEndMessage }
        }
        if draft.guests.count > maxGuests { return "An event can have at most \(maxGuests) guests here." }
        if let bad = draft.guests.first(where: { !isAddress($0) }) { return "“\(bad)” is not an email address." }
        if draft.title.count > maxTitle { return "The title is too long." }
        if draft.details.count > maxDescription { return "The description is too long." }
        return nil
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
        if !d.busy { body["transparency"] = "transparent" }
        if d.visibility != .default { body["visibility"] = d.visibility.rawValue }
        if !d.reminders.useDefault { body["reminders"] = d.reminders.body }
        // The rule's weekday is the start's in the event's zone, where
        // Google expands it (an all-day event's days are the display zone's).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = d.isAllDay ? displayZone : TimeZone(identifier: d.timeZone) ?? displayZone
        if let rule = d.repeatRule(calendar: calendar) { body["recurrence"] = [rule] }
        return body
    }

    static func timeChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        old.isAllDay != new.isAllDay || old.start != new.start || old.end != new.end || zoneChanged(from: old, to: new)
    }

    /// A timed event's own zone changed (the editor's time zone link).
    static func zoneChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        !new.isAllDay && old.timeZone != new.timeZone
    }

    static func fieldsChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        timeChanged(from: old, to: new) || trimmed(old.title) != trimmed(new.title)
            || trimmed(old.location) != trimmed(new.location) || old.details != new.details
            || repeatChanged(from: old, to: new)
    }

    /// A rule was picked in an existing event's "Repeat" menu.
    static func repeatChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        new.repeatEdited && !old.repeatEdited
    }

    /// The `recurrence` an existing event takes from its menu: `current`'s
    /// lines with its rule replaced by the one picked (EXDATE and RDATE
    /// lines kept), the weekday the start's in the event's zone; empty for
    /// "Does not repeat". A preset keeps the series' end (UNTIL or COUNT):
    /// a finite series never becomes endless for its guests. A custom rule
    /// has the end the user chose in its dialog, which opened on the
    /// series' own (DEC-132).
    static func recurrence(_ d: CalendarEventDraft, current: [String], displayZone: TimeZone) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = d.isAllDay ? displayZone : TimeZone(identifier: d.timeZone) ?? displayZone
        guard var rule = d.repeatRule(calendar: calendar).flatMap(CalendarRecurrenceSplit.Rule.init)
        else { return [] }
        if d.custom == nil, let old = current.lazy.compactMap(CalendarRecurrenceSplit.Rule.init).first {
            rule["UNTIL"] = old["UNTIL"]
            if old["UNTIL"] == nil { rule["COUNT"] = old["COUNT"] }
        }
        return current.filter { !$0.uppercased().hasPrefix("RRULE:") } + [rule.line]
    }

    /// Busy / Free, visibility or notifications changed (DEC-131): never
    /// news to guests, so never part of `guestsSeeChange`.
    static func settingsChanged(from old: CalendarEventDraft, to new: CalendarEventDraft) -> Bool {
        old.busy != new.busy || old.visibility != new.visibility || old.reminders != new.reminders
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
        if repeatChanged(from: old, to: new) {
            body["recurrence"] = recurrence(new, current: new.recurrence ?? [], displayZone: displayZone)
        }
        if old.busy != new.busy { body["transparency"] = new.busy ? "opaque" : "transparent" }
        if old.visibility != new.visibility { body["visibility"] = new.visibility.rawValue }
        if old.reminders != new.reminders { body["reminders"] = new.reminders.body }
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

    // MARK: Series ("All events", §10.5)

    static let seriesAllDayMessage = "A whole series can't switch between all-day and timed here. "
        + "Use Google Calendar."
    static let seriesDayMessage = "To move a whole series to another day, use Google Calendar."
    /// A calendar or a rule changes for the whole series only (DEC-129).
    static let seriesMoveMessage = "A recurring event moves to another calendar with all its events."
    static let seriesRepeatMessage = "How a recurring event repeats changes for all its events."

    /// What "All events" cannot do here: switch between all-day and timed,
    /// or move to another day (a weekly rule would need its weekday
    /// changed). A new time of day, a new length and every other field go.
    /// The day is compared in the display zone and in the event's own zone,
    /// where the series' time of day is set (`seriesTime`).
    static func seriesProblem(from old: CalendarEventDraft, to new: CalendarEventDraft,
                              zone: TimeZone) -> String? {
        if old.isAllDay != new.isAllDay { return seriesAllDayMessage }
        guard timeChanged(from: old, to: new) else { return nil }
        if zoneChanged(from: old, to: new) {
            // The clock is kept in the new zone: the day is compared on
            // each zone's own wall clock, where the rule's weekday is.
            let before = TimeZone(identifier: old.timeZone) ?? zone
            let after = TimeZone(identifier: new.timeZone) ?? zone
            return day(old.start, in: before) == day(new.start, in: after) ? nil : seriesDayMessage
        }
        let eventZone = TimeZone(identifier: new.timeZone) ?? zone
        if new.isAllDay || day(old.start, in: zone) != day(new.start, in: zone)
            || day(old.start, in: eventZone) != day(new.start, in: eventZone) { return seriesDayMessage }
        return nil
    }

    /// The series' new first start and end for an instance moved to
    /// `newStart`–`newEnd` on its own day: the master keeps its date and
    /// takes the instance's new time of day in the event's zone (wall
    /// clock, so a series across a DST change keeps its hour), and the new
    /// length. `masterZone`: the zone the master's date is read in, when
    /// the series moves to `eventZone` (DEC-129); the same by default.
    static func seriesTime(masterStart: Date, masterZone: TimeZone? = nil, newStart: Date, newEnd: Date,
                           eventZone: TimeZone) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eventZone
        var parts = CalendarRecurrenceSplit.Day.calendar(masterZone ?? eventZone)
            .dateComponents([.year, .month, .day], from: masterStart)
        let clock = calendar.dateComponents([.hour, .minute, .second], from: newStart)
        parts.hour = clock.hour
        parts.minute = clock.minute
        parts.second = clock.second
        let start = calendar.date(from: parts) ?? masterStart
        return DateInterval(start: start, duration: max(newEnd.timeIntervalSince(newStart), 0))
    }
}

// MARK: - Custom recurrence and the draft (DEC-132)

// The dialog's ties to the editor's draft, here with the draft: only the
// panel's files name it (`CalendarPanelDataTests`).

extension CalendarRepeatMenu {
    /// The custom rule the draft holds, in words (DEC-132); nil without
    /// one. `calendar`: the editor's, in the event's zone.
    static func customTitle(_ draft: CalendarEventDraft, calendar: Calendar) -> String? {
        guard let line = draft.repeatRule(calendar: calendar), draft.custom != nil else { return nil }
        return CalendarRecurrenceText.describe([line], start: draft.start, zone: calendar.timeZone) ?? custom
    }
}

extension CalendarCustomRecurrence {
    /// What the dialog opens on, and whether that is a rule the draft
    /// already has (Done without a change then changes nothing; on Gmail's
    /// defaults Done sets them, as Gmail does).
    struct Opened: Equatable, Sendable {
        var value: CalendarCustomRecurrence
        var fromRule: Bool
    }

    /// What the dialog opens on, for the editor's draft: the custom rule
    /// already chosen; else the preset picked (a new event, or an existing
    /// one whose menu changed); else an existing series' own rule; else
    /// Gmail's defaults. On an existing series an end is never dropped
    /// unseen: a value without one takes the series' UNTIL or COUNT, as a
    /// preset keeps it. `zone` is the editor's (`CalendarEventEditor`).
    static func prefill(_ draft: CalendarEventDraft, existing: Bool, zone: TimeZone) -> Opened {
        let seriesRules = (draft.recurrence ?? []).filter { $0.uppercased().hasPrefix("RRULE:") }
        if var custom = draft.custom {
            // The start moved to a fifth weekday: the menu lists "last".
            if custom.monthlyOn == .weekday, ordinal(of: Day(draft.start, in: zone)) == -1 {
                custom.monthlyOn = .lastWeekday
            }
            return Opened(value: custom, fromRule: true)
        }
        let line: String?
        if !existing || draft.repeatEdited {
            line = draft.repeats.rule(start: draft.start, calendar: Day.calendar(zone))
        } else {
            let others = (draft.recurrence ?? []).filter {
                !$0.uppercased().hasPrefix("RRULE:") && !$0.uppercased().hasPrefix("EXDATE")
            }
            line = seriesRules.count == 1 && others.isEmpty ? seriesRules[0] : nil
        }
        let read = line.flatMap { CalendarCustomRecurrence(rule: $0, start: draft.start, zone: zone) }
        var value = read ?? CalendarCustomRecurrence(start: draft.start, zone: zone)
        if existing, value.ends == .never, let end = seriesEnd(seriesRules, zone: zone) { value.ends = end }
        return Opened(value: value, fromRule: read != nil)
    }

    /// The end of a series' first rule, in the dialog's terms; nil for
    /// none, or one the dialog cannot hold.
    static func seriesEnd(_ rules: [String], zone: TimeZone) -> Ends? {
        guard let rule = rules.lazy.compactMap(CalendarRecurrenceSplit.Rule.init).first else { return nil }
        if let raw = rule["UNTIL"] { return CalendarRecurrenceText.untilDay(raw, zone: zone).map { .on($0) } }
        if let count = rule.count, counts.contains(count) { return .after(count) }
        return nil
    }

    /// The draft after Done: the rule as chosen, unless it is a rule the
    /// draft already had, unchanged. On an existing event it is a picked
    /// rule (DEC-129: the whole series).
    static func applying(_ chosen: CalendarCustomRecurrence, opened: Opened,
                         to draft: CalendarEventDraft, existing: Bool) -> CalendarEventDraft {
        guard !(opened.fromRule && chosen == opened.value) else { return draft }
        var d = draft
        d.custom = chosen
        d.repeats = .never
        if existing { d.repeatEdited = true }
        return d
    }
}

// MARK: - Drag (§10.6)

/// Moving an event's body or its bottom edge on the grid, in 15-minute
/// steps of the day (a DST day included: steps are time since midnight, as
/// the grid's positions). Same day only: a day view has no other day to
/// drop on; no all-day event, no event crossing midnight.
enum CalendarPanelDrag {
    static let step: TimeInterval = 15 * 60

    /// The grid offers the drag: a timed event inside the day whose times
    /// the permission table lets the user change (never offline, never on
    /// a read-only or locked event, never a guest's).
    static func canDrag(_ event: CalendarDayEvent, day: DateInterval,
                        permissions: CalendarPanelPermissions) -> Bool {
        !event.isAllDay && event.record?.busyOnly == false && permissions.editFields
            && event.start >= day.start && event.end <= day.end
    }

    /// The body dragged by `dy` points: the start on the nearest step, the
    /// length kept, inside the day.
    static func moved(start: Date, end: Date, by dy: CGFloat, day: DateInterval,
                      hourHeight: CGFloat = CalendarDayLayout.hourHeight) -> DateInterval {
        let length = max(end.timeIntervalSince(start), 0)
        let raw = start.timeIntervalSince(day.start) + TimeInterval(dy / hourHeight) * 3_600
        let snapped = (raw / step).rounded() * step
        let offset = min(max(snapped, 0), max(day.duration - length, 0))
        return DateInterval(start: day.start.addingTimeInterval(offset), duration: length)
    }

    /// The bottom edge dragged by `dy` points: the end on the nearest step,
    /// at least one step after the start, at most the day's end.
    static func resized(start: Date, end: Date, by dy: CGFloat, day: DateInterval,
                        hourHeight: CGFloat = CalendarDayLayout.hourHeight) -> DateInterval {
        let raw = end.timeIntervalSince(day.start) + TimeInterval(dy / hourHeight) * 3_600
        let snapped = (raw / step).rounded() * step
        let startOffset = start.timeIntervalSince(day.start)
        let offset = min(max(snapped, startOffset + step), day.duration)
        return DateInterval(start: start, end: day.start.addingTimeInterval(max(offset, startOffset)))
    }
}

// MARK: - Keys

/// Return and Space on the selected event open its popover (Gmail). The
/// mailbox's key monitor lets exactly these through while the panel owns
/// the keys (`CalendarIntegration.panelOwnsKeys`); the panel's own monitor
/// takes them. Never with a modifier: ⌘↩ and ⇧Space stay the mailbox's.
enum CalendarPanelKeys {
    static func opens(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        [36, 76, 49].contains(keyCode)
            && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// A click's place in the window (AppKit: origin bottom-left) is in the
    /// panel's frame (SwiftUI's global space: origin top-left of the
    /// window's content view, which with a full-size content view includes
    /// the title bar).
    static func isInside(_ locationInWindow: CGPoint, contentHeight: CGFloat, panel: CGRect) -> Bool {
        panel.contains(CGPoint(x: locationInWindow.x, y: contentHeight - locationInWindow.y))
    }
}

// MARK: - New event from the grid (§10.3)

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
    static let lossyRemindersMessage = "Notifications can only be changed in Google Calendar."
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

    /// A new event's Save (in the panel or expanded). The draft's own event id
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
            if event.conferenceData?.createRequest?.status?.statusCode == "failure" {
                message = Self.meetFailedMessage
            }
            if draft.repeatsAtAll {
                // A new series: its instances come from a read of the account.
                await panelRefresh(accountId: draft.accountId, window: window, zone: zone)
            } else {
                await cache(event, accountId: draft.accountId, calendar: calendar, zone: zone,
                            window: window, started: setup.started)
            }
            followPendingMeet(event, accountId: draft.accountId, calendar: calendar, client: setup.client,
                              started: setup.started, series: draft.repeatsAtAll, window: window, zone: zone)
            return CalendarPanelWriteResult(saved: true, message: message)
        } catch CalendarError.http(409, _) {
            // A retry of a create that went: it is there already.
            await panelRefresh(accountId: draft.accountId, window: window, zone: zone)
            return CalendarPanelWriteResult(saved: true, message: nil)
        } catch {
            return await writeFailure(error, accountId: draft.accountId, window: window, zone: zone)
        }
    }

    /// The editor's Save on an existing event, or a drag: a patch of what
    /// changed (guests merged into Google's own list by the client), then a
    /// move when the calendar changed, each under the ETag it was read
    /// with. On an instance of a series, `scope` says whether the instance
    /// or the whole series changes (§10.5).
    func panelUpdate(_ event: CalendarPanelEventRecord, to draft: CalendarEventDraft,
                     scope: CalendarRecurrenceScope = .thisEvent,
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
        let settings = CalendarEventBody.settingsChanged(from: old, to: draft)
        let refused = ((fields || settings) && !p.editFields) || (guests && !p.editGuests) || (meet && !p.addMeet)
            || (old.colorId != draft.colorId && !p.changeColor) || (moved && !p.move)
            || draft.accountId != event.accountId
        if refused { return .refused(p.note ?? Self.notAllowedMessage) }
        let repeatChanged = CalendarEventBody.repeatChanged(from: old, to: draft)
        // A series changes calendar or rule as a whole (DEC-129).
        if event.recurringEventId != nil, scope != .allEvents, moved || repeatChanged {
            return .refused(moved ? CalendarEventBody.seriesMoveMessage : CalendarEventBody.seriesRepeatMessage)
        }
        // Never the cache's plain, shortened copy over Google's text.
        if (event.titleLossy && old.title != draft.title) || (event.locationLossy && old.location != draft.location)
            || (event.detailsLossy && old.details != draft.details) {
            return .refused(Self.lossyTextMessage)
        }
        // Nor a list in place of notifications not read as Google has them.
        if event.remindersLossy, old.reminders != draft.reminders {
            return .refused(Self.lossyRemindersMessage)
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
        if let seriesId = event.recurringEventId, scope == .thisAndFollowing {
            // The split rewrites the series and its guest list: the
            // organizer's alone (a guest would become the new series'
            // organizer), and only with the whole guest list in hand.
            guard let source = sourceCalendar, p.editFields else { return .refused(p.note ?? Self.notAllowedMessage) }
            guard event.organizerIsSelf, !event.attendeesOmitted, !event.guestsHidden else {
                return .refused(Self.splitGuestMessage)
            }
            return await updateFollowing(event, seriesId: seriesId, from: old, to: draft, guests: guests,
                                         meet: meet, notify: notify, setup: setup, calendar: source,
                                         window: window, zone: zone)
        }
        if let seriesId = event.recurringEventId, scope == .allEvents {
            return await updateSeries(event, seriesId: seriesId, from: old, to: draft, guests: guests, meet: meet,
                                      notify: notify, setup: setup, destination: destination,
                                      window: window, zone: zone)
        }
        var body = CalendarEventBody.patch(from: old, to: draft, displayZone: zone, requestId: UUID().uuidString)
        if repeatChanged, !draft.isAllDay, body["start"] == nil {
            // Google needs a series' zone on its start: an event written
            // with a bare offset gets the draft's (its own, else its
            // calendar's) with its times unchanged.
            body["start"] = CalendarEventBody.time(draft.start, allDay: false, eventZone: draft.timeZone,
                                                   displayZone: zone, clearing: false)
            body["end"] = CalendarEventBody.time(draft.end, allDay: false, eventZone: draft.timeZone,
                                                 displayZone: zone, clearing: false)
        }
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
                if repeatChanged {
                    // Now a series: its events come from a read of the
                    // account, after the move when there is one.
                    await dropCached(event, started: setup.started, window: window, zone: zone)
                    if destination == nil {
                        await panelRefresh(accountId: event.accountId, window: window, zone: zone)
                    }
                } else {
                    await cache(written, accountId: event.accountId, calendar: source, zone: zone,
                                window: window, started: setup.started, replacing: event)
                }
                if destination == nil {
                    followPendingMeet(written, accountId: event.accountId, calendar: source, client: setup.client,
                                      started: setup.started, series: false, window: window, zone: zone)
                }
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
            if repeatChanged {
                await panelRefresh(accountId: event.accountId, window: window, zone: zone)
            } else {
                await cache(written, accountId: event.accountId, calendar: destination, zone: zone,
                            window: window, started: setup.started)
            }
            // A Meet link asked for with the move: read again where it went.
            followPendingMeet(written, accountId: event.accountId, calendar: destination, client: setup.client,
                              started: setup.started, series: false, window: window, zone: zone)
            return CalendarPanelWriteResult(saved: true, message: nil)
        } catch {
            let failure = await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                             event: event)
            guard patched else { return failure }
            return Self.savedNotMoved(to: destination, failure)
        }
    }

    /// The changes went; only the move did not.
    static func savedNotMoved(to destination: CalendarPanelCalendarRecord,
                              _ failure: CalendarPanelWriteResult) -> CalendarPanelWriteResult {
        CalendarPanelWriteResult(saved: true,
                                 message: "Saved, but not moved to \(destination.name). " + (failure.message ?? ""))
    }

    /// The `recurrence` lines of an instance's series, read from its master
    /// (`events.get`, `calendar.events` as every panel read) when the editor
    /// opens, for the "Repeat" menu's words (DEC-129). Nil offline, for a
    /// single event, or when Google does not answer: the menu then says
    /// "Custom…". Nothing is cached or logged.
    func panelSeriesRecurrence(_ event: CalendarPanelEventRecord, offline: Bool) async -> [String]? {
        guard deps.enabled, !offline, let seriesId = event.recurringEventId else { return nil }
        if !loaded.contains(event.accountId) { await load(accountId: event.accountId) }
        guard case .connected(let grant) = status(for: event.accountId), grant.canReadEvents,
              !isPaused(event.accountId) else { return nil }
        return try? await client(event.accountId, grant).event(calendarId: event.calendarId,
                                                               eventId: seriesId).recurrence
    }

    /// Delete, or a guest's "remove from my calendar" (`sendUpdates=none`).
    /// The panel sends it through `panelSendDelete`. On
    /// an instance, `scope` cancels that instance alone (Google keeps it as
    /// a cancelled exception) or deletes the series' master.
    /// `started`: the account's generation when the user deleted; after a
    /// disconnect or a removal since then nothing is sent.
    func panelDelete(_ event: CalendarPanelEventRecord, scope: CalendarRecurrenceScope = .thisEvent,
                     sendUpdates: CalendarClient.SendUpdates,
                     offline: Bool, window: DateInterval, zone: TimeZone,
                     started: Int? = nil) async -> CalendarPanelWriteResult {
        let setup: WriteSetup
        do { setup = try await writeSetup(accountId: event.accountId, offline: offline) } catch {
            return Self.refusal(error)
        }
        let begun = started ?? setup.started
        func current() -> Bool { generation[event.accountId, default: 0] == begun && setup.started == begun }
        guard current() else { return .refused(Self.notAllowedMessage) }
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
        if let seriesId = event.recurringEventId, scope == .thisAndFollowing {
            // A guest's own copy is not theirs to split.
            guard !p.deleteRemovesOwnCopyOnly else { return .refused(Self.notAllowedMessage) }
            return await deleteFollowing(event, seriesId: seriesId, notify: notify, setup: setup,
                                         calendar: calendar, begun: begun, window: window, zone: zone)
        }
        let series = scope == .allEvents ? event.recurringEventId : nil
        do {
            if let series {
                let master = try await currentSeries(event, seriesId: series, client: setup.client)
                guard let masterETag = master.etag else { throw CalendarError.badResponse }
                guard current() else { return .refused(Self.notAllowedMessage) }
                try await setup.client.deleteEvent(calendarId: event.calendarId, eventId: series,
                                                   etag: masterETag, sendUpdates: notify)
            } else {
                guard current() else { return .refused(Self.notAllowedMessage) }
                try await setup.client.deleteEvent(calendarId: event.calendarId, eventId: event.eventId,
                                                   etag: etag, sendUpdates: notify)
            }
        } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
            // Already gone: what the user wanted.
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                      event: series == nil ? event : nil)
        }
        if let series {
            await dropSeries(event, seriesId: series, started: setup.started, window: window, zone: zone)
        } else {
            await dropCached(event, started: setup.started, window: window, zone: zone)
        }
        return CalendarPanelWriteResult(saved: true, message: nil)
    }

    /// "Event deleted · Undo" (DEC-095's 10 s, as Google Calendar's own).
    static let undoWindow: TimeInterval = 10

    /// A delete starts its notice; a previous notice's delete goes now.
    /// The timer is here, not in the panel's view: the delete goes when
    /// the notice ends even with the panel or the window closed. Offline
    /// the user cannot delete, and going offline during the notice sends
    /// it at once (the panel), so the timer sends it as online.
    func panelBeginUndo(_ delete: CalendarPanelPendingDelete, send: CalendarClient.SendUpdates, offline: Bool,
                        window: DateInterval, zone: TimeZone) {
        panelSendUndo(offline: offline, window: window, zone: zone)
        panelUndo = CalendarPanelUndo(delete: delete, send: send,
                                      deadline: now().addingTimeInterval(panelUndoWindow))
        let id = delete.id, wait = panelUndoWindow
        panelUndoTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled, panelUndo?.delete.id == id else { return }
            _ = await panelSendUndo(offline: false, window: window, zone: zone)?.value
        }
    }

    /// The delete waiting out its notice goes now: the notice ended, or
    /// the panel closed, the Mac sleeps, went offline (refused, and the
    /// banner says the event was not deleted) or the app quits first.
    @discardableResult
    func panelSendUndo(offline: Bool, window: DateInterval,
                       zone: TimeZone) -> Task<CalendarPanelWriteResult, Never>? {
        guard let undo = panelUndo else { return nil }
        panelUndo = nil
        panelUndoTimer?.cancel()
        panelUndoTimer = nil
        return panelSendDelete(undo.delete.record, scope: undo.delete.scope, sendUpdates: undo.send,
                               offline: offline, window: window, zone: zone, started: undo.delete.generation)
    }

    /// A delete whose "Event deleted · Undo" notice ended, or was cut short
    /// (panel closed, Mac asleep, offline), as Gmail sends it: from here,
    /// so it outlives the panel. Its event stays hidden until Google
    /// answers (`panelDeleting`); one that did not go comes back, and the
    /// panel says so, now or at its next opening (`panelNotice`).
    /// `started`: the account's generation when the user deleted (nil:
    /// now); after a disconnect or a removal nothing is sent or said.
    @discardableResult
    func panelSendDelete(_ event: CalendarPanelEventRecord, scope: CalendarRecurrenceScope = .thisEvent,
                         sendUpdates: CalendarClient.SendUpdates, offline: Bool,
                         window: DateInterval, zone: TimeZone,
                         started: Int? = nil) -> Task<CalendarPanelWriteResult, Never> {
        let begun = started ?? generation[event.accountId, default: 0]
        let pending = CalendarPanelPendingDelete(record: event, scope: scope, generation: begun)
        panelDeleting.append(pending)
        return Task {
            let result = await panelDelete(event, scope: scope, sendUpdates: sendUpdates, offline: offline,
                                           window: window, zone: zone, started: begun)
            panelDeleting.removeAll { $0.id == pending.id }
            if !result.saved, generation[event.accountId, default: 0] == begun {
                panelNotice = CalendarPanelNotice(accountId: event.accountId,
                                                  text: Self.notDeletedMessage(event.title, reason: result.message))
            }
            return result
        }
    }

    /// Never "not deleted" for a request that may have reached Google.
    static func notDeletedMessage(_ title: String, reason: String?) -> String {
        if reason == unconfirmedMessage {
            return "Couldn't confirm that “\(title)” was deleted. Check Google Calendar."
        }
        return (["“\(title)” was not deleted."] + [reason].compactMap { $0 }).joined(separator: " ")
    }

    /// Yes / No / Maybe in the popover (§10.2, §13), through the invitation
    /// card's own calendar write (`CalendarClient.respond`, DEC-100): the
    /// user's attendee entry only, under the ETag of a fresh read,
    /// `sendUpdates=all`, so Google tells the organizer once and no e-mail
    /// goes. Only where the card would answer on the calendar too
    /// (`CalendarPanelPermissions.answerRefusal`). On an instance, `scope`
    /// answers that instance or the whole series. Afterwards the account is
    /// read again, and an invitation card on screen looks its event up
    /// again, so both show the same answer.
    func panelRespond(_ event: CalendarPanelEventRecord, response: CalendarResponse,
                      scope: CalendarRecurrenceScope = .thisEvent, offline: Bool,
                      window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        let setup: WriteSetup
        do { setup = try await writeSetup(accountId: event.accountId, offline: offline) } catch {
            return Self.refusal(error)
        }
        let calendar = await panelCalendar(event.accountId, event.calendarId)
        let p = CalendarPanelPermissions.of(event, calendar: calendar, canWrite: setup.grant.canWriteEvents,
                                            offline: offline)
        guard p.respond else { return .refused(p.respondNote ?? Self.notAllowedMessage) }
        // An answer is the instance's or the series': no split (§10.5).
        guard scope != .thisAndFollowing else { return .refused(Self.notAllowedMessage) }
        let series = scope == .allEvents ? event.recurringEventId : nil
        do {
            try await setup.client.respond(calendarId: event.calendarId, eventId: series ?? event.eventId,
                                           response: response, selfEmail: event.accountId)
        } catch CalendarError.notAnAttendee {
            await panelRefresh(accountId: event.accountId, window: window, zone: zone)
            return .refused(Self.message(for: CalendarError.notAnAttendee))
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone,
                                      event: series == nil ? event : nil)
        }
        guard generation[event.accountId, default: 0] == setup.started else {
            return CalendarPanelWriteResult(saved: true, message: nil)
        }
        forgetLocated(event.accountId)
        panelAnswerRevision += 1
        await panelRefresh(accountId: event.accountId, window: window, zone: zone)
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

    /// "All events" on an instance: every field but the time goes to the
    /// series' master as the instance's diff; a new time of day and length
    /// go on the master's own date (`CalendarEventBody.seriesTime`), in the
    /// new zone when it changed (the clock kept, DEC-129). The rule is sent
    /// only when the user picked one, built on the master's own lines;
    /// nothing else of the series is sent (no instance), so instances
    /// changed on their own keep their changes. Guests are merged into the
    /// master's own list. `destination`: the series then moves there as a
    /// whole (`events.move` of the master, under its ETag after the patch).
    private func updateSeries(_ event: CalendarPanelEventRecord, seriesId: String,
                              from old: CalendarEventDraft, to draft: CalendarEventDraft,
                              guests: Bool, meet: Bool, notify: CalendarClient.SendUpdates,
                              setup: WriteSetup, destination: CalendarPanelCalendarRecord?, window: DateInterval,
                              zone: TimeZone) async -> CalendarPanelWriteResult {
        if let problem = CalendarEventBody.seriesProblem(from: old, to: draft, zone: zone) {
            return .refused(problem)
        }
        var body = CalendarEventBody.patch(from: old, to: draft, displayZone: zone, requestId: UUID().uuidString)
        guard !body.isEmpty || guests || destination != nil else {
            return CalendarPanelWriteResult(saved: true, message: nil)
        }
        var master: GCalendarEvent
        var patched = false
        do {
            let current = try await currentSeries(event, seriesId: seriesId, client: setup.client)
            guard var masterETag = current.etag else { throw CalendarError.badResponse }
            if CalendarEventBody.timeChanged(from: old, to: draft) {
                let masterZoneId = current.start?.timeZone ?? old.timeZone
                let zoneId = CalendarEventBody.zoneChanged(from: old, to: draft) ? draft.timeZone : masterZoneId
                guard let masterZone = TimeZone(identifier: masterZoneId),
                      let eventZone = TimeZone(identifier: zoneId),
                      let first = CalendarSpan.from(start: current.start, end: current.end,
                                                    calendarTimeZone: masterZoneId, fallback: zone),
                      !first.isAllDay else { throw CalendarError.badResponse }
                let span = CalendarEventBody.seriesTime(masterStart: first.start, masterZone: masterZone,
                                                        newStart: draft.start, newEnd: draft.end,
                                                        eventZone: eventZone)
                body["start"] = CalendarEventBody.time(span.start, allDay: false, eventZone: zoneId,
                                                       displayZone: zone, clearing: false)
                body["end"] = CalendarEventBody.time(span.end, allDay: false, eventZone: zoneId,
                                                     displayZone: zone, clearing: false)
            }
            if CalendarEventBody.repeatChanged(from: old, to: draft) {
                let lines = CalendarEventBody.recurrence(draft, current: current.recurrence ?? [], displayZone: zone)
                // A series stays one here: "Does not repeat" is not offered.
                guard !lines.isEmpty else { return .refused(Self.notAllowedMessage) }
                body["recurrence"] = lines
                if body["start"] == nil, let start = current.start?.dateTime, let end = current.end?.dateTime,
                   current.start?.timeZone == nil {
                    // Google needs a series' zone on its start: the
                    // master's own times, in the event's zone.
                    body["start"] = ["dateTime": start, "timeZone": old.timeZone]
                    body["end"] = ["dateTime": end, "timeZone": old.timeZone]
                }
            }
            master = current
            if !body.isEmpty || guests {
                master = try await setup.client.patchEvent(
                    calendarId: event.calendarId, eventId: seriesId, etag: masterETag, body: Self.json(body),
                    guests: guests ? (old: old.guests, new: draft.guests) : nil, sendUpdates: notify,
                    conference: meet)
                patched = true
                masterETag = master.etag ?? masterETag
            }
            if let destination {
                do {
                    master = try await setup.client.moveEvent(calendarId: event.calendarId, eventId: seriesId,
                                                              etag: masterETag, destination: destination.calendarId,
                                                              sendUpdates: .none)
                } catch let error where patched {
                    let failure = await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
                    // The patch reached every event: read them again.
                    await panelRefresh(accountId: event.accountId, window: window, zone: zone)
                    return Self.savedNotMoved(to: destination, failure)
                }
                // Its events leave this calendar at once, kept out of the
                // next minutes' refreshes; the read below finds them there.
                await dropSeries(event, seriesId: seriesId, started: setup.started, window: window, zone: zone)
            }
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
        }
        // Every instance may have changed: the account is read again.
        await panelRefresh(accountId: event.accountId, window: window, zone: zone)
        if let calendar = await panelCalendar(event.accountId, destination?.calendarId ?? event.calendarId) {
            followPendingMeet(master, accountId: event.accountId, calendar: calendar, client: setup.client,
                              started: setup.started, series: true, window: window, zone: zone)
        }
        return CalendarPanelWriteResult(saved: true, message: nil)
    }

    /// The series' master, once the instance on screen is checked to be
    /// Google's own still (its cached ETag): a series changed elsewhere
    /// fails as a 412, as a single event does, and nothing is overwritten.
    /// The master's own ETag then guards its write.
    /// An instance or master no longer found (404/410) also counts as
    /// changed elsewhere (a series moved on the web gets new ids): only the
    /// write's own 404 means "already gone".
    private func currentSeries(_ event: CalendarPanelEventRecord, seriesId: String,
                               client: CalendarClient) async throws -> GCalendarEvent {
        do {
            let instance = try await client.event(calendarId: event.calendarId, eventId: event.eventId)
            guard instance.etag != nil, instance.etag == event.etag else {
                throw CalendarError.http(412, reason: "etagChanged")
            }
            return try await client.event(calendarId: event.calendarId, eventId: seriesId)
        } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
            throw CalendarError.http(412, reason: "etagChanged")
        }
    }

    private func dropSeries(_ event: CalendarPanelEventRecord, seriesId: String, started: Int,
                            window: DateInterval, zone: TimeZone) async {
        guard generation[event.accountId, default: 0] == started else { return }
        noteLocalWrite(.init(accountId: event.accountId, calendarId: event.calendarId, eventId: seriesId,
                             series: true), .seriesGone)
        try? await deps.database().write {
            try CalendarPanelStore.deleteSeries($0, accountId: event.accountId, calendarId: event.calendarId,
                                                seriesId: seriesId)
        }
        refreshAgainIfRunning(event.accountId, window: window, zone: zone)
        panelRevision += 1
    }

    func panelCalendar(_ accountId: String, _ calendarId: String) async -> CalendarPanelCalendarRecord? {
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
    /// disconnected meanwhile; kept over the refreshes of the next minutes
    /// (`noteLocalWrite`). `replacing`: the cached version it replaces.
    @discardableResult
    private func cache(_ event: GCalendarEvent, accountId: String, calendar: CalendarPanelCalendarRecord,
                       zone: TimeZone, window: DateInterval, started: Int,
                       replacing old: CalendarPanelEventRecord? = nil) async -> CalendarPanelEventRecord? {
        let record = CalendarPanelStore.record(event, accountId: accountId, calendar: calendar,
                                               calendarTimeZone: nil, fallback: zone,
                                               palette: panelPalettes[accountId])
        guard let record, generation[accountId, default: 0] == started else { return record }
        noteLocalWrite(.init(accountId: accountId, calendarId: record.calendarId, eventId: record.eventId),
                       .put(record, older: Set([old?.etag].compactMap { $0 })))
        try? await deps.database().write { try CalendarPanelStore.upsert($0, record, window: window) }
        refreshAgainIfRunning(accountId, window: window, zone: zone)
        panelRevision += 1
        return record
    }

    /// A Meet link Google is still making ("pending" in the write's
    /// answer): Google Calendar's API makes it asynchronously and no
    /// earlier than the write, so the panel reads the event again a few
    /// times (`meetFollowUpDelays`) and shows the link as soon as Google
    /// has it, instead of at the next five-minute refresh. A single event's
    /// read goes into the cache unless the panel wrote the event again
    /// meanwhile; a series (`series`) is read again as the account.
    /// Stops on a disconnect, an error or a link made or refused.
    func followPendingMeet(_ written: GCalendarEvent, accountId: String, calendar: CalendarPanelCalendarRecord,
                           client: CalendarClient, started: Int, series: Bool,
                           window: DateInterval, zone: TimeZone) {
        guard written.conferenceData?.createRequest?.status?.statusCode == "pending" else { return }
        let key = CalendarPanelLocalWrite.Key(accountId: accountId, calendarId: calendar.calendarId,
                                              eventId: written.id)
        let delays = meetFollowUpDelays
        Task { [weak self] in
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.generation[accountId, default: 0] == started,
                      let read = try? await client.event(calendarId: calendar.calendarId, eventId: written.id),
                      self.generation[accountId, default: 0] == started else { return }
                if read.conferenceData?.createRequest?.status?.statusCode == "pending" { continue }
                if series {
                    await self.panelRefresh(accountId: accountId, window: window, zone: zone)
                    return
                }
                // A later write of the panel's on this event wins over this read.
                guard case .put(let mine, _)? = self.panelLocalWrites[key]?.change,
                      mine.etag == written.etag else { return }
                await self.cache(read, accountId: accountId, calendar: calendar, zone: zone, window: window,
                                 started: started, replacing: mine)
                return
            }
        }
    }

    private func dropCached(_ event: CalendarPanelEventRecord, started: Int, window: DateInterval,
                            zone: TimeZone) async {
        guard generation[event.accountId, default: 0] == started else { return }
        noteLocalWrite(.init(accountId: event.accountId, calendarId: event.calendarId, eventId: event.eventId),
                       .gone)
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
    func writeFailure(_ error: Error, accountId: String, window: DateInterval, zone: TimeZone,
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
