import SwiftUI
import AppKit
import Combine

/// The Calendar side panel's content: a day view as Gmail's panel (§3.2 of
/// `docs/calendar-side-panel-analysis.md`): Today, previous and next day,
/// the date, the all-day band, hour rows with the red current-time line,
/// and the zone label in the hour gutter. It opens on today, scrolled to
/// now. Behind `DREAMAIL_CALENDAR`; where it sits and how wide it is is
/// `ContentView`'s business (`CalendarPanelLayout`).
///
/// Its data (PR 2, read-only): the shown calendars of the connected
/// accounts, merged in the unified view and filtered in one account's view
/// (DEC-109), read from the encrypted cache (DEC-110) and refreshed every
/// 5 minutes ±25 % while the panel is open and the app active
/// (`CalendarPanelSync`). Offline it shows the cache; a day outside the
/// cached window is read online into memory only.
///
/// Event titles stay on screen: nothing here logs (DEC-113).
struct CalendarPanelView: View {
    /// `CalendarIntegration.shared`, or the demo's (`CalendarPanelDemo`).
    let integration: CalendarIntegration
    /// The accounts in the rail's order.
    let accountIds: [String]
    /// The account on screen; nil is the unified view.
    let scope: String?
    let offline: Bool
    /// Beside the column's content, or over it: its accessibility value, for
    /// the UI tests and VoiceOver.
    let pushed: Bool
    let onClose: () -> Void
    /// The account of the conversation open in the reading pane: where a
    /// new event goes by default (DEC-109).
    var defaultAccountId: String? = nil

    @State private var dayStart = Calendar.current.startOfDay(for: Date())
    @State private var calendars: [CalendarPanelCalendarRecord] = []
    @State private var events: [CalendarDayEvent] = []
    @State private var unavailableOffline = false
    @State private var allDayExpanded = false
    /// The header's date picker (a month grid popover).
    @State private var pickerShown = false
    /// The event clicked once (highlighted), and the one whose popover is
    /// open (a double click, Return or Space, "Open" in its menu).
    @State private var selected: String?
    @State private var opened: String?
    /// Return and Space on the selected event (`CalendarPanelKeys`), and a
    /// click outside the panel giving the keys back to the mail list.
    @State private var keyMonitor: Any?
    /// The panel's frame in the window, for that click.
    @State private var panelFrame = CGRect.zero
    /// UI tests only (`UITestCalendarProbe`): what changed the selection
    /// last, read from `calendarPanelSelectionProbe`. Demo ids, no titles.
    @State private var selectionTrail: [String] = []
    /// A day outside the cached window, read online: kept for that day and
    /// view, so the panel's other updates do not ask Google again.
    @State private var remoteDay: (key: RemoteKey, records: [CalendarPanelEventRecord])?
    // Writes (PR 3): the quick-create popover, the full editor, Gmail's
    // guest prompt, and the last write's message.
    @State private var quick: Editing?
    /// Where the quick-create popover points: the slot clicked, in the
    /// grid's content coordinates.
    @State private var quickAnchor = CGRect.zero
    @State private var sheet: Editing?
    /// The editor in the panel, in place of the day (DEC-129): "+",
    /// Edit, "More options" and "Create event" from a message open it.
    @State private var inline: Editing?
    /// The panel editor's x and ↗, passed down to the editor.
    @State private var inlineCloseTick = 0
    @State private var inlineExpandTick = 0
    /// The editor's own popover (the visibility "?") is open.
    @State private var editorPopover = false
    @State private var pendingPrompt: CalendarGuestPrompt?
    @State private var pendingWrite: PendingWrite?
    /// The guest prompt is up; `promptAnswer` is its button's choice, read
    /// once it has gone (nil: "Back", Esc, or closed another way).
    @State private var promptShown = false
    @State private var promptAnswer: CalendarSendUpdates?
    @State private var writing = false
    @State private var writeMessage: String?
    // PR 4: "This event / All events" before a write on a series (§10.5),
    // and drags (§10.6): the event under the pointer, and events drawn at
    // their dropped time until their write ends (a failed one goes back).
    @State private var scopeQuestion: PendingWrite?
    @State private var scopeShown = false
    @State private var scopeChoice: CalendarRecurrenceScope?
    /// The edit changes the series' calendar or rule: "All events" only.
    @State private var scopeAllOnly = false
    /// PR 5: "This and following events" is in the dialog (an edit or a
    /// delete the user may split, not on the series' first event).
    @State private var followingOffered = false
    /// Events after this one changed on their own (DEC-126): the dialog
    /// warns that the split does not keep their changes.
    @State private var followingChanged: Int?
    /// Google is being asked what the dialog offers: another write waits.
    @State private var askingScope = false
    /// Reset by SwiftUI when a drag ends or is cancelled.
    @GestureState private var dragging: DragState?
    @State private var moved: [String: DateInterval] = [:]
    /// "Create event" (§11): the request this panel has seen, when, and
    /// whether it asked for a refresh to find the account's calendars.
    @State private var messageEvent: (id: UUID, at: Date, refreshed: Bool)?

    struct DragState: Equatable {
        let id: String
        let span: DateInterval
    }

    struct Editing: Identifiable {
        let id = UUID()
        var draft: CalendarEventDraft
        /// As the editor first opened: Cancel asks only when it changed.
        var initial: CalendarEventDraft
        /// Nil for a new event.
        var original: CalendarPanelEventRecord?
        var layout: CalendarEventEditor.Layout
        /// A line under the description ("Create event" from an encrypted
        /// message).
        var notice: String?

        init(draft: CalendarEventDraft, original: CalendarPanelEventRecord?, layout: CalendarEventEditor.Layout,
             notice: String? = nil) {
            self.draft = draft
            initial = draft
            self.original = original
            self.layout = layout
            self.notice = notice
        }
    }

    struct PendingWrite {
        enum Kind {
            case create(CalendarEventDraft)
            case update(CalendarPanelEventRecord, CalendarEventDraft)
            case delete(CalendarPanelEventRecord)
            case respond(CalendarPanelEventRecord, CalendarResponse)
        }
        var kind: Kind
        /// The editor to reopen on "Back to editing".
        var editing: Editing?
        /// On an instance of a series: the instance or the whole series.
        var scope: CalendarRecurrenceScope = .thisEvent
        /// A drag's event: drawn at its new time until the write ends.
        var dragged: String?

        var record: CalendarPanelEventRecord? {
            switch kind {
            case .create: return nil
            case .update(let record, _), .delete(let record), .respond(let record, _): return record
            }
        }
    }

    private static let gutterWidth: CGFloat = 52

    private var calendar: Calendar { Calendar.current }
    private var day: DateInterval { CalendarDayLayout.day(containing: dayStart, calendar: calendar) }

    /// The accounts this view refreshes and offers in the picker.
    private var scopeAccounts: [String] {
        if let scope, accountIds.contains(scope) { return [scope] }
        return accountIds
    }

    private var visible: [CalendarPanelCalendarRecord] {
        CalendarPanelMerge.visible(calendars, accountOrder: accountIds, scope: scope,
                                   readsEvents: integration.panelReadsEvents(accountIds: accountIds))
    }

    private struct RemoteKey: Hashable {
        var day: Date
        var scope: String?
        var accounts: [String]
    }

    private struct ReloadKey: Hashable {
        var day: Date
        var revision: Int
        var scope: String?
        var accounts: [String]
        var offline: Bool
    }

    /// "Create event" from a message: tried again after each refresh.
    private struct MessageEventKey: Hashable {
        var request: UUID?
        var revision: Int
        /// An editor with changes holds the request until it closes.
        var editing: Bool
    }

