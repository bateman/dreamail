import Foundation
import GRDB

/// The side panel's data (§7.1 of `docs/calendar-side-panel-analysis.md`,
/// DEC-110 and DEC-112), through `CalendarIntegration`, the Calendar
/// folder's only door: the same grants, token sources, rate-limit pause and
/// generation counter as the invitation card.
///
/// - Polling, not sync tokens: each refresh reads the calendar list (with
///   Google's colours and `selected`), colors.get once per launch, then the
///   window (today −7 / +30 days) of every shown calendar, and replaces that
///   calendar's window in the cache in one transaction.
/// - An account whose grant lacks `calendar.events` but has free/busy, and
///   every free/busy-only calendar, gets grey "Busy" blocks from
///   freebusy.query.
/// - The panel's own writes of the last two minutes stay over what a
///   refresh read (`CalendarPanelStore.merged`): a read begun before them,
///   or a list Google has not updated yet, does not undo them.
/// - 410: the calendar's cache is wiped and its window read again once.
/// - 429, or 403 with a rate-limit reason: the account pauses with a
///   truncated exponential backoff (or Google's `Retry-After`); its events
///   stay as cached and the staleness note says how old they are.
/// - A refresh that finishes after a disconnect or an account removal
///   writes nothing back (generation counter, and the store's grant check).
///
/// No new OAuth scope (DEC-112): calendarList.list and colors.get need
/// `calendar.calendarlist.readonly` (colors.get also takes
/// `calendar.events.freebusy`), events.list `calendar.events`, freebusy
/// `calendar.events.freebusy`: all in `CalendarScope.recommended`. The
/// panel's choice of calendars is never written back. Logs nothing.
extension CalendarIntegration {

    /// Every account's calendars as the panel knows them, for the connected
    /// accounts of `accountIds` (the picker and the grid).
    func panelCalendars(accountIds: [String]) async -> [CalendarPanelCalendarRecord] {
        guard deps.enabled else { return [] }
        for id in accountIds where !loaded.contains(id) { await load(accountId: id) }
        let connected = Set(accountIds.filter { status(for: $0).isConnected })
        let rows = (try? await deps.database().read { try CalendarPanelStore.calendars($0) }) ?? []
        return rows.filter { connected.contains($0.accountId) }
    }

    /// Accounts of `accountIds` without a usable Calendar connection: the
    /// picker offers "Connect Google Calendar for …".
    func panelUnconnected(accountIds: [String]) -> [String] {
        guard deps.enabled else { return [] }
        return accountIds.filter { !status(for: $0).isConnected }
    }

    /// Accounts whose grant reads event details, for the unified view's
    /// dedup (`CalendarPanelMerge.visible`).
    func panelReadsEvents(accountIds: [String]) -> Set<String> {
        Set(accountIds.filter { status(for: $0).grant?.canReadEvents == true })
    }

    /// The cached events of `calendars` overlapping `day`. Works offline.
    func panelEvents(in day: DateInterval,
                     calendars: [CalendarPanelCalendarRecord]) async -> [CalendarPanelEventRecord] {
        guard deps.enabled else { return [] }
        return (try? await deps.database().read {
            try CalendarPanelStore.events($0, in: day, calendars: calendars)
        }) ?? []
    }

    /// The panel's choice for one calendar, on this Mac only (DEC-112).
    func setPanelShown(_ shown: Bool, calendar: CalendarPanelCalendarRecord) async {
        guard deps.enabled else { return }
        try? await deps.database().write {
            try CalendarPanelStore.setShown($0, accountId: calendar.accountId,
                                            calendarId: calendar.calendarId, shown: shown)
        }
        panelRevision += 1
    }

    /// Refreshes the window of every connected account of `accountIds`,
    /// one after the other. Accounts paused by a rate limit are skipped.
    func panelRefresh(accountIds: [String], window: DateInterval, zone: TimeZone) async {
        for id in accountIds {
            await panelRefresh(accountId: id, window: window, zone: zone)
        }
    }

