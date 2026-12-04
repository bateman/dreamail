import Foundation

// "This and following events" (PR 5 of `docs/calendar-side-panel-analysis.md`,
// §10.5), as Google Calendar web does it: the Calendar API has no
// operation for it, so the series is split. Nothing is written before
// Save; the requests, in order:
//
// 1. Reads: the instance (its cached ETag checked, its whole resource kept
//    as the new series' template), the master (its lines, first start and
//    ETag), and, for an edit, the series' deleted instances after the split.
// 2. Edit: `events.insert` of the new series (a client-made id, the user's
//    `sendUpdates`), then `events.patch` of the master's `recurrence` under
//    its ETag, ended before the instance (`UNTIL`). If the patch fails, the
//    new series is deleted again (same `sendUpdates`): never two series
//    over the same days. A patch whose outcome is unknown (timeout, 5xx) is
//    read back first: ended means saved, unchanged means undone.
//    Delete: only the patch.
// 3. Events changed on their own after the split that Google still lists
//    under the old series are deleted (nobody told after an edit; after a
//    delete, as the user chose), so they do not
//    show beside the new series [A: whether Google drops them itself].
//
// The rule handling is pure (`CalendarRecurrenceSplit`); this file only
// reads, writes and refreshes. Nothing logs (DEC-113).

extension CalendarIntegration {
    static let firstOccurrenceMessage = "This is the first event of the series. Choose “All events”."
    static let splitUnsupportedMessage = "This series repeats in a way DreaMail can't split. Use Google Calendar."
    static let splitDayMessage = "This change of day can't be carried to the following events here. "
        + "Use Google Calendar."
    static let splitNotUndoneMessage = "The following events were saved as a new series, but the original "
        + "series could not be ended. Check Google Calendar."
    static let meetNotKeptMessage = "Saved, but the new series has no video link. Add one in Google Calendar."
    static let splitGuestMessage = "Only the organizer can change this and the following events."
    static let splitLeftoversMessage = "Saved. Some changed events after it are still in Google Calendar."

    /// How far ahead a split looks for deleted and changed instances (the
    /// instances list needs an end for a series without one).
    static let splitHorizon: TimeInterval = 2 * 366 * 86_400
    /// How far back: an event of the split's part moved up to a week earlier.
    static let splitLookBack: TimeInterval = 7 * 86_400

    /// What a split reads before it writes.
    struct SplitContext {
        var master: GCalendarEvent
        var masterETag: String
        /// The instance as Google has it, whole: the new series' template.
        var instance: [String: Any]
        var series: CalendarRecurrenceSplit.Series
        var split: CalendarRecurrenceSplit.Split
    }

    /// Whether "This and following events" is offered: an instance of a
    /// series that is not its first event, as Google Calendar ([V] §4);
    /// and how many events after it were changed on their own, whose
    /// changes the split does not keep (DEC-126: the dialog says so before
    /// anything is written). Reads the instance, the master and the
    /// series' instances; offline, or when they cannot be read, it is
    /// offered without a count and Save says why it cannot go.
    func panelFollowingOffer(_ event: CalendarPanelEventRecord, offline: Bool) async -> CalendarFollowingOffer {
        guard let seriesId = event.recurringEventId else { return CalendarFollowingOffer(offered: false) }
        let unknown = CalendarFollowingOffer(offered: true)
        guard !offline, deps.enabled, case .connected(let grant) = status(for: event.accountId) else { return unknown }
        let api = client(event.accountId, grant)
        guard let instance = try? await api.event(calendarId: event.calendarId, eventId: event.eventId),
              let master = try? await api.event(calendarId: event.calendarId, eventId: seriesId),
              let original = instance.originalStartTime, let first = master.start else { return unknown }
        let calendarZone = await panelCalendar(event.accountId, event.calendarId)?.timeZone
        let zone = Self.seriesZone(master, calendarZone: calendarZone)
        guard let day = Self.splitDay(original, zone: zone), let firstDay = Self.splitDay(first, zone: zone),
              let from = Self.splitInstant(original, zone: zone) else { return unknown }
        guard day > firstDay else { return CalendarFollowingOffer(offered: false) }
        let span = DateInterval(start: from.addingTimeInterval(-Self.splitLookBack), duration: Self.splitHorizon)
        guard let page = try? await api.seriesInstances(calendarId: event.calendarId, seriesId: seriesId,
                                                         in: span, showDeleted: false) else { return unknown }
        let changed = page.events.filter { other in
            guard other.status != "cancelled", let at = other.originalStartTime,
                  let otherDay = Self.splitDay(at, zone: zone), otherDay > day else { return false }
            return Self.changedOnItsOwn(other, master: master, zone: zone)
        }
        return CalendarFollowingOffer(offered: true, changedAfter: changed.count)
    }