    private struct PollKey: Hashable {
        var accounts: [String]
        var offline: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            if inline == nil {
                header
                statusRow
            }
            if integration.panelUndo != nil { undoBanner }
            if let writeMessage { writeBanner(writeMessage) }
            if let item = inline {
                // Two elements, the header and the editor: the panel's
                // identifier stays on the panel, never on a lone child.
                inlineHeader
                Divider()
                editor(item, binding: Binding(get: { inline?.draft ?? item.draft },
                                              set: { inline?.draft = $0 }))
            } else {
                Divider()
                allDayBand
                Divider()
                grid
            }
        }
        .background(Color.mailContent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarPanel")
        // Beside the content or over it, as its own element: a container's
        // value is not read out (UI tests, VoiceOver).
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(pushed ? "pushed" : "overlay")
                .accessibilityIdentifier("calendarPanelPlacement")
        }
        .overlay(alignment: .topTrailing) {
            if UITestCalendarProbe.isOn {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(selectionTrail.joined(separator: " | "))
                    .accessibilityIdentifier("calendarPanelSelectionProbe")
            }
        }
        .task(id: ReloadKey(day: dayStart, revision: integration.panelRevision, scope: scope,
                            accounts: accountIds, offline: offline)) {
            await reload()
        }
        // Polling while the panel is open (§7.1): never closed, never
        // offline, never while another app is active.
        .task(id: PollKey(accounts: scopeAccounts, offline: offline)) {
            guard !offline else { return }
            while !Task.isCancelled {
                if NSApp.isActive { await refresh(scopeAccounts) }
                let delay = CalendarPanelPolling.nextDelay(fraction: Double.random(in: -1...1))
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        // Back in front, or awake again: refresh now, not at the next tick.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !offline { Task { await refresh(scopeAccounts) } }
        }
        // The delete waits out its notice in `CalendarIntegration` (its
        // timer, kept when a layout change rebuilds this view); the panel
        // closed (`ContentView`), the app quitting (`MailStore`) or the Mac
        // asleep before then, it goes at once, as Gmail's: only Undo stops
        // it. Going offline, it is refused and comes back with "was not
        // deleted".
        // An answer given on an invitation card: read the calendars again.
        .onChange(of: integration.cardAnswerRevision) {
            if !offline { Task { await refresh(scopeAccounts) } }
        }
        .onChange(of: offline) { if offline { sendPendingDelete() } }
        .onDisappear { removeKeyMonitor() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            sendPendingDelete()
        }
        // A day outside the cached window is read again once a delete
        // has gone (its copy in memory still has the event).
        .onChange(of: integration.panelDeleting.count) { old, new in if new < old { remoteDay = nil } }
        // A delete that failed while the panel was closed: said now.
        .onChange(of: integration.panelNotice, initial: true) { _, notice in
            guard let notice else { return }
            writeMessage = notice.text
            integration.panelNotice = nil
        }
        .onChange(of: dayStart) {
            selected = nil
            opened = nil
        }
        .onChange(of: selected) {
            integration.panelOwnsKeys = selected != nil
            Self.trace($selectionTrail, "now \(selected ?? "nil")")
        }
        .onChange(of: opened) {
            integration.panelPopoverOpen = popoverOpen
            Self.trace($selectionTrail, "popover \(opened ?? "closed")")
        }
        .onChange(of: quick == nil) { integration.panelPopoverOpen = popoverOpen }
        // The editor in the panel owns Esc while the focus is in it.
        .onChange(of: inline == nil) { integration.panelEditorFrame = inline == nil ? nil : panelFrame }
        .onChange(of: panelFrame) { if inline != nil { integration.panelEditorFrame = panelFrame } }
        // "Create event" from a message (§11): the full editor, prefilled.
        .task(id: MessageEventKey(request: integration.panelCreateRequest?.id,
                                  revision: integration.panelRevision,
                                  editing: inline != nil || sheet != nil)) { await takeMessageEvent() }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { panelFrame = $0 }
        .onAppear { installKeyMonitor() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            if !offline, NSApp.isActive { Task { await refresh(scopeAccounts) } }
        }
        .sheet(item: $sheet) { item in
            editor(item, binding: Binding(get: { sheet?.draft ?? item.draft },
                                          set: { sheet?.draft = $0 }))
        }
        .onDisappear {
            integration.panelPopoverOpen = false
            integration.panelEditorFrame = nil
            closeGuard.editorHasChanges = false
        }
        // Closing the panel or the window over an editor with changes
        // (`CalendarPanelCloseGuard`): Gmail's question, as Esc and x ask.
        .onChange(of: editorHasChanges, initial: true) { closeGuard.editorHasChanges = editorHasChanges }
        .background(CalendarWindowCloseHook())
        .alert("Discard unsaved changes?", isPresented: Binding(
            get: { closeGuard.pending != nil },
            set: { if !$0 { closeGuard.keep() } })) {
            Button("Cancel", role: .cancel) { closeGuard.keep() }
                .accessibilityIdentifier("calendarDiscardKeep")
            Button("Discard", role: .destructive) {
                inline = nil
                sheet = nil
                closeGuard.discard()
            }
            .accessibilityIdentifier("calendarDiscardConfirm")
        }
        .alert(pendingPrompt?.title ?? "",
               isPresented: $promptShown, presenting: pendingPrompt) { prompt in
            if prompt.asksSend {
                Button("Send") { promptAnswer = .all }
                    .accessibilityIdentifier("calendarPromptSend")
                Button("Don't send") { promptAnswer = CalendarSendUpdates.none }
                    .accessibilityIdentifier("calendarPromptDontSend")
            } else {
                Button("Remove", role: .destructive) { promptAnswer = CalendarSendUpdates.none }
                    .accessibilityIdentifier("calendarPromptRemove")
            }
            // A drag or a delete has no editor to go back to.
            Button(pendingWrite?.editing == nil ? "Cancel" : prompt.backLabel, role: .cancel) { promptAnswer = nil }
                .accessibilityIdentifier("calendarPromptBack")
        }
        // However the prompt went away: its answer, else back (a drag goes
        // back to where it was, an edit to its editor).
        .onChange(of: promptShown) { _, shown in
            guard !shown, let write = pendingWrite else { return }
            pendingWrite = nil
            let answer = promptAnswer
            promptAnswer = nil
            if let answer { perform(write, answer) } else { back(write) }
        }
        // Before a write on an instance of a series (§10.5): Google
        // Calendar's three choices, "This and following events" only from
        // the series' second event, with its limits said under them.
        .confirmationDialog(scopeQuestion.map(Self.scopeTitle) ?? "",
                            isPresented: $scopeShown, titleVisibility: .visible,
                            presenting: scopeQuestion) { _ in
            if !scopeAllOnly {
                Button("This event") { scopeChoice = .thisEvent }
                    .accessibilityIdentifier("calendarScopeThis")
            }
            if followingOffered {
                Button("This and following events") { scopeChoice = .thisAndFollowing }
                    .accessibilityIdentifier("calendarScopeFollowing")
            }
            Button("All events") { scopeChoice = .allEvents }
                .accessibilityIdentifier("calendarScopeAll")
            Button("Cancel", role: .cancel) { scopeChoice = nil }
                .accessibilityIdentifier("calendarScopeCancel")
        } message: { write in
            if scopeAllOnly {
                Text(Self.allOnlyNote(write))
            } else if followingOffered {
                Text(Self.followingNote(write, changed: followingChanged))
            }
        }
        // However the dialog went away: on with the choice, else back.
        .onChange(of: scopeShown) { _, shown in
            guard !shown, var write = scopeQuestion else { return }
            scopeQuestion = nil
            let choice = scopeChoice
            scopeChoice = nil
            guard let choice else { cancelScope(write); return }
            write.scope = choice
            proceed(write)
        }
    }

    // MARK: Series, RSVP and drag (PR 4)

    static func scopeTitle(_ write: PendingWrite) -> String {
        switch write.kind {
        case .delete: return "Delete recurring event"
        case .respond: return "RSVP to recurring event"
        case .create, .update: return "Edit recurring event"
        }
    }

    /// Under "All events" when it is the only choice (DEC-129).
    static func allOnlyNote(_ write: PendingWrite) -> String {
        guard case .update(let record, let draft) = write.kind, draft.calendarId != record.calendarId else {
            return CalendarEventBody.seriesRepeatMessage
        }
        return CalendarEventBody.seriesMoveMessage
    }

    /// Under the series' choices when "This and following events" is one
    /// (DEC-126): what the split does, and, for an edit, a warning when
    /// events after this one have changes of their own it will not keep.
    static func followingNote(_ write: PendingWrite, changed: Int?) -> String {
        guard case .update = write.kind else {
            return "“This and following events” ends the series before this event."
        }
        var note = "“This and following events” makes them a new series: guests are invited to it again."
        switch changed {
        case 0?: break
        case 1?: note += " 1 later event was changed on its own: its changes won't be kept."
        case let n?: note += " \(n) later events were changed on their own: their changes won't be kept."
        case nil: note += " Changes made to single later events may not be kept."
        }
        return note
    }

