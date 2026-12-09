import Foundation

/// Compose's "Help me schedule" (DEC-188): the sender's busy times, read
/// from the side panel's cache of the account's shown calendars, as the
/// panel draws them. Nothing is written; the refresh is the panel's own.
extension CalendarIntegration {
    /// Offered for the account: Calendar connected (any grant: free/busy
    /// alone draws busy blocks).
    func offersMeetingTimes(accountId: String) -> Bool {
        deps.enabled && status(for: accountId).isConnected
    }

    /// The cached events of the account's shown calendars in `interval`.
    func meetingEvents(accountId: String, in interval: DateInterval) async -> [CalendarPanelEventRecord] {
        await loadIfNeeded(accountId: accountId)
        let all = await panelCalendars(accountIds: [accountId])
        let shown = CalendarPanelMerge.visible(all, accountOrder: [accountId], scope: accountId,
                                               readsEvents: panelReadsEvents(accountIds: [accountId]))
        return await panelEvents(in: interval, calendars: shown)
    }

    /// The panel's window read again for the account (today −7 / +30).
    func meetingRefresh(accountId: String, calendar: Calendar) async {
        await panelRefresh(accountId: accountId, window: CalendarPanelStore.window(around: Date(), calendar: calendar),
                           zone: calendar.timeZone)
    }

    /// Gmail's suggestion over the cached events (`MeetingSlots.suggest`).
    func meetingSuggestions(accountId: String, minutes: Int, calendar: Calendar,
                            now: Date = Date()) async -> [Date] {
        // Fourteen working days fit in three weeks.
        let records = await meetingEvents(accountId: accountId, in: DateInterval(start: now, duration: 21 * 86_400))
        return MeetingSlots.suggest(after: now, minutes: minutes, busy: MeetingSlots.busy(records), calendar: calendar)
    }
}

extension MeetingSlots {
    /// The cached events that make the user busy: timed, not marked free,
    /// not declined. All-day events (trips, holidays, working location) do
    /// not block a time, as in Google Calendar.
    static func busy(_ records: [CalendarPanelEventRecord]) -> [DateInterval] {
        records.compactMap { record in
            guard !record.isAllDay, record.eventType != "workingLocation",
                  record.transparency != "transparent", record.selfResponse != "declined",
                  record.endAt > record.startAt else { return nil }
            return DateInterval(start: record.startAt, end: record.endAt)
        }
    }
}