    /// An instance that is not as its series makes it: moved, or with its
    /// own title, place, description or colour.
    static func changedOnItsOwn(_ instance: GCalendarEvent, master: GCalendarEvent, zone: TimeZone) -> Bool {
        if let original = instance.originalStartTime, let start = instance.start,
           splitInstant(original, zone: zone) != splitInstant(start, zone: zone) { return true }
        return instance.summary != master.summary || instance.location != master.location
            || instance.description != master.description || instance.colorId != master.colorId
    }

    // MARK: Edit

    func updateFollowing(_ event: CalendarPanelEventRecord, seriesId: String,
                         from old: CalendarEventDraft, to draft: CalendarEventDraft,
                         guests: Bool, meet: Bool, notify: CalendarClient.SendUpdates,
                         setup: WriteSetup, calendar: CalendarPanelCalendarRecord,
                         window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        let changed = CalendarEventBody.fieldsChanged(from: old, to: draft) || guests || meet
            || old.colorId != draft.colorId || CalendarEventBody.settingsChanged(from: old, to: draft)
        guard changed else { return CalendarPanelWriteResult(saved: true, message: nil) }
        let api = setup.client
        let context: SplitContext
        let plan: CalendarRecurrenceSplit.Plan
        do {
            context = try await splitContext(event, seriesId: seriesId, client: api, calendar: calendar,
                                             zone: zone)
            let excluded = try await cancelledDays(event, seriesId: seriesId, context: context, client: api)
            var split = context.split
            split.currentDay = Self.newStart(old, zone: zone).day
            plan = try CalendarRecurrenceSplit.plan(context.series, split: split,
                                                    new: Self.newStart(draft, zone: zone), excluded: excluded)
        } catch let problem as CalendarRecurrenceSplit.Problem {
            return .refused(Self.message(for: problem))
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
        }
        guard let lines = plan.new else { return .refused(Self.splitUnsupportedMessage) }
        let newId = CalendarEventDraft.makeEventId()
        let made = CalendarEventBody.following(context.instance, from: old, to: draft, recurrence: lines,
                                               id: newId, displayZone: zone, requestId: UUID().uuidString)
        // 1. The new series.
        let inserted: GCalendarEvent
        var message: String?
        do {
            inserted = try await insertFollowing(made, calendarId: event.calendarId, notify: notify, client: api,
                                                 meetAsked: draft.addMeet && !old.addMeet, message: &message)
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
        }
        // 2. The original series ends before the instance.
        do {
            _ = try await api.patchEvent(calendarId: event.calendarId, eventId: seriesId, etag: context.masterETag,
                                         body: Self.json(["recurrence": plan.old]), guests: nil,
                                         sendUpdates: notify, conference: false)
        } catch {
            switch await trimOutcome(error, calendarId: event.calendarId, seriesId: seriesId, lines: plan.old,
                                     before: context.series.recurrence, client: api) {
            case .ended:
                break
            case .unknown:
                await panelRefresh(accountId: event.accountId, window: window, zone: zone)
                return .refused(Self.unconfirmedMessage)
            case .notEnded:
                // Undone: the new series goes again, guests told as they
                // were invited.
                do {
                    try await api.deleteEvent(calendarId: event.calendarId, eventId: inserted.id,
                                              etag: inserted.etag ?? "*", sendUpdates: notify)
                } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
                    // Not there: nothing to undo.
                } catch {
                    await panelRefresh(accountId: event.accountId, window: window, zone: zone)
                    return .refused(Self.splitNotUndoneMessage)
                }
                return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
            }
        }
        // 3. What Google still lists of the old series after the split.
        if await !clearLeftovers(event, seriesId: seriesId, context: context, notify: .none, client: api) {
            message = message ?? Self.splitLeftoversMessage
        }
        await panelRefresh(accountId: event.accountId, window: window, zone: zone)
        followPendingMeet(inserted, accountId: event.accountId, calendar: calendar, client: api,
                          started: setup.started, series: true, window: window, zone: zone)
        return CalendarPanelWriteResult(saved: true, message: message)
    }

    // MARK: Delete

    /// "This and following": the series ends before the instance; nothing
    /// is deleted but its changed events after it (step 3).
    func deleteFollowing(_ event: CalendarPanelEventRecord, seriesId: String, notify: CalendarClient.SendUpdates,
                         setup: WriteSetup, calendar: CalendarPanelCalendarRecord?, begun: Int,
                         window: DateInterval, zone: TimeZone) async -> CalendarPanelWriteResult {
        guard let calendar else { return .refused(CalendarPanelPermissions.readOnlyNote) }
        let api = setup.client
        let context: SplitContext
        let plan: CalendarRecurrenceSplit.Plan
        do {
            context = try await splitContext(event, seriesId: seriesId, client: api, calendar: calendar, zone: zone)
            plan = try CalendarRecurrenceSplit.plan(context.series, split: context.split, new: nil)
        } catch let problem as CalendarRecurrenceSplit.Problem {
            return .refused(Self.message(for: problem))
        } catch {
            return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
        }
        guard generation[event.accountId, default: 0] == begun, setup.started == begun else {
            return .refused(Self.notAllowedMessage)
        }
        do {
            _ = try await api.patchEvent(calendarId: event.calendarId, eventId: seriesId, etag: context.masterETag,
                                         body: Self.json(["recurrence": plan.old]), guests: nil,
                                         sendUpdates: notify, conference: false)
        } catch {
            switch await trimOutcome(error, calendarId: event.calendarId, seriesId: seriesId, lines: plan.old,
                                     before: context.series.recurrence, client: api) {
            case .ended: break
            case .unknown:
                await panelRefresh(accountId: event.accountId, window: window, zone: zone)
                return .refused(Self.unconfirmedMessage)
            case .notEnded:
                return await writeFailure(error, accountId: event.accountId, window: window, zone: zone)
            }
        }
        // Their guests hear of it as the user chose for the delete.
        let cleared = await clearLeftovers(event, seriesId: seriesId, context: context, notify: notify, client: api)
        await panelRefresh(accountId: event.accountId, window: window, zone: zone)
        return CalendarPanelWriteResult(saved: true, message: cleared ? nil : Self.splitLeftoversMessage)
    }

    // MARK: Steps

    static func message(for problem: CalendarRecurrenceSplit.Problem) -> String {
        switch problem {
        case .firstOccurrence: return firstOccurrenceMessage
        case .unsupported: return splitUnsupportedMessage
        case .dayChange: return splitDayMessage
        }
    }

    /// The instance, checked against the cached ETag as "All events" does
    /// (a change elsewhere is a 412, never overwritten), and the master.
    /// A read's 404 is a change elsewhere too (`currentSeries`).
    private func splitContext(_ event: CalendarPanelEventRecord, seriesId: String, client api: CalendarClient,
                              calendar: CalendarPanelCalendarRecord, zone: TimeZone) async throws -> SplitContext {
        let changed = CalendarError.http(412, reason: "etagChanged")
        let raw: Data
        let master: GCalendarEvent
        do {
            raw = try await api.rawEvent(calendarId: event.calendarId, eventId: event.eventId)
            master = try await api.event(calendarId: event.calendarId, eventId: seriesId)
        } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
            throw changed
        }
        let instance = try CalendarClient.decode(GCalendarEvent.self, raw)
        guard instance.etag != nil, instance.etag == event.etag, instance.recurringEventId == seriesId,
              let whole = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { throw changed }
        guard let masterETag = master.etag, let recurrence = master.recurrence, !recurrence.isEmpty,
              let first = master.start, let original = instance.originalStartTime else {
            throw CalendarRecurrenceSplit.Problem.unsupported
        }
        let seriesZone = Self.seriesZone(master, calendarZone: calendar.timeZone)
        guard let firstDay = Self.splitDay(first, zone: seriesZone),
              let originalDay = Self.splitDay(original, zone: seriesZone),
              let originalStart = Self.splitInstant(original, zone: seriesZone) else { throw CalendarError.badResponse }
        return SplitContext(
            master: master, masterETag: masterETag, instance: whole,
            series: .init(recurrence: recurrence, firstDay: firstDay, isAllDay: first.date != nil, zone: seriesZone),
            split: .init(originalStart: originalStart, originalDay: originalDay))
    }

    /// The original days of the series' deleted events from the split on
    /// (within `splitHorizon`): the new series leaves them out.
    private func cancelledDays(_ event: CalendarPanelEventRecord, seriesId: String, context: SplitContext,
                               client api: CalendarClient) async throws -> [CalendarRecurrenceSplit.Day] {
        let span = DateInterval(start: context.split.originalStart.addingTimeInterval(-Self.splitLookBack),
                                duration: Self.splitHorizon)
        let page = try await api.seriesInstances(calendarId: event.calendarId, seriesId: seriesId, in: span,
                                                 showDeleted: true)
        return page.events.filter { $0.status == "cancelled" }.compactMap {
            ($0.originalStartTime ?? $0.start).flatMap { Self.splitDay($0, zone: context.series.zone) }
        }.filter { $0 >= context.split.originalDay }
    }

    /// The insert, with the Meet fallback of `panelCreate`: a conference
    /// Google refuses (400/403) is dropped and the event saved without it.
    /// A timeout after the insert reads the client-made id back: there, it
    /// went.
    private func insertFollowing(_ made: (body: [String: Any], conference: Bool), calendarId: String,
                                 notify: CalendarClient.SendUpdates, client api: CalendarClient, meetAsked: Bool,
                                 message: inout String?) async throws -> GCalendarEvent {
        var body = made.body
        let id = body["id"] as? String ?? ""
        do {
            do {
                return try await api.insertEvent(calendarId: calendarId, body: Self.json(body), sendUpdates: notify,
                                                 conference: made.conference)
            } catch CalendarError.http(let code, _) where made.conference && (code == 400 || code == 403) {
                body["conferenceData"] = nil
                // A new link asked for, or the series' own, not kept.
                message = meetAsked ? Self.meetFailedMessage : Self.meetNotKeptMessage
                return try await api.insertEvent(calendarId: calendarId, body: Self.json(body), sendUpdates: notify,
                                                 conference: false)
            }
        } catch let error where Self.mayHaveGone(error) {
            guard let there = try? await api.event(calendarId: calendarId, eventId: id) else { throw error }
            return there
        }
    }

    private static func mayHaveGone(_ error: Error) -> Bool {
        if case .http(let code, _)? = error as? CalendarError { return code == 409 || code >= 500 }
        return (error as? CalendarError) == nil && TransientNetworkError.isTransient(error)
    }

    enum TrimOutcome { case ended, notEnded, unknown }

    /// After a failed patch of the master: a refusal Google answered (4xx)
    /// did not go; otherwise the master is read back: the lines sent mean
    /// ended, the lines read before mean unchanged, anything else (Google
    /// may write them its own way) is unknown and nothing is undone.
    private func trimOutcome(_ error: Error, calendarId: String, seriesId: String, lines: [String],
                             before: [String], client api: CalendarClient) async -> TrimOutcome {
        guard Self.mayHaveGone(error) else { return .notEnded }
        guard let master = try? await api.event(calendarId: calendarId, eventId: seriesId) else { return .unknown }
        if master.recurrence == lines { return .ended }
        return master.recurrence == before ? .notEnded : .unknown
    }

    /// Events of the old series Google still lists from the split on, once
    /// its rule ended: changed events whose day the rule no longer has.
    /// After an edit nobody is told (the new series invited them); after
    /// a delete, as the user chose. Only events from the instance's own
    /// original start on, each under its ETag. False when one could not be
    /// read or deleted.
    private func clearLeftovers(_ event: CalendarPanelEventRecord, seriesId: String, context: SplitContext,
                                notify: CalendarClient.SendUpdates, client api: CalendarClient) async -> Bool {
        let span = DateInterval(start: context.split.originalStart.addingTimeInterval(-Self.splitLookBack),
                                duration: Self.splitHorizon)
        guard let page = try? await api.seriesInstances(calendarId: event.calendarId, seriesId: seriesId,
                                                         in: span, showDeleted: false) else { return false }
        var clean = !page.truncated
        for left in page.events where left.status != "cancelled" {
            guard let original = left.originalStartTime ?? left.start,
                  let at = Self.splitInstant(original, zone: context.series.zone),
                  at >= context.split.originalStart else { continue }
            guard let etag = left.etag else { clean = false; continue }
            do {
                try await api.deleteEvent(calendarId: event.calendarId, eventId: left.id, etag: etag,
                                          sendUpdates: notify)
            } catch CalendarError.http(let code, _) where code == 404 || code == 410 {
                continue
            } catch {
                clean = false
            }
        }
        return clean
    }

    // MARK: Times

    /// The series' zone: its start's, else its calendar's, else the Mac's.
    static func seriesZone(_ master: GCalendarEvent, calendarZone: String?) -> TimeZone {
        [master.start?.timeZone, calendarZone].lazy.compactMap { $0 }.compactMap(TimeZone.init(identifier:)).first
            ?? .current
    }

    static func splitDay(_ time: GEventDateTime, zone: TimeZone) -> CalendarRecurrenceSplit.Day? {
        if let date = time.date { return CalendarRecurrenceSplit.Day(date) }
        return time.dateTime.flatMap(CalendarClient.parseDateTime).map { CalendarRecurrenceSplit.Day($0, in: zone) }
    }

    static func splitInstant(_ time: GEventDateTime, zone: TimeZone) -> Date? {
        if let dateTime = time.dateTime { return CalendarClient.parseDateTime(dateTime) }
        return time.date.flatMap { CalendarRecurrenceSplit.Day($0)?.date(at: (0, 0, 0), in: zone) }
    }

    /// The new series' first event: an all-day draft holds midnights of
    /// the display zone; a timed one is read on its own zone's wall clock.
    static func newStart(_ draft: CalendarEventDraft, zone: TimeZone) -> CalendarRecurrenceSplit.NewStart {
        if draft.isAllDay {
            return .init(day: .init(draft.start, in: zone), clock: nil, zone: zone)
        }
        let own = TimeZone(identifier: draft.timeZone) ?? zone
        let clock = CalendarRecurrenceSplit.Day.calendar(own).dateComponents([.hour, .minute, .second],
                                                                             from: draft.start)
        return .init(day: .init(draft.start, in: own), clock: (clock.hour ?? 0, clock.minute ?? 0, clock.second ?? 0),
                     zone: own)
    }

}