    /// One refresh per account at a time; one asked meanwhile (the picker
    /// just showed a calendar) runs once the current one ends, with the
    /// newest window and zone (past midnight, the window moved).
    func panelRefresh(accountId: String, window: DateInterval, zone: TimeZone) async {
        guard !panelRefreshing.contains(accountId) else {
            panelRefreshAgain[accountId] = (window, zone)
            return
        }
        panelRefreshing.insert(accountId)
        var next: (window: DateInterval, zone: TimeZone)? = (window, zone)
        while let request = next {
            panelRefreshAgain[accountId] = nil
            await panelRefreshOnce(accountId: accountId, window: request.window, zone: request.zone)
            next = panelRefreshAgain[accountId]
        }
        panelRefreshing.remove(accountId)
    }

    private func panelRefreshOnce(accountId: String, window: DateInterval, zone: TimeZone) async {
        guard deps.enabled else { return }
        if !loaded.contains(accountId) { await load(accountId: accountId) }
        guard case .connected(let grant) = status(for: accountId), !isPaused(accountId) else { return }
        let started = generation[accountId, default: 0]
        func isCurrent() -> Bool { generation[accountId, default: 0] == started }
        let client = self.client(accountId, grant)
        let db = deps.database()
        do {
            // Without the calendar list, the account's own address is its
            // primary calendar's id (never the shared alias "primary", which
            // two accounts would both have and the unified view would merge).
            let entries = grant.canListCalendars
                ? try await client.calendars()
                : [GCalendarListEntry(id: accountId, summary: accountId, timeZone: nil, primary: true,
                                      accessRole: "owner", selected: true)]
            if panelPalettes[accountId] == nil, grant.canListCalendars || grant.canReadAvailability {
                // Optional: without it, events take their calendar's colour.
                let palette = try? await client.colors()
                if isCurrent() { panelPalettes[accountId] = palette }
            }
            guard isCurrent() else { return }
            let palette = panelPalettes[accountId]
            let shown = try await db.write { db -> [CalendarPanelCalendarRecord] in
                try CalendarPanelStore.saveCalendarList(db, accountId: accountId, entries: entries,
                                                        palette: palette)
                try CalendarPanelStore.prune(db, accountId: accountId, canReadEvents: grant.canReadEvents,
                                             canReadAvailability: grant.canReadAvailability)
                return try CalendarPanelStore.calendars(db)
                    .filter { $0.accountId == accountId && $0.shown }
            }
            panelRevision += 1
            var busy: [CalendarPanelCalendarRecord] = []
            var unreadable: String?
            for calendar in shown {
                if grant.canReadEvents, !calendar.isBusyOnly {
                    let records: [CalendarPanelEventRecord]
                    do {
                        let read = try await panelWindow(client, accountId: accountId, calendar: calendar,
                                                        window: window, zone: zone, palette: palette,
                                                        clearOnGone: true)
                        records = read.records
                        // Past the page cap the window is read in part
                        // (earliest first): said, never silent.
                        if read.truncated, unreadable == nil { unreadable = Self.truncatedMessage }
                    } catch let error as CalendarError where Self.skipsOneCalendar(error) {
                        // That calendar only (deleted by its owner, access
                        // withdrawn): its cache stays, the others refresh.
                        unreadable = Self.message(for: error)
                        continue
                    }
                    guard isCurrent() else { return }
                    let at = now()
                    let mine = localWrites(accountId: accountId, calendarId: calendar.calendarId,
                                           window: window)
                    try await db.write {
                        try CalendarPanelStore.replaceWindow($0, accountId: accountId,
                                                             calendarId: calendar.calendarId,
                                                             events: records, at: at, keeping: mine)
                    }
                } else if grant.canReadAvailability {
                    busy.append(calendar)
                }
            }
            if !busy.isEmpty {
                let blocks = try await panelBusy(client, accountId: accountId, calendars: busy, in: window)
                guard isCurrent() else { return }
                let at = now()
                try await db.write { db in
                    for (calendarId, records) in blocks {
                        try CalendarPanelStore.replaceWindow(db, accountId: accountId, calendarId: calendarId,
                                                             events: records, at: at)
                    }
                }
            }
            panelRateLimits[accountId] = nil
            panelFailures[accountId] = unreadable
        } catch {
            if isCurrent() { notePanelFailure(error, accountId: accountId) }
        }
        if isCurrent() { panelRevision += 1 }
    }