    /// A write on an instance of a series asks which events first; others
    /// go on to the guest prompt. An edit or delete the user may split asks
    /// Google first whether this is the series' first event, where "This
    /// and following" is not offered (Google Calendar's rule).
    private func begin(_ write: PendingWrite) {
        guard let record = write.record, record.recurringEventId != nil else {
            proceed(write)
            return
        }
        guard !askingScope else {
            cancelScope(write)
            return
        }
        opened = nil
        scopeChoice = nil
        followingOffered = false
        followingChanged = nil
        scopeAllOnly = false
        let p = integration.panelPermissions(record, calendars: calendars, offline: offline)
        let splittable: Bool
        switch write.kind {
        case .update(_, let draft) where draft.calendarId != record.calendarId || draft.repeatEdited:
            // Another calendar or rule: the series as a whole (DEC-129).
            scopeAllOnly = true
            splittable = false
        case .update:
            splittable = p.editFields && record.organizerIsSelf && !record.attendeesOmitted && !record.guestsHidden
        case .delete: splittable = p.delete && !p.deleteRemovesOwnCopyOnly
        case .create, .respond: splittable = false
        }
        guard splittable else {
            scopeQuestion = write
            scopeShown = true
            return
        }
        let isOffline = offline
        askingScope = true
        Task {
            let offer = await integration.panelFollowingOffer(record, offline: isOffline)
            askingScope = false
            followingOffered = offer.offered
            followingChanged = offer.changedAfter
            scopeQuestion = write
            scopeShown = true
        }
    }

    private func cancelScope(_ write: PendingWrite) {
        if let id = write.dragged { moved[id] = nil }
        if let editing = write.editing { reopen(editing) }
    }

    /// The editor again where it was, with what was typed.
    private func reopen(_ editing: Editing) {
        switch editing.layout {
        case .quick: quick = editing
        case .panel: inline = editing
        case .sheet: sheet = editing
        }
    }

    private var closeGuard: CalendarPanelCloseGuard { .shared }

    /// The editor, in the panel or expanded, differs from how it opened.
    private var editorHasChanges: Bool {
        guard let open = inline ?? sheet else { return false }
        return CalendarEventDraft.hasUnsavedChanges(from: open.initial, to: open.draft)
    }

    /// A popover is up: the mailbox lets Esc through to it
    /// (`MailStore.calendarPanelOwnsKey`).
    /// The event's popover, quick create, or a popover of the editor (its
    /// visibility "?"): Esc is theirs, not the mailbox's.
    private var popoverOpen: Bool { opened != nil || quick != nil || editorPopover }

    /// Gmail's guest prompt where guests would hear of the write, then the
    /// write. An answer never asks: Google tells the organizer, as the
    /// invitation card's answer does (DEC-100).
    private func proceed(_ write: PendingWrite) {
        // Another write finished its way here meanwhile: this one is dropped.
        guard !writing else {
            if let id = write.dragged { moved[id] = nil }
            return
        }
        let prompt: CalendarGuestPrompt?
        switch write.kind {
        case .create(let d):
            prompt = CalendarGuestPrompt.forCreate(d)
        case .update(let original, let d):
            let old = CalendarEventDraft(original, zone: calendar.timeZone, calendarZone: calendarZone(of: original))
            prompt = CalendarGuestPrompt.forUpdate(
                from: old, to: d, hadHiddenGuests: original.guestsHidden || original.attendeesOmitted)
        case .delete(let record):
            prompt = CalendarGuestPrompt.forDelete(
                record, permissions: integration.panelPermissions(record, calendars: calendars, offline: offline))
        case .respond:
            prompt = nil
        }
        if let prompt { ask(prompt, write) } else { perform(write, .none) }
    }

    /// Yes / No / Maybe in the popover.
    private func respond(_ record: CalendarPanelEventRecord, _ response: CalendarResponse) {
        guard !writing, record.selfResponse != response.rawValue || record.recurringEventId != nil else { return }
        begin(PendingWrite(kind: .respond(record, response), editing: nil))
    }

    /// A drop on the grid, or a VoiceOver move: the event's new time, then
    /// the series question and the guest prompt; drawn there meanwhile.
    private func drop(_ record: CalendarPanelEventRecord, eventId: String, to span: DateInterval) {
        guard span.start != record.startAt || span.end != record.endAt else { return }
        var draft = CalendarEventDraft(record, zone: calendar.timeZone, calendarZone: calendarZone(of: record))
        draft.start = span.start
        draft.end = span.end
        moved[eventId] = span
        begin(PendingWrite(kind: .update(record, draft), editing: nil, dragged: eventId))
    }

    /// 15 minutes earlier or later (`steps` of 15 minutes), or longer or
    /// shorter: VoiceOver's way to drag (§14).
    private func nudge(_ event: CalendarDayEvent, day: DateInterval, steps: Int, resize: Bool) {
        guard let record = event.record, !writing, moved[event.id] == nil else { return }
        let dy = CGFloat(steps) * CalendarDayLayout.hourHeight / 4
        let span = resize
            ? CalendarPanelDrag.resized(start: record.startAt, end: record.endAt, by: dy, day: day)
            : CalendarPanelDrag.moved(start: record.startAt, end: record.endAt, by: dy, day: day)
        drop(record, eventId: event.id, to: span)
    }