/// What the series dialog offers (`panelFollowingOffer`).
struct CalendarFollowingOffer: Equatable, Sendable {
    var offered: Bool
    /// Events after this one changed on their own; nil when unknown.
    var changedAfter: Int?

    init(offered: Bool, changedAfter: Int? = nil) {
        self.offered = offered
        self.changedAfter = changedAfter
    }
}

extension CalendarEventBody {
    /// What a split's new series copies from the instance: its text, colour,
    /// visibility, reminders and guest settings, as Google has them.
    static let followingKeys = ["summary", "description", "location", "colorId", "transparency", "visibility",
                                "reminders", "guestsCanModify", "guestsCanInviteOthers", "guestsCanSeeOtherGuests"]

    /// The new series of a "This and following" edit (pure): the instance
    /// as Google has it, the user's changes over it (as `patch`), the new
    /// times and lines. Guests: the instance's list with the user's change
    /// merged in, each answer reset (a new series is a new invitation), the
    /// user's own kept. The conference link is kept (`conference`: the
    /// insert needs `conferenceDataVersion=1`); a new Meet link is asked
    /// for when the user added one.
    static func following(_ instance: [String: Any], from old: CalendarEventDraft, to new: CalendarEventDraft,
                          recurrence: [String], id: String, displayZone: TimeZone,
                          requestId: String) -> (body: [String: Any], conference: Bool) {
        var body: [String: Any] = [:]
        for key in followingKeys { body[key] = instance[key] }
        var changes = patch(from: old, to: new, displayZone: displayZone, requestId: requestId)
        changes["start"] = nil
        changes["end"] = nil
        // A cleared colour is the calendar's: the instance's is not copied.
        for (key, value) in changes { body[key] = value is NSNull ? nil : value }
        body["id"] = id
        body["start"] = time(new.start, allDay: new.isAllDay, eventZone: new.timeZone, displayZone: displayZone,
                             clearing: false)
        body["end"] = time(new.end, allDay: new.isAllDay, eventZone: new.timeZone, displayZone: displayZone,
                           clearing: false)
        body["recurrence"] = recurrence
        let current = (instance["attendees"] as? [[String: Any]] ?? []).map { entry -> [String: Any] in
            var kept: [String: Any] = [:]
            for key in ["email", "displayName", "optional", "resource", "self"] { kept[key] = entry[key] }
            if entry["self"] as? Bool == true { kept["responseStatus"] = entry["responseStatus"] }
            return kept
        }
        let attendees = mergedAttendees(current, oldGuests: old.guests, newGuests: new.guests)
            .map { entry in entry.filter { $0.key != "self" } }
        if !attendees.isEmpty { body["attendees"] = attendees }
        var conference = body["conferenceData"] != nil
        if !conference, let data = instance["conferenceData"] as? [String: Any], data["conferenceId"] != nil {
            var copy: [String: Any] = [:]
            for key in ["conferenceId", "conferenceSolution", "entryPoints"] { copy[key] = data[key] }
            body["conferenceData"] = copy
            conference = true
        }
        return (body, conference)
    }
}