    /// A day outside the cached window, read online for the panel and kept
    /// in memory only (§3.3). Nil when no account could be read.
    func panelFetch(day: DateInterval, calendars: [CalendarPanelCalendarRecord],
                    zone: TimeZone) async -> [CalendarPanelEventRecord]? {
        guard deps.enabled else { return nil }
        var all: [CalendarPanelEventRecord] = []
        var read = false
        for (accountId, list) in Dictionary(grouping: calendars, by: \.accountId) {
            // The user moved to another day: stop asking Google.
            guard !Task.isCancelled else { break }
            guard case .connected(let grant) = status(for: accountId), !isPaused(accountId) else { continue }
            let started = generation[accountId, default: 0]
            let client = self.client(accountId, grant)
            let palette = panelPalettes[accountId]
            do {
                var busy: [CalendarPanelCalendarRecord] = []
                for calendar in list {
                    if grant.canReadEvents, !calendar.isBusyOnly {
                        all += try await panelWindow(client, accountId: accountId, calendar: calendar,
                                                     window: day, zone: zone, palette: palette,
                                                     clearOnGone: false).records
                    } else if grant.canReadAvailability {
                        busy.append(calendar)
                    }
                }
                if !busy.isEmpty {
                    all += try await panelBusy(client, accountId: accountId, calendars: busy, in: day)
                        .values.flatMap { $0 }
                }
                read = true
            } catch {
                if generation[accountId, default: 0] == started {
                    notePanelFailure(error, accountId: accountId)
                }
            }
        }
        // Disconnected meanwhile: its events are not shown.
        let connected = all.filter { status(for: $0.accountId).isConnected }
        return read ? connected : nil
    }

    // MARK: The panel's own writes

    /// How long a refresh keeps a write of the panel's over what it read:
    /// longer than Google takes to list its own writes, short enough that
    /// a change made elsewhere meanwhile shows soon.
    static let localWriteLifetime: TimeInterval = 2 * 60
    static let localWriteLimit = 200

    /// A write Google took, kept for the refreshes to come. A later write
    /// on the same event replaces it; the ETags it had before are all kept,
    /// so a read lagging by two writes is still known as older.
    func noteLocalWrite(_ key: CalendarPanelLocalWrite.Key, _ change: CalendarPanelLocalWrite.Change) {
        pruneLocalWrites()
        var change = change
        if case .put(let record, let older) = change,
           case .put(let previous, let before)? = panelLocalWrites[key]?.change {
            change = .put(record, older: older.union(before).union([previous.etag].compactMap { $0 }))
        }
        panelLocalWrites[key] = CalendarPanelLocalWrite(key: key, change: change, at: now())
        if panelLocalWrites.count > Self.localWriteLimit,
           let oldest = panelLocalWrites.min(by: { $0.value.at < $1.value.at })?.key {
            panelLocalWrites[oldest] = nil
        }
    }

    /// The recent writes on one calendar a refresh keeps over its read.
    func localWrites(accountId: String, calendarId: String,
                     window: DateInterval) -> [CalendarPanelLocalWrite] {
        pruneLocalWrites()
        return panelLocalWrites.values.filter { $0.key.accountId == accountId && $0.key.calendarId == calendarId }
            .map { $0.within(window) }
    }

    /// Expired writes leave memory at every refresh and every new write.
    private func pruneLocalWrites() {
        let at = now()
        panelLocalWrites = panelLocalWrites.filter { at.timeIntervalSince($0.value.at) < Self.localWriteLifetime }
    }

    /// The panel leaves out an event waiting out its Undo notice or whose
    /// delete is under way, and one
    /// just deleted until its cache has dropped it (no flash back).
    func panelHides(_ event: CalendarPanelEventRecord) -> Bool {
        if panelUndo?.delete.hides(event) == true || panelDeleting.contains(where: { $0.hides(event) }) {
            return true
        }
        let at = now()
        func gone(_ key: CalendarPanelLocalWrite.Key) -> Bool {
            guard let write = panelLocalWrites[key],
                  at.timeIntervalSince(write.at) < Self.localWriteLifetime else { return false }
            if case .put = write.change { return false }
            return true
        }
        if gone(.init(accountId: event.accountId, calendarId: event.calendarId, eventId: event.eventId)) {
            return true
        }
        guard let series = event.recurringEventId else { return false }
        return gone(.init(accountId: event.accountId, calendarId: event.calendarId, eventId: series, series: true))
    }