    /// The body (`resize` false) or the bottom edge, in 15-minute steps.
    /// Measured in the window's space: the block moves under the pointer.
    private func dragGesture(_ event: CalendarDayEvent, day: DateInterval, resize: Bool) -> some Gesture {
        func span(_ dy: CGFloat) -> DateInterval? {
            guard let record = event.record, !writing, moved[event.id] == nil else { return nil }
            return resize
                ? CalendarPanelDrag.resized(start: record.startAt, end: record.endAt, by: dy, day: day)
                : CalendarPanelDrag.moved(start: record.startAt, end: record.endAt, by: dy, day: day)
        }
        return DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragging) { value, state, _ in
                state = span(value.translation.height).map { DragState(id: event.id, span: $0) }
            }
            .onChanged { _ in if opened == event.id { opened = nil } }
            .onEnded { value in
                guard let record = event.record, let end = span(value.translation.height) else { return }
                drop(record, eventId: event.id, to: end)
            }
    }

    // MARK: Writes (PR 3)

    /// Calendars of this view a new event can go to.
    private var writable: [CalendarPanelCalendarRecord] {
        integration.panelWritableCalendars(calendars).filter { scopeAccounts.contains($0.accountId) }
    }

    /// Everything allowed: what a new event's editor offers.
    private static let createPermissions = CalendarPanelPermissions(
        editFields: true, editGuests: true, addMeet: true, changeColor: true, move: true)

    private func newDraft(start: Date, end: Date) -> CalendarEventDraft? {
        guard let target = CalendarPanelNewEvent.defaultCalendar(
            writable, preferredAccount: defaultAccountId ?? scope, accountOrder: scopeAccounts) else { return nil }
        return CalendarEventDraft(accountId: target.accountId, calendarId: target.calendarId, start: start,
                                  end: end, timeZone: calendar.timeZone.identifier)
    }

    /// A click or a drag on an empty part of the grid (§10.3).
    private func newEvent(fromY: CGFloat, toY: CGFloat, day: DateInterval) {
        guard !offline else { writeMessage = CalendarPanelPermissions.offlineNote; return }
        let span = CalendarPanelNewEvent.span(fromY: fromY, toY: toY, day: day)
        guard let draft = newDraft(start: span.start, end: span.end) else {
            writeMessage = Self.noWritableMessage
            return
        }
        selected = nil
        Self.trace($selectionTrail, "new event")
        opened = nil
        let top = CalendarDayLayout.offset(of: span.start, in: day)
        quickAnchor = CGRect(x: Self.gutterWidth, y: top, width: 40,
                             height: max(CalendarDayLayout.offset(of: span.end, in: day) - top, 12))
        quick = Editing(draft: draft, original: nil, layout: .quick)
    }

    /// How long a request seen by the panel waits for the calendars.
    static let takeLimit: TimeInterval = 120

    static let noWritableMessage = "None of the calendars here can take new events."
    static let finishEditingMessage = "Save or close the event you're editing to create the new one."

    /// The "+" button: the next full hour today, 9:00 on another day.
    private func createFromButton() {
        // UI tests open every day at 8:00, as another day (`scroll`): a
        // new event at the next full hour from the real clock was off the
        // top of the view before 8:00 (UTC on CI) and its double click
        // landed on nothing. As on another day, it goes to 9:00.
        let now = UITestCalendarProbe.isOn ? Date.distantPast : Date()
        let start: Date
        if day.contains(now) {
            start = min(CalendarMessageEvent.start(now: now, calendar: calendar),
                        day.end.addingTimeInterval(-CalendarPanelNewEvent.defaultLength))
        } else {
            start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day.start) ?? day.start
        }
        guard let draft = newDraft(start: start, end: start.addingTimeInterval(CalendarPanelNewEvent.defaultLength))
        else {
            writeMessage = Self.noWritableMessage
            return
        }
        selected = nil
        Self.trace($selectionTrail, "create button")
        opened = nil
        inline = Editing(draft: draft, original: nil, layout: .panel)
    }

    /// "Create event" from a message (§11): the full editor on the
    /// message account's primary calendar (else its first writable one),
    /// at the next full hour today, prefilled; nothing is saved before
    /// "Save". Without a writable calendar of that account, or offline, the
    /// banner says why.
    private func takeMessageEvent() async {
        guard let request = integration.panelCreateRequest else { return }
        // Never over an editor with changes (the panel's is not modal):
        // the request waits until it closes, as Gmail keeps a draft.
        if let open = inline ?? sheet, CalendarEventDraft.hasUnsavedChanges(from: open.initial, to: open.draft) {
            writeMessage = Self.finishEditingMessage
            return
        }
        let now = Date()
        // Its age counts until the panel first sees it (it could not open);
        // once seen, it waits for a first refresh at most `takeLimit`.
        if messageEvent?.id != request.id {
            guard now.timeIntervalSince(request.at) < CalendarMessageEvent.lifetime else {
                integration.panelCreateRequest = nil
                return
            }
            messageEvent = (request.id, now, false)
        }
        guard let seen = messageEvent, now.timeIntervalSince(seen.at) < Self.takeLimit else {
            integration.panelCreateRequest = nil
            return
        }
        guard !offline else {
            integration.panelCreateRequest = nil
            writeMessage = CalendarPanelPermissions.offlineNote
            return
        }
        let all = await integration.panelCalendars(accountIds: [request.accountId])
        // Taken once: a newer request, or none, wins.
        guard integration.panelCreateRequest?.id == request.id else { return }
        let targets = integration.panelWritableCalendars(all).filter { $0.accountId == request.accountId }
        guard let target = targets.first(where: \.isPrimary) ?? targets.first else {
            // A panel never opened before has no calendars cached yet: kept
            // until its first refresh ends (`panelRevision` runs this again).
            // Not in this task: a new revision cancels it, and the refresh.
            if integration.panelRefreshing.contains(request.accountId) { return }
            if all.isEmpty, !seen.refreshed {
                messageEvent?.refreshed = true
                let accounts = [request.accountId]
                Task { await refresh(accounts) }
                return
            }
            integration.panelCreateRequest = nil
            writeMessage = Self.noWritableMessage
            return
        }
        integration.panelCreateRequest = nil
        // UI tests: 9:00 today, as the "+" button (`createFromButton`).
        let today = CalendarDayLayout.day(containing: Date(), calendar: calendar)
        let start = UITestCalendarProbe.isOn
            ? calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today.start) ?? today.start
            : CalendarMessageEvent.start(now: Date(), calendar: calendar)
        var draft = CalendarEventDraft(accountId: target.accountId, calendarId: target.calendarId, start: start,
                                       end: start.addingTimeInterval(CalendarPanelNewEvent.defaultLength),
                                       timeZone: calendar.timeZone.identifier)
        draft.title = request.title
        draft.details = request.details
        draft.guests = request.guests
        selected = nil
        opened = nil
        quick = nil
        dayStart = calendar.startOfDay(for: start)
        Self.trace($selectionTrail, "create from message")
        sheet = nil
        inline = Editing(draft: draft, original: nil, layout: .panel,
                         notice: request.encrypted ? CalendarMessageEvent.encryptedNote : nil)
    }

    private func calendarZone(of record: CalendarPanelEventRecord) -> String? {
        calendars.first { $0.accountId == record.accountId && $0.calendarId == record.calendarId }?.timeZone
    }

    private func edit(_ record: CalendarPanelEventRecord) {
        opened = nil
        // Return and Space type in the editor, never open the event.
        selected = nil
        let editing = Editing(draft: CalendarEventDraft(record, zone: calendar.timeZone,
                                                        calendarZone: calendarZone(of: record)),
                              original: record, layout: .panel)
        inline = editing
        // The series' rule, for the "Repeat" menu's words: wherever the
        // editor is by then (expanded, or closed).
        guard record.recurringEventId != nil else { return }
        let isOffline = offline
        Task {
            guard let lines = await integration.panelSeriesRecurrence(record, offline: isOffline) else { return }
            if inline?.id == editing.id { inline?.draft.recurrence = lines }
            if sheet?.id == editing.id { sheet?.draft.recurrence = lines }
        }
    }

    private func delete(_ record: CalendarPanelEventRecord) {
        opened = nil
        begin(PendingWrite(kind: .delete(record), editing: nil))
    }

    private func save(_ item: Editing) {
        quick = nil
        sheet = nil
        inline = nil
        let d = item.draft
        if let original = item.original {
            begin(PendingWrite(kind: .update(original, d), editing: item))
        } else {
            proceed(PendingWrite(kind: .create(d), editing: item))
        }
    }

    private func ask(_ prompt: CalendarGuestPrompt, _ write: PendingWrite) {
        pendingWrite = write
        pendingPrompt = prompt
        promptAnswer = nil
        promptShown = true
    }

    /// "Back to editing": the editor again, with what was typed; a drag
    /// goes back where it was.
    private func back(_ write: PendingWrite) {
        if let id = write.dragged { moved[id] = nil }
        if let editing = write.editing { reopen(editing) }
    }

    /// A delete waits out "Event deleted · Undo" first.
    private func perform(_ write: PendingWrite, _ send: CalendarSendUpdates) {
        if case .delete(let record) = write.kind {
            // A new notice replaces the previous one, whose delete goes.
            integration.panelBeginUndo(
                CalendarPanelPendingDelete(record: record, scope: write.scope,
                                           generation: integration.generation[record.accountId, default: 0]),
                send: send, offline: offline, window: CalendarPanelStore.window(around: Date(), calendar: calendar),
                zone: calendar.timeZone)
            return
        }
        writing = true
        writeMessage = nil
        let window = CalendarPanelStore.window(around: Date(), calendar: calendar)
        let zone = calendar.timeZone
        let isOffline = offline
        Task {
            let result: CalendarPanelWriteResult
            switch write.kind {
            case .create(let draft):
                result = await integration.panelCreate(draft, sendUpdates: send, offline: isOffline,
                                                       window: window, zone: zone)
            case .update(let record, let draft):
                result = await integration.panelUpdate(record, to: draft, scope: write.scope, sendUpdates: send,
                                                       offline: isOffline, window: window, zone: zone)
            case .delete:
                preconditionFailure("a delete waits out its notice (`panelBeginUndo`)")
            case .respond(let record, let response):
                result = await integration.panelRespond(record, response: response, scope: write.scope,
                                                        offline: isOffline, window: window, zone: zone)
            }
            writing = false
            writeMessage = result.message
            // A day outside the cached window is read again (before the
            // reload below, or it would draw the old copy).
            remoteDay = nil
            // A dropped event stays at its new time until the cache has it;
            // a write that did not go puts it back where it was.
            if let id = write.dragged {
                if result.saved { await reload() }
                moved[id] = nil
            }
            // A write that did not go keeps what was typed, unless the
            // event changed or went meanwhile (the editor's copy is stale).
            let stale = [CalendarIntegration.changedElsewhereMessage, CalendarIntegration.goneMessage]
                .contains(result.message ?? "")
            if !result.saved, !stale, let editing = write.editing { reopen(editing) }
        }
    }

    /// The editor in the panel: expand (↗) and close (x), above its
    /// scrolling fields, as Gmail's side panel.
    private var inlineHeader: some View {
        HStack(spacing: 10) {
            Spacer()
            Button { inlineExpandTick += 1 } label: {
                Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Open in a larger editor")
            .accessibilityIdentifier("calendarEditorExpand")
            Button { inlineCloseTick += 1 } label: {
                Label("Close", systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Close")
            .accessibilityIdentifier("calendarEditorClose")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarPanelEditor")
        .onAppear { CalendarEscTrace.log("panel editor appeared") }
        .onDisappear { CalendarEscTrace.log("panel editor disappeared") }
    }

    @ViewBuilder
    private func editor(_ item: Editing, binding: Binding<CalendarEventDraft>) -> some View {
        let permissions = item.original.map { integration.panelPermissions($0, calendars: calendars,
                                                                          offline: offline) }
            ?? Self.createPermissions
        let choices: [CalendarPanelCalendarRecord] = {
            guard let original = item.original else { return writable }
            let own = calendars.filter { $0.accountId == original.accountId && $0.calendarId == original.calendarId }
            guard permissions.move else { return own }
            let others = integration.panelWritableCalendars(calendars)
                .filter { $0.accountId == original.accountId && $0.calendarId != original.calendarId }
            return own + others
        }()
        let palette = (integration.panelPalettes[binding.wrappedValue.accountId]?.event ?? [:])
            .compactMap { key, pair in LabelRGB.normalizedHex(pair.background).map { (id: key, hex: $0) } }
            .sorted { (Int($0.id) ?? 0) < (Int($1.id) ?? 0) }
        let videoLink = item.original.flatMap {
            CalendarPanelLinks.meetJoin(hangoutLink: $0.hangoutLink, entryPoints: $0.entryPointList)
                ?? CalendarPanelLinks.otherVideo(entryPoints: $0.entryPointList)
        }
        let hasVideo = videoLink != nil || item.original?.conferenceStatus == "pending"
        CalendarEventEditor(
            draft: binding, original: item.original, initial: item.initial, layout: item.layout,
            calendars: choices, palette: palette,
            permissions: permissions, videoLink: videoLink, hasVideo: hasVideo, busy: writing,
            notice: item.notice,
            onSave: { draft in
                var saved = item
                saved.draft = draft
                save(saved)
            },
            onCancel: {
                CalendarEscTrace.log("panel onCancel closes the editor")
                quick = nil
                sheet = nil
                inline = nil
            },
            onMoreOptions: item.layout != .quick ? nil : { draft in
                var more = item
                more.draft = draft
                more.layout = .panel
                quick = nil
                inline = more
            },
            onExpand: item.layout != .panel ? nil : { draft in
                // The same editor, as typed, in the large one.
                var large = item
                large.draft = draft
                large.layout = .sheet
                inline = nil
                sheet = large
            },
            closeTick: item.layout == .panel ? inlineCloseTick : 0,
            expandTick: item.layout == .panel ? inlineExpandTick : 0,
            onPopover: { shown in
                CalendarEscTrace.log("panel editor popover \(shown)")
                editorPopover = shown
                integration.panelPopoverOpen = opened != nil || quick != nil || shown
            })
    }

    private func sendPendingDelete() {
        integration.panelSendUndo(offline: offline,
                                  window: CalendarPanelStore.window(around: Date(), calendar: calendar),
                                  zone: calendar.timeZone)
    }

    private var undoBanner: some View {
        HStack(spacing: 6) {
            Text("Event deleted")
                .font(.system(size: 11))
                .accessibilityIdentifier("calendarPanelUndoNotice")
            Spacer(minLength: 0)
            Button("Undo") { integration.panelUndo = nil }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityIdentifier("calendarPanelUndo")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.12))
    }

    /// The day's events, less those waiting out a delete notice or being
    /// deleted (a whole series' instances for "All events"), each dragged
    /// one at its new time.
    private var shownEvents: [CalendarDayEvent] {
        let shown = events.filter { event in
            guard let r = event.record else { return true }
            return !integration.panelHides(r)
        }
        guard dragging != nil || !moved.isEmpty else { return shown }
        return shown.map { event in
            if let drag = dragging, drag.id == event.id { return event.moved(to: drag.span) }
            return moved[event.id].map { event.moved(to: $0) } ?? event
        }
    }

    private func writeBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(message)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("calendarPanelWriteMessage")
            Spacer(minLength: 0)
            Button { writeMessage = nil } label: { Label("Dismiss", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.yellow.opacity(0.18))
    }

    // MARK: Data

    private func refresh(_ accounts: [String]) async {
        let window = CalendarPanelStore.window(around: Date(), calendar: calendar)
        await integration.panelRefresh(accountIds: accounts, window: window, zone: calendar.timeZone)
    }

    private func reload() async {
        let shownDay = day
        let all = await integration.panelCalendars(accountIds: accountIds)
        let drawn = CalendarPanelMerge.visible(all, accountOrder: accountIds, scope: scope,
                                               readsEvents: integration.panelReadsEvents(accountIds: accountIds))
        let window = CalendarPanelStore.window(around: Date(), calendar: calendar)
        var records: [CalendarPanelEventRecord] = []
        var unavailable = false
        if window.start <= shownDay.start, shownDay.end <= window.end {
            records = await integration.panelEvents(in: shownDay, calendars: drawn)
        } else if offline {
            unavailable = true
        } else {
            let key = RemoteKey(day: shownDay.start, scope: scope, accounts: accountIds)
            if let cached = remoteDay, cached.key == key {
                // Accounts disconnected since then are not shown.
                let connected = Set(all.map(\.accountId))
                records = cached.records.filter { connected.contains($0.accountId) }
            } else {
                records = await integration.panelFetch(day: shownDay, calendars: drawn,
                                                       zone: calendar.timeZone) ?? []
                guard !Task.isCancelled else { return }
                remoteDay = (key, records)
            }
        }
        // A later day may have been chosen meanwhile, or a newer reload
        // (after a disconnect) started.
        guard shownDay == day, !Task.isCancelled else { return }
        let names = Dictionary(all.map { (CalendarPanelStore.CalendarKey(accountId: $0.accountId,
                                                                        calendarId: $0.calendarId), $0.name) },
                               uniquingKeysWith: { a, _ in a })
        calendars = all
        unavailableOffline = unavailable
        events = records.map { record in
            CalendarDayEvent(record, calendarName: names[CalendarPanelStore.CalendarKey(
                accountId: record.accountId, calendarId: record.calendarId)] ?? record.calendarId)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Button("Today") { dayStart = calendar.startOfDay(for: Date()) }
                .accessibilityIdentifier("calendarPanelToday")
                .help("Today")
            Button { move(by: -1) } label: {
                Label("Previous day", systemImage: "chevron.left")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("calendarPanelPrevious")
            .help("Previous day")
            Button { move(by: 1) } label: {
                Label("Next day", systemImage: "chevron.right")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("calendarPanelNext")
            .help("Next day")
            Button { pickerShown.toggle() } label: {
                HStack(spacing: 3) {
                    Text(CalendarMonthGrid.shortDate(day.start, calendar: calendar))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(CalendarDayLayout.dateLabel(day, calendar: calendar))
            .accessibilityHint("Choose a day")
            .accessibilityIdentifier("calendarPanelDate")
            .help("Choose a day")
            .popover(isPresented: $pickerShown, arrowEdge: .bottom) {
                CalendarDatePicker(selected: dayStart, calendar: calendar,
                                   onPick: { picked in
                                       dayStart = calendar.startOfDay(for: picked)
                                       pickerShown = false
                                   })
            }
            // While the picker is open Return and Space must not open a
            // selected event behind it.
            .onChange(of: pickerShown) { _, shown in if shown { selected = nil } }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Label("Hide Calendar", systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("calendarPanelClose")
            .help("Hide Calendar", shortcut: .calendar)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// Under the header, so the header stays as narrow as the overlay can
    /// get (§8.2): the staleness note, the picker, Refresh.
    private var statusRow: some View {
        HStack(spacing: 6) {
            stalenessNote
            Spacer(minLength: 0)
            Button { createFromButton() } label: {
                Label("Create event", systemImage: "plus")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(offline || writing)
            .accessibilityIdentifier("calendarPanelCreate")
            .help(offline ? CalendarPanelPermissions.offlineNote : "Create event")
            picker
            Button {
                remoteDay = nil
                Task { await refresh(scopeAccounts) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(offline)
            .accessibilityIdentifier("calendarPanelRefresh")
            .help(offline ? "You're offline" : "Refresh")
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private func move(by days: Int) {
        if let next = calendar.date(byAdding: .day, value: days, to: dayStart) {
            dayStart = calendar.startOfDay(for: next)
        }
    }

    /// The panel's own choice of calendars (§9): per account, Google's
    /// `selected` by default, kept on this Mac only and never sent to
    /// Google; separate from the calendars counted for conflicts (DEC-046).
    private var picker: some View {
        let unconnected = integration.panelUnconnected(accountIds: scopeAccounts)
        return Menu {
            ForEach(scopeAccounts, id: \.self) { account in
                let own = calendars.filter { $0.accountId == account }
                if !own.isEmpty {
                    Section(account) {
                        ForEach(own, id: \.calendarId) { entry in
                            Toggle(isOn: Binding(
                                get: { entry.shown },
                                set: { shown in
                                    Task {
                                        await integration.setPanelShown(shown, calendar: entry)
                                        if shown, !offline { await refresh([account]) }
                                    }
                                })) {
                                Label {
                                    Text(entry.name)
                                } icon: {
                                    Image(systemName: "circle.fill")
                                        .foregroundStyle(Self.color(entry.colorHex))
                                }
                            }
                            .accessibilityIdentifier("calendarPicker.\(account).\(entry.calendarId)")
                        }
                    }
                }
            }
            ForEach(unconnected, id: \.self) { account in
                SettingsLink { Text("Connect Google Calendar for \(account)…") }
            }
        } label: {
            Label("Calendars", systemImage: "checklist")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityIdentifier("calendarPanelPicker")
        .help("Calendars shown in this panel")
    }

    /// "Updated 10:42" or "Offline · events as of 10:42" (§3.3), the
    /// oldest account's; the tooltip names each account and any failure.
    private var stalenessNote: some View {
        TimelineView(.everyMinute) { context in
            let drawn = visible
            let refreshed: [(accountId: String, at: Date?)] = accountIds
                .filter { id in drawn.contains { $0.accountId == id } }
                .map { id in
                    let times = drawn.filter { $0.accountId == id }.map(\.refreshedAt)
                    let at: Date? = times.contains { $0 == nil } ? nil : times.compactMap { $0 }.min()
                    return (accountId: id, at: at)
                }
            let failures = scopeAccounts.compactMap { id in
                integration.panelFailures[id].map { "\(id): \($0)" }
            }
            if let note = CalendarPanelStaleness.note(
                refreshed: refreshed, offline: offline, now: context.date,
                time: { $0.formatted(date: .omitted, time: .shortened) }) {
                Text(note.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(([note.help] + failures).filter { !$0.isEmpty }.joined(separator: "\n"))
                    .accessibilityIdentifier("calendarPanelStaleness")
            } else if !failures.isEmpty {
                Text("Some calendars could not be updated")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failures.joined(separator: "\n"))
                    .accessibilityIdentifier("calendarPanelStaleness")
            }
        }
    }

    // MARK: All-day band

    private var allDayBand: some View {
        let all = CalendarDayLayout.allDayEvents(shownEvents, on: day)
        let limit = CalendarDayLayout.allDayRows
        let shown = allDayExpanded || all.count <= limit ? all : Array(all.prefix(limit - 1))
        return HStack(alignment: .top, spacing: 0) {
            // The zone label sits at the top of the hour gutter, as Google
            // Calendar's.
            Text(CalendarDayLayout.zoneLabel(calendar.timeZone, at: day.start))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: Self.gutterWidth, alignment: .center)
                .padding(.top, 4)
                .help(calendar.timeZone.localizedName(for: .standard, locale: .current)
                      ?? calendar.timeZone.identifier)
                .accessibilityIdentifier("calendarPanelZone")
            VStack(alignment: .leading, spacing: 2) {
                ForEach(shown) { event in
                    eventChip(event, compact: true)
                        .frame(height: 20)
                }
                if all.count > limit {
                    Button(allDayExpanded ? "Show less" : "+\(all.count - shown.count) more") {
                        allDayExpanded.toggle()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
            .padding(.vertical, 3)
            .padding(.trailing, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarPanelAllDay")
    }

    // MARK: Hour grid

    private var grid: some View {
        let shownDay = day
        let marks = CalendarDayLayout.hourStarts(of: shownDay)
        let height = CalendarDayLayout.height(of: shownDay)
        return ScrollViewReader { reader in
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    // Hour rows: a label in the gutter, a line across.
                    VStack(spacing: 0) {
                        ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in
                            HStack(alignment: .top, spacing: 0) {
                                Text(index == 0 ? "" : CalendarDayLayout.hourLabel(mark, calendar: calendar))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .frame(width: Self.gutterWidth - 6, alignment: .trailing)
                                    .padding(.trailing, 6)
                                    .offset(y: -6)
                                VStack(spacing: 0) {
                                    Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                                    Spacer(minLength: 0)
                                }
                            }
                            .frame(height: CalendarDayLayout.hourHeight)
                            .id(index)
                        }
                    }
                    GeometryReader { geo in
                        let width = max(geo.size.width - Self.gutterWidth - 8, 0)
                        // An empty slot: click for an hour, drag for a span
                        // (§10.3). Events above it take their own clicks.
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: width, height: height)
                            .offset(x: Self.gutterWidth)
                            // A click: SpatialTapGesture (a zero-distance drag
                            // is not reliably reported for a plain click in a
                            // scroll view). A drag: its span.
                            .onTapGesture(coordinateSpace: .local) { point in
                                newEvent(fromY: point.y, toY: point.y, day: shownDay)
                            }
                            .gesture(DragGesture(minimumDistance: 4).onEnded { value in
                                newEvent(fromY: value.startLocation.y, toY: value.location.y, day: shownDay)
                            })
                            .accessibilityHidden(true)
                        newEventPlaceholder(day: shownDay, width: width)
                        ForEach(CalendarDayLayout.layout(shownEvents, on: shownDay), id: \.event.id) { placed in
                            eventChip(placed.event, compact: placed.isShort, day: shownDay)
                                .frame(width: max(placed.width * width - 2, 0),
                                       height: max(placed.height - 2, 0))
                                .offset(x: Self.gutterWidth + placed.x * width, y: placed.top + 1)
                        }
                        currentTimeLine(day: shownDay, width: width)
                    }
                }
                .frame(height: height)
                // On the grid itself, a view that is always there and
                // visible: on a transparent, non-hit-testable block the
                // popover did not show in CI.
                .popover(isPresented: Binding(get: { quick != nil }, set: { if !$0 { quick = nil } }),
                         attachmentAnchor: .rect(.rect(quickAnchor)), arrowEdge: .leading) {
                    if let item = quick {
                        editor(item, binding: Binding(get: { quick?.draft ?? item.draft },
                                                      set: { quick?.draft = $0 }))
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Calendar, \(CalendarDayLayout.dateLabel(shownDay, calendar: calendar))")
                .accessibilityIdentifier("calendarPanelGrid")
            }
            .overlay {
                if unavailableOffline {
                    Text("Not available offline")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityIdentifier("calendarPanelUnavailable")
                }
            }
            .onAppear { scroll(reader, day: shownDay) }
            .onChange(of: dayStart) { scroll(reader, day: day) }
        }
    }

    /// The new event's block while its quick-create popover is open. The
    /// form stays open when All day is ticked or another day picked: only
    /// the block hides.
    @ViewBuilder
    private func newEventPlaceholder(day: DateInterval, width: CGFloat) -> some View {
        if let item = quick, item.draft.start < day.end, item.draft.end > day.start, !item.draft.isAllDay {
            let top = CalendarDayLayout.offset(of: item.draft.start, in: day)
            let bottom = CalendarDayLayout.offset(of: item.draft.end, in: day)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.accentColor.opacity(0.35))
                .frame(width: max(width - 2, 0), height: max(bottom - top - 2, 12))
                .overlay(alignment: .topLeading) {
                    Text(item.draft.title.isEmpty ? CalendarPanelStore.untitled : item.draft.title)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(4)
                }
                .allowsHitTesting(false)
                .offset(x: Self.gutterWidth, y: top + 1)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("calendarNewEventBlock")
        }
    }

    private func scroll(_ reader: ScrollViewProxy, day: DateInterval) {
        // UI tests open every day at 8:00, as another day: scrolled to now,
        // the demo's morning events went off the top after midday (UTC on
        // CI) and the tests' clicks landed on the header above them.
        let now = UITestCalendarProbe.isOn ? Date.distantPast : Date()
        let row = CalendarDayLayout.initialScrollRow(day: day, now: now, calendar: calendar)
        // After the first layout, or the rows are not there to scroll to.
        DispatchQueue.main.async { reader.scrollTo(row, anchor: .top) }
    }

    /// The red line at now, with a dot, refreshed every minute. Today only.
    private func currentTimeLine(day: DateInterval, width: CGFloat) -> some View {
        TimelineView(.everyMinute) { context in
            if day.contains(context.date) {
                let y = CalendarDayLayout.offset(of: context.date, in: day)
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.red).frame(width: width, height: 2)
                    Circle().fill(Color.red).frame(width: 10, height: 10).offset(x: -5)
                }
                .offset(x: Self.gutterWidth, y: y - 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Now, \(context.date.formatted(date: .omitted, time: .shortened))")
                .accessibilityIdentifier("calendarPanelNowLine")
            }
        }
    }

    // MARK: Events

    static func color(_ hex: String?) -> Color {
        let rgb = LabelRGB(hexString: hex) ?? LabelRGB(hex: 0x039BE5)
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    /// The user's answer drawn as Google Calendar draws it [A]: declined
    /// struck through on a light fill, not answered outlined, maybe on a
    /// lighter fill with a dashed outline; past events faded. The answer is
    /// also in the VoiceOver label, never only in the colour.
    ///
    /// In the hours (`day` set), an event whose time the user may change
    /// (§10.4, §10.6) moves by dragging its body and gets longer or shorter
    /// by dragging its bottom edge, in 15-minute steps; VoiceOver has the
    /// same as actions (§14).
    ///
    /// As Gmail's: a click selects the event (one at a time); a double
    /// click, Return or Space opens its popover; a right click shows its
    /// actions, as the popover allows them. VoiceOver's default action
    /// opens the popover.
    private func eventChip(_ event: CalendarDayEvent, compact: Bool, day: DateInterval? = nil) -> some View {
        let rgb = LabelRGB(hexString: event.colorHex) ?? LabelRGB(hex: 0x039BE5)
        let color = Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
        // Google's text colour, else white or dark, whichever reads.
        let solidText: Color = event.textHex.map { Self.color($0) }
            ?? (rgb.contrast(with: .white) >= rgb.contrast(with: .black) ? .white : .black)
        let response = event.record?.organizerIsSelf == true ? nil : event.record?.selfResponse
        let style = ChipStyle(response: response)
        let times = event.isAllDay ? nil : Self.timeRange(event)
        let isPast = event.end < Date()
        let permissions = event.record.map { integration.panelPermissions($0, calendars: calendars, offline: offline) }
        let dragDay: DateInterval? = day.flatMap { day in
            permissions.map { CalendarPanelDrag.canDrag(event, day: day, permissions: $0) } == true ? day : nil
        }
        return eventBlock(event, compact: compact, style: style, color: color, solidText: solidText,
                          response: response, times: times, isPast: isPast, dragDay: dragDay)
        // A click, as the grid's own empty slots take theirs; the drag
        // needs some distance first, so a click is never a move. The
        // double click is simultaneous: the first click selects at once.
        .onTapGesture { selectEvent(event) }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            Self.trace($selectionTrail, "double \(event.id)")
            openDetails(event)
        })
        .gesture(dragGesture(event, day: dragDay ?? DateInterval(), resize: false),
                 including: dragDay == nil ? .subviews : .all)
        .contextMenu { eventMenu(event, permissions: permissions) }
        .popover(isPresented: Binding(get: { opened == event.id },
                                      set: { if !$0, opened == event.id { opened = nil } }),
                 arrowEdge: .leading) {
            CalendarEventPopover(event: event, actions: event.record.flatMap {
                record -> CalendarEventPopover.Actions? in
                record.busyOnly ? nil : CalendarEventPopover.Actions(
                    permissions: permissions ?? CalendarPanelPermissions(),
                    onEdit: { edit(record) },
                    onDelete: { delete(record) },
                    onRespond: { respond(record, $0) })
            })
        }
        .help([event.title, times, event.calendarName].compactMap { $0 }.joined(separator: "\n"))
        // The bottom edge, over the block (its own element, outside the
        // block's gestures): its drag changes the end.
        .overlay(alignment: .bottom) {
            if let dragDay {
                ResizeEdge(title: event.title)
                    .gesture(dragGesture(event, day: dragDay, resize: true))
            }
        }
    }

    /// The drawn block and its accessibility element, before any gesture,
    /// menu or popover (`eventChip`); split off so the compiler type-checks
    /// each half in time.
    private func eventBlock(_ event: CalendarDayEvent, compact: Bool, style: ChipStyle, color: Color,
                            solidText: Color, response: String?, times: String?, isPast: Bool,
                            dragDay: DateInterval?) -> some View {
        let label = ([event.title, times ?? "All day", "calendar \(event.calendarName)"]
            + [CalendarEventPopover.responseLabel(response)].compactMap { $0 }).joined(separator: ", ")
        let isSelected = selected == event.id
        let traits: AccessibilityTraits = isSelected ? [.isButton, .isSelected] : .isButton
        return VStack(alignment: .leading, spacing: 1) {
            Text(event.title)
                .font(.system(size: 11, weight: .semibold))
                .strikethrough(style == .declined)
                .lineLimit(compact ? 1 : 2)
            if !compact, let times {
                Text(times).font(.system(size: 10)).lineLimit(1)
            }
        }
        .foregroundStyle(style == .solid ? solidText : Color.primary)
        .padding(.horizontal, 5)
        .padding(.vertical, compact ? 1 : 3)
        // `minHeight: 0`: the block is its slot's height even when its two
        // lines are taller (they are clipped), so its frame, its bottom
        // edge and its accessibility frame are where it is drawn.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .background(style.fill(color), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay {
            if style == .outlined || style == .tentative {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(color, style: StrokeStyle(lineWidth: 1.5,
                                                            dash: style == .tentative ? [4, 2] : []))
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary, lineWidth: 2)
            }
        }
        .opacity(isPast ? 0.6 : 1)
        .clipped()
        .contentShape(Rectangle())
        // The element is the drawn block, made before the gestures, the
        // menu and the popover, so its frame is where the block is drawn.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(traits)
        // XCUITest on macOS does not read `isSelected` from the trait: the
        // value says it too, as the popover's answer buttons do.
        .accessibilityValue(isSelected ? "selected" : "")
        .accessibilityAction { openDetails(event) }
        .accessibilityActions {
            if let dragDay {
                Button("Move 15 minutes earlier") { nudge(event, day: dragDay, steps: -1, resize: false) }
                Button("Move 15 minutes later") { nudge(event, day: dragDay, steps: 1, resize: false) }
                Button("Make 15 minutes shorter") { nudge(event, day: dragDay, steps: -1, resize: true) }
                Button("Make 15 minutes longer") { nudge(event, day: dragDay, steps: 1, resize: true) }
            }
        }
        .accessibilityIdentifier("calendarEvent")
    }

    private func selectEvent(_ event: CalendarDayEvent) {
        selected = event.id
        Self.trace($selectionTrail, "tap \(event.id)")
    }

    /// The probe's trail, kept short; nothing outside the UI tests.
    private static func trace(_ trail: Binding<[String]>, _ step: String) {
        guard UITestCalendarProbe.isOn else { return }
        trail.wrappedValue = Array((trail.wrappedValue + [step]).suffix(16))
    }

    /// The mailbox's key monitor runs first and takes Return and Space for
    /// the mail list; while an event is selected it lets them through
    /// (`panelOwnsKeys`) and this one opens the event. Not focus: a focused
    /// block would also fight the drag and resize gestures. A click outside
    /// the panel clears the selection, and the keys are the mail's again.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        let selected = $selected, opened = $opened, frame = $panelFrame, trail = $selectionTrail
        let integration = integration
        let kinds: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown]
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: kinds) { event in
            // ⌘W over an editor with changes: the question first.
            if event.type == .keyDown, event.keyCode == 13,
               event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               CalendarPanelCloseGuard.shared.editorHasChanges, let window = event.window,
               !DialogKeyOwnership.owns(window) {
                CalendarPanelCloseGuard.shared.close { window.performClose(nil) }
                return nil
            }
            guard event.type == .keyDown else {
                guard let content = event.window?.contentView else { return event }
                let inside = CalendarPanelKeys.isInside(event.locationInWindow,
                                                        contentHeight: content.bounds.height,
                                                        panel: frame.wrappedValue)
                if UITestCalendarProbe.isOn {
                    let place: String = inside ? "in" : "out"
                    let window: String = event.window.map { String(describing: type(of: $0)) } ?? "nil"
                    let key: String = NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil"
                    let was: String = selected.wrappedValue ?? "nil"
                    // The AppKit view the click goes to: a platform view over
                    // the blocks would take it before SwiftUI's gestures.
                    let hit = content.superview?.hitTest(event.locationInWindow)
                        ?? content.hitTest(content.convert(event.locationInWindow, from: nil))
                    let hitName: String = hit.map { String(describing: type(of: $0)) } ?? "nil"
                    let step = "mouse\(event.clickCount) \(place) at \(event.locationInWindow) window \(window) "
                    Self.trace(trail, step + "key \(key) hit \(hitName) was \(was) "
                        + "popoverOpen \(integration.panelPopoverOpen)")
                }
                if !inside, selected.wrappedValue != nil { selected.wrappedValue = nil }
                return event
            }
            guard let id = selected.wrappedValue, opened.wrappedValue == nil, !event.isARepeat,
                  CalendarPanelKeys.opens(keyCode: event.keyCode, modifiers: event.modifierFlags),
                  !DialogKeyOwnership.owns(event.window),
                  !TextFocus.isEditing(event.window?.firstResponder) else { return event }
            opened.wrappedValue = id
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        integration.panelOwnsKeys = false
        integration.panelPopoverOpen = false
    }

    private func openDetails(_ event: CalendarDayEvent) {
        selectEvent(event)
        opened = event.id
    }

    /// The right click's menu: the popover's actions, with its permissions
    /// and the same series question and guest prompt behind them.
    @ViewBuilder
    private func eventMenu(_ event: CalendarDayEvent, permissions: CalendarPanelPermissions?) -> some View {
        let groups = CalendarEventMenuItem.groups(permissions: event.record == nil ? nil : permissions,
                                                  busyOnly: event.record?.busyOnly ?? true)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.title) { item in
                Button { menuAction(item, on: event) } label: {
                    Label(item.title, systemImage: item.symbol)
                }
                .disabled(!item.isEnabled(permissions))
            }
        }
    }

    private func menuAction(_ item: CalendarEventMenuItem, on event: CalendarDayEvent) {
        guard item != .open, let record = event.record else { return openDetails(event) }
        switch item {
        case .open: openDetails(event)
        case .edit: edit(record)
        case .delete, .removeFromCalendar: delete(record)
        case .yes: respond(record, .accepted)
        case .no: respond(record, .declined)
        case .maybe: respond(record, .tentative)
        }
    }

    /// The draggable bottom edge of an event: the up-down cursor on it.
    private struct ResizeEdge: View {
        let title: String
        @State private var cursorPushed = false

        var body: some View {
            Color.clear
                .frame(height: 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside, !cursorPushed {
                        NSCursor.resizeUpDown.push()
                        cursorPushed = true
                    } else if !inside, cursorPushed {
                        NSCursor.pop()
                        cursorPushed = false
                    }
                }
                .onDisappear {
                    if cursorPushed { NSCursor.pop() }
                    cursorPushed = false
                }
                // Found by the UI tests; VoiceOver has the block's own
                // "longer / shorter" actions instead.
                .accessibilityElement()
                .accessibilityLabel("End of \(title)")
                .accessibilityIdentifier("calendarEventResize")
        }
    }

    private enum ChipStyle {
        case solid, declined, outlined, tentative

        init(response: String?) {
            switch response {
            case "declined": self = .declined
            case "needsAction": self = .outlined
            case "tentative": self = .tentative
            default: self = .solid
            }
        }

        func fill(_ color: Color) -> Color {
            switch self {
            case .solid: return color
            case .declined: return color.opacity(0.25)
            case .outlined: return Color.mailContent
            case .tentative: return color.opacity(0.35)
            }
        }
    }

    static func timeRange(_ event: CalendarDayEvent) -> String {
        let start = event.start.formatted(date: .omitted, time: .shortened)
        let end = event.end.formatted(date: .omitted, time: .shortened)
        return "\(start) to \(end)"
    }
}

/// The panel's leading edge: drag to resize (§8.2). The container decides
/// the width and what moves.
struct CalendarPanelResizeHandle: View {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void
    @State private var cursorPushed = false

    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside, !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !inside, cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            // Closed with the pointer on it (⌥⌘K): no cursor left pushed.
            .onDisappear {
                if cursorPushed { NSCursor.pop() }
                cursorPushed = false
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { onChanged($0.translation.width) }
                    .onEnded { _ in onEnded() }
            )
            .accessibilityHidden(true)
    }
}

/// The toggle at the window's top-right corner (DEC-111). Only with
/// `DREAMAIL_CALENDAR`; ⌥⌘K is the View menu's "Show Calendar"
/// (`DreaMailApp`), so the shortcut works wherever the focus is.
struct CalendarPanelButton: View {
    @AppStorage(CalendarPanelLayout.shownKey) private var shown = false

    var body: some View {
        // The look of the sidebar toggle on macOS 27, measured in CI (the
        // title-bar screenshot and the frames the UI test prints): a glass
        // circle 36 pt across, inside a 44 x 52 pt button (the toolbar item's
        // hit area, as tall as the title bar), the symbol centred. A `.glass`
        // button style came out 26 pt whatever the control size, so the
        // circle is drawn here, with the same interactive glass (hover and
        // pressed). Like the toolbar buttons it keeps its colour while the
        // panel is open (the "on" state is for accessibility only). A toolbar
        // item would give all this for free, but this is a title-bar
        // accessory: a toolbar item broke the split dividers (#182).
        Button {
            // Closing asks first when the panel's editor holds changes.
            if shown { CalendarPanelCloseGuard.shared.close { shown = false } } else { shown = true }
        } label: {
            Image(systemName: "calendar")
                .font(.system(size: 17, weight: .regular))
                .frame(width: 36, height: 36)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(shown ? "Hide Calendar" : "Show Calendar")
        // XCUITest on macOS does not read `isSelected` from the trait: the
        // value says it too.
        .accessibilityValue(shown ? "on" : "off")
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityIdentifier("calendarPanelButton")
        .help(shown ? "Hide Calendar" : "Show Calendar", shortcut: .calendar)
    }
}

/// Puts `CalendarPanelButton` in the window's title bar, at its trailing end:
/// after every toolbar item of every column, so it never moves with the
/// layout, the dividers or the panel, never goes into a toolbar's overflow
/// menu when a column is narrow, and adds nothing to a column's toolbar
/// (whose items count towards the column's minimum width).
struct CalendarTitlebarButton: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { InstallerView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class InstallerView: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("calendarPanelAccessory")

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window,
                  !window.titlebarAccessoryViewControllers.contains(where: {
                      $0.identifier == Self.identifier }) else { return }
            let host = NSHostingView(rootView: CalendarPanelButton().padding(.horizontal, 8))
            host.frame.size = host.fittingSize
            let accessory = NSTitlebarAccessoryViewController()
            accessory.identifier = Self.identifier
            accessory.view = host
            accessory.layoutAttribute = .trailing
            window.addTitlebarAccessoryViewController(accessory)
        }
    }
}

/// The panel's column: the content is laid out narrower by `panelWidth`
/// (the pushed panel, drawn over the freed trailing side), but the column
/// reports the content's own size, so the panel never raises the column's
/// minimum width. With a fixed-width reserve beside the content, the split
/// view could not shrink the column below content plus panel, and a window
/// shrink took the width from the sidebar instead (CI run 46740342918).
struct CalendarColumnLayout: Layout {
    var panelWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                       cache: inout ()) {
        guard let content = subviews.first else { return }
        let width = max(bounds.width - min(panelWidth, bounds.width), 0)
        content.place(at: bounds.origin, anchor: .topLeading,
                      proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

/// UI tests only (`DREAMAIL_UI_TEST=1`): the panel shows, as an accessibility
/// label, the widths its last opening decided from. Never event data.
enum UITestCalendarProbe {
    static let isOn = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"
}

/// The window's red close button asks first when the panel's editor holds
/// changes (`CalendarPanelCloseGuard`); its own action runs otherwise, and
/// is put back when the panel goes.
struct CalendarWindowCloseHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HookView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class HookView: NSView {
        private weak var button: NSButton?
        private weak var originalTarget: AnyObject?
        private var originalAction: Selector?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            restore()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let close = window?.standardWindowButton(.closeButton) else { return }
            button = close
            originalTarget = close.target
            originalAction = close.action
            close.target = self
            close.action = #selector(closeClicked(_:))
        }

        private func restore() {
            guard let button else { return }
            button.target = originalTarget
            button.action = originalAction
            self.button = nil
        }

        @objc private func closeClicked(_ sender: Any?) {
            let target = originalTarget, action = originalAction, window = window
            CalendarPanelCloseGuard.shared.close {
                if let action {
                    NSApp.sendAction(action, to: target, from: sender)
                } else {
                    window?.performClose(nil)
                }
            }
        }
    }
}