    // MARK: Plumbing

    static let truncatedMessage = "Some events could not be shown: too many in this calendar."

    /// One calendar's events in `window`. A 410 (Google: start again) wipes
    /// the calendar's cache first when `clearOnGone`, then reads once more.
    /// Google documents 410 for `syncToken` and `updatedMin`, neither of
    /// which this sends: the branch is for that answer should it come.
    /// The mapping (sanitising, parsing, JSON) runs off the main actor.
    private func panelWindow(_ client: CalendarClient, accountId: String,
                             calendar: CalendarPanelCalendarRecord, window: DateInterval,
                             zone: TimeZone, palette: GColors?,
                             clearOnGone: Bool) async throws
        -> (records: [CalendarPanelEventRecord], truncated: Bool) {
        let page: CalendarEventPage
        do {
            page = try await client.panelEvents(calendarId: calendar.calendarId, in: window)
        } catch CalendarError.http(let code, _) where code == 410 {
            if clearOnGone {
                try await deps.database().write {
                    try CalendarPanelStore.clearEvents($0, accountId: accountId,
                                                       calendarId: calendar.calendarId)
                }
                panelRevision += 1
            }
            page = try await client.panelEvents(calendarId: calendar.calendarId, in: window)
        }
        let read = page
        let records = await Task.detached(priority: .utility) {
            read.events.compactMap {
                CalendarPanelStore.record($0, accountId: accountId, calendar: calendar,
                                          calendarTimeZone: read.calendarTimeZone, fallback: zone,
                                          palette: palette)
            }
        }.value
        return (records, page.truncated)
    }

    /// Busy blocks by calendar id; a calendar Google could not answer for
    /// is left out, so its cached blocks stay.
    private func panelBusy(_ client: CalendarClient, accountId: String,
                           calendars: [CalendarPanelCalendarRecord],
                           in window: DateInterval) async throws -> [String: [CalendarPanelEventRecord]] {
        let periods = try await client.freeBusy(calendarIds: calendars.map(\.calendarId), in: window)
        var blocks: [String: [CalendarPanelEventRecord]] = [:]
        for result in periods where !result.failed {
            guard let calendar = calendars.first(where: { $0.calendarId == result.calendarId }) else { continue }
            blocks[result.calendarId] = result.busy.enumerated().map {
                CalendarPanelStore.busyRecord($0.element, index: $0.offset, accountId: accountId,
                                              calendar: calendar)
            }
        }
        return blocks
    }

    /// A 403 or 404 on one calendar's events (not the API switched off,
    /// not a rate limit or a refused grant, which `classify` maps apart).
    static func skipsOneCalendar(_ error: CalendarError) -> Bool {
        if case .http(let code, _) = error, code == 403 || code == 404 { return !error.isAPINotEnabled }
        return false
    }

    /// A rate limit pauses the account (backoff); Google refusing the grant
    /// marks it as needing consent; being offline is no failure (the note
    /// says "Offline"). Messages carry no response body.
    func notePanelFailure(_ error: Error, accountId: String) {
        switch error as? CalendarError {
        case .rateLimited(let retryAfter)?:
            let attempt = panelRateLimits[accountId, default: 0] + 1
            panelRateLimits[accountId] = attempt
            pausedUntil[accountId] = now().addingTimeInterval(CalendarPanelPolling.backoff(
                attempt: attempt, retryAfter: retryAfter, jitter: Double.random(in: 0...1)))
            panelFailures[accountId] = Self.slowDownMessage
        case .notGranted(.none)?:
            needingConsent.insert(accountId)
            panelFailures[accountId] = Self.message(for: error)
        default:
            panelFailures[accountId] = TransientNetworkError.isTransient(error)
                ? nil : Self.message(for: error)
        }
    }
}
