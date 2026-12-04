import SwiftUI
import AppKit

/// The event editor of the Calendar side panel (§10.3 and §10.4 of
/// `docs/calendar-side-panel-analysis.md`), laid out as Google
/// Calendar's quick editor in Gmail on the web: a large title without a
/// border, then one row per field with a grey icon in a fixed column and
/// dividers between rows: time (date and time chips, all day, time zone,
/// repeat), guests as chips, Google Meet, place, description, calendar
/// and colour; the blue Save at the bottom right. It opens in the panel in
/// place of the day (`Layout.panel`, DEC-129), with close and expand at the
/// top; expand (↗, Gmail's "More options") moves it, as typed, to a sheet.
/// A new event opens here too, from "+" or from a click, a double click or
/// a drag on an empty slot (DEC-132): no popover. Cancel, Esc and close
/// ask before dropping changes, as Gmail's "Discard unsaved changes?".
/// Fields the permission table refuses are dimmed. Saving is the panel's
/// (`CalendarPanelView`): this view only edits the draft. The description
/// is plain text: DreaMail does not write HTML descriptions (one with
/// formatting is read-only here).
/// Nothing logs (DEC-113).
struct CalendarEventEditor: View {
    @Binding var draft: CalendarEventDraft
    /// Nil for a new event.
    let original: CalendarPanelEventRecord?
    /// The draft as the editor opened: Cancel asks only when it changed.
    let initial: CalendarEventDraft
    let layout: Layout
    /// Calendars the event can go to, grouped by account in the picker.
    let calendars: [CalendarPanelCalendarRecord]
    /// The event palette of the draft's account: key and `#rrggbb`.
    let palette: [(id: String, hex: String)]
    let permissions: CalendarPanelPermissions
    /// The event's video link (Meet first), shown in the Meet row.
    var videoLink: URL? = nil
    /// The event already has a video link, or one is being made: no
    /// "Add Google Meet".
    let hasVideo: Bool
    let busy: Bool
    /// A line under the description.
    var notice: String? = nil
    /// Save and expand get the draft with the guests still typed in the
    /// field, as Gmail takes them along.
    let onSave: (CalendarEventDraft) -> Void
    let onCancel: () -> Void
    /// The panel's ↗: the same draft, as typed, in the large editor.
    var onExpand: ((CalendarEventDraft) -> Void)? = nil
    /// The panel's x and ↗ (`CalendarPanelView`'s header, outside the
    /// scrolling fields): each change asks to close or expand.
    var closeTick = 0
    var expandTick = 0
    /// A popover of the editor's own opened or closed (the visibility
    /// "?"): the panel then owns Esc as for its other popovers, so the
    /// mailbox's Esc does not act behind it.
    var onPopover: (Bool) -> Void = { _ in }

    /// Where the editor is: the Calendar panel in place of the day, or the
    /// large editor in a sheet.
    enum Layout { case panel, sheet }

    /// The panel's narrowest width (`CalendarPanelLayout.minWidth`) less
    /// the padding and the icon column: what the guests' suggestions get.
    static let panelSuggestionWidth: CGFloat = 260

    /// Google Calendar's names for the event palette's keys.
    static let colourNames = ["1": "Lavender", "2": "Sage", "3": "Grape", "4": "Flamingo", "5": "Banana",
                              "6": "Tangerine", "7": "Peacock", "8": "Graphite", "9": "Blueberry",
                              "10": "Basil", "11": "Tomato"]

    /// The guests field's text not yet a chip.
    @State private var guestInput = ""
    @State private var datePicked: DateField?
    @FocusState private var titleFocused: Bool
    /// "Discard unsaved changes?" is up.
    @State private var confirmDiscard = false
    /// "Event time zone" is up (a series).
    @State private var zoneDialog = false
    /// "Custom recurrence" is up, on this rule; the menu's identity, bumped
    /// when "Custom…" is picked.
    @State private var customDialog = false
    @State private var customOpened: CalendarCustomRecurrence.Opened?
    @State private var repeatMenuRevision = 0
    /// The visibility "?" is open: Esc closes it, not the editor. The
    /// popover is in the editor's view tree, so its Esc reaches the
    /// editor's exit command too.
    @State private var visibilityHelp = false
    /// When the popover closed itself on that same Esc, before the exit
    /// command came: that Esc was the help's too.
    @State private var visibilityHelpClosedAt: Date?

    private enum DateField: String, Identifiable {
        case start, end
        var id: String { rawValue }
    }

    /// A timed event's days and times are shown and picked in its own zone,
    /// as Google Calendar's editor; an all-day event's in the Mac's.
    private var calendar: Calendar {
        var c = Calendar.current
        if !draft.isAllDay { c.timeZone = zone }
        return c
    }
    /// Fixed in the sheet; the panel's width in the panel.
    private var width: CGFloat? { layout == .sheet ? 460 : nil }
    /// The fixed icon column, as `TokenAddressField`'s label column.
    private static let iconColumn: CGFloat = 30

    /// The draft with the guests as typed.
    private var committed: CalendarEventDraft {
        var d = draft
        d.guests = CalendarGuestChips.guests(chips: draft.guests, typed: guestInput)
        return d
    }

    private var problem: String? { CalendarEventBody.problem(committed) }

    var body: some View {
        Group {
            if layout == .panel {
                // The fields scroll; Cancel and Save stay at the bottom.
                VStack(spacing: 0) {
                    ScrollView { fields.padding(16) }
                    Divider()
                    buttons
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    fields
                    buttons
                }
                .padding(16)
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: layout == .panel ? CGFloat.infinity : nil, alignment: .leading)
        // A container: its identifier must not replace the fields' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarEventEditor")
        .onExitCommand {
            CalendarEscTrace.log("editor onExitCommand help \(visibilityHelp) justClosed \(helpJustClosed)")
            if visibilityHelp || helpJustClosed {
                setVisibilityHelp(false)
            } else if layout == .panel {
                requestCancel("onExitCommand")
            }
        }
        .onDisappear {
            CalendarEscTrace.log("editor disappeared help \(visibilityHelp)")
            if visibilityHelp { onPopover(false) }
        }
        .onChange(of: closeTick) { requestCancel("close button") }
        .onChange(of: expandTick) { onExpand?(committed) }
        .sheet(isPresented: $customDialog) { customDialogView }
        .alert("Discard unsaved changes?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("calendarDiscardKeep")
            Button("Discard", role: .destructive) { onCancel() }
                .accessibilityIdentifier("calendarDiscardConfirm")
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .padding(.bottom, 8)
            Divider()
            row("clock", "Time") { times }
            Divider()
            guests
            row("video", "Video conferencing") { meet }
            Divider()
            row("mappin.and.ellipse", "Location") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Add location", text: $draft.location)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .disabled(!permissions.editFields || original?.locationLossy == true)
                        .accessibilityIdentifier("calendarEditorLocation")
                    // A pasted Zoom, Teams, Meet or Webex link: its join
                    // button, as the event's details will show it.
                    if let pasted = CalendarPastedMeeting.find(location: draft.location, details: "") {
                        Link(destination: pasted.url) {
                            Label("Join with \(pasted.service)", systemImage: "video")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .help(pasted.url.absoluteString)
                        .accessibilityIdentifier("calendarEditorLocationJoin")
                    }
                }
            }
            Divider()
            row("text.alignleft", "Description") { description }
            Divider()
            row("calendar", "Calendar") { calendarRow }
            Divider()
            row("bell", "Notifications") { notificationRows }
            Divider()
            row("briefcase", "Busy or free and visibility") { settingsRow }
            notes
        }
    }

    /// The "?" popover's state, told to the panel in the same call that
    /// changes it: the mailbox's key monitor reads `panelPopoverOpen` for
    /// the very Esc that closes the popover, before any `onChange` runs.
    private func setVisibilityHelp(_ shown: Bool) {
        CalendarEscTrace.log("editor help \(visibilityHelp) -> \(shown)")
        if !shown, visibilityHelp { visibilityHelpClosedAt = Date() }
        visibilityHelp = shown
        onPopover(shown)
    }

    private var visibilityHelpBinding: Binding<Bool> {
        Binding(get: { visibilityHelp }, set: { setVisibilityHelp($0) })
    }

    /// The Esc that closed the "?" popover can reach the editor after it.
    private var helpJustClosed: Bool {
        visibilityHelpClosedAt.map { Date().timeIntervalSince($0) < 0.5 } ?? false
    }

    /// Cancel, Esc and close: at once when nothing changed, else after
    /// Gmail's question.
    private func requestCancel(_ source: String) {
        CalendarEscTrace.log("editor requestCancel from \(source) help \(visibilityHelp) justClosed \(helpJustClosed)")
        // Esc in the "?" popover closes only the popover, whichever path
        // it took to get here (Cancel's key equivalent, the exit command).
        if source != "close button", visibilityHelp || helpJustClosed {
            setVisibilityHelp(false)
            return
        }
        if CalendarEventDraft.hasUnsavedChanges(from: initial, to: committed) {
            confirmDiscard = true
        } else {
            onCancel()
        }
    }

    /// One field: its grey icon in the fixed column, then the field.
    private func row<Content: View>(_ symbol: String, _ name: String,
                                    @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: Self.iconColumn, height: 22)
                .accessibilityLabel(name)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }

    // MARK: Title

    private var title: some View {
        TextField("Add title", text: $draft.title)
            .textFieldStyle(.plain)
            .font(.system(size: 20))
            .focused($titleFocused)
            .padding(.leading, Self.iconColumn + 6)
            .padding(.vertical, 4)
            // No border; Google's underline, blue and thicker on focus.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(titleFocused ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(height: titleFocused ? 2 : 1)
                    .padding(.leading, Self.iconColumn + 6)
            }
            .disabled(!permissions.editFields || original?.titleLossy == true)
            .accessibilityIdentifier("calendarEditorTitle")
            .onAppear { if original == nil { titleFocused = true } }
    }

    // MARK: Time

    private var times: some View {
        VStack(alignment: .leading, spacing: 6) {
            if layout == .panel, !draft.isAllDay {
                // The panel is narrow: the date on its own line, as
                // Gmail's side panel.
                dateChip(.start)
                HStack(spacing: 4) { timeChips }
            } else {
                HStack(spacing: 4) {
                    dateChip(.start)
                    if draft.isAllDay {
                        Text("–").foregroundStyle(.secondary)
                        dateChip(.end)
                    } else {
                        timeChips
                    }
                }
            }
            HStack(spacing: 12) {
                Toggle("All day", isOn: allDayBinding)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("calendarEditorAllDay")
                if !draft.isAllDay { zoneLink }
            }
            repeatMenu
        }
        .font(.system(size: 13))
        .disabled(!permissions.editFields)
    }

    @ViewBuilder
    private var timeChips: some View {
        startMenu
        Text("–").foregroundStyle(.secondary)
        endMenu
        if !calendar.isDate(draft.start, inSameDayAs: draft.end) { dateChip(.end) }
    }

    private func chip<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        label()
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
    }

    /// "Friday, December 4": a click opens the month grid.
    private func dateChip(_ field: DateField) -> some View {
        let date = field == .start ? draft.start : (draft.isAllDay ? lastDay : draft.end)
        return Button { datePicked = field } label: {
            chip { Text(date.formatted(dayStyle)) }
        }
        .buttonStyle(.plain)
        .help(field == .start ? "Start date" : "End date")
        .accessibilityIdentifier(field == .start ? "calendarEditorDate" : "calendarEditorEndDate")
        .popover(item: Binding(get: { datePicked == field ? field : nil },
                               set: { if $0 == nil, datePicked == field { datePicked = nil } }),
                 arrowEdge: .bottom) { _ in
            CalendarDatePicker(selected: date, calendar: calendar) { day in
                pick(day, for: field)
                datePicked = nil
            }
        }
    }

    /// A new day, the time of day kept: the start keeps the length, as
    /// Google Calendar's; the end never goes before the start.
    private func pick(_ day: Date, for field: DateField) {
        let clock = calendar.dateComponents([.hour, .minute, .second],
                                            from: field == .start ? draft.start : draft.end)
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = clock.hour
        parts.minute = clock.minute
        parts.second = clock.second
        let moved = draft.isAllDay ? calendar.startOfDay(for: day) : calendar.date(from: parts) ?? day
        switch field {
        case .start:
            draft = draft.movingStart(to: moved, calendar: calendar)
        case .end where draft.isAllDay:
            draft.end = calendar.date(byAdding: .day, value: 1, to: max(moved, calendar.startOfDay(for: draft.start)))
                ?? draft.end
        case .end:
            draft.end = max(moved, draft.start)
        }
    }

    private var dayStyle: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.timeZone = calendar.timeZone
        return style
    }

    /// Start time: a chip you can type in, with a list of the day's
    /// quarter hours. The length is kept (`movingStart`).
    private var startMenu: some View {
        CalendarTimeChip(
            time: draft.start,
            rows: CalendarTimeChoices.starts(on: draft.start, calendar: calendar),
            calendar: calendar,
            parse: { CalendarTimeChoices.parse($0, on: draft.start, calendar: calendar) },
            onCommit: { draft = draft.movingStart(to: $0, calendar: calendar) },
            identifier: "calendarEditorStart",
            help: "Start time")
    }

    /// End time: the list begins at the start and shows each length.
    private var endMenu: some View {
        CalendarTimeChip(
            time: draft.end,
            rows: CalendarTimeChoices.ends(after: draft.start),
            length: { CalendarTimeChoices.length(from: draft.start, to: $0) },
            calendar: calendar,
            parse: { CalendarTimeChoices.parseEnd($0, start: draft.start, end: draft.end, calendar: calendar) },
            onCommit: { draft.end = $0 },
            identifier: "calendarEditorEnd",
            help: "End time")
    }

    /// An all-day event's last day; the draft keeps the exclusive end.
    private var lastDay: Date {
        calendar.date(byAdding: .day, value: -1, to: draft.end) ?? draft.start
    }

    private var allDayBinding: Binding<Bool> {
        Binding(get: { draft.isAllDay }, set: { allDay in
            let mac = Calendar.current
            if allDay {
                // The day as shown (the event's zone), as a midnight on the Mac.
                var parts = calendar.dateComponents([.year, .month, .day], from: draft.start)
                parts.timeZone = mac.timeZone
                let day = mac.date(from: parts) ?? mac.startOfDay(for: draft.start)
                draft.start = day
                draft.end = mac.date(byAdding: .day, value: 1, to: day) ?? draft.end
            } else {
                // 9:00 of that day in the event's zone.
                var timed = mac
                timed.timeZone = zone
                var parts = mac.dateComponents([.year, .month, .day], from: draft.start)
                parts.hour = 9
                parts.timeZone = zone
                draft.start = timed.date(from: parts) ?? draft.start
                draft.end = draft.start.addingTimeInterval(CalendarPanelNewEvent.defaultLength)
            }
            draft.isAllDay = allDay
        })
    }

    // MARK: Time zone and repeat

    private var zone: TimeZone { TimeZone(identifier: draft.timeZone) ?? Calendar.current.timeZone }

    /// A series, or an event about to be one: its zone is chosen in Google
    /// Calendar's "Event time zone" dialog, one for start and end.
    private var seriesZone: Bool {
        if original?.recurringEventId != nil { return true }
        return (original == nil || draft.repeatEdited) && draft.repeatsAtAll
    }

    private var zoneLabel: some View {
        Text("(\(CalendarDayLayout.zoneLabel(zone, at: draft.start))) \(zone.identifier)")
            .font(.system(size: 12))
            .foregroundStyle(Color.accentColor)
    }

    /// "(GMT+01) Europe/Rome", a link to the zones: as Google Calendar,
    /// the times keep their clock (10:00 stays 10:00) in the zone chosen.
    /// A series' opens the "Event time zone" dialog (DEC-129).
    @ViewBuilder
    private var zoneLink: some View {
        if seriesZone {
            Button { zoneDialog = true } label: { zoneLabel }
                .buttonStyle(.plain)
                .fixedSize()
                .help("Time zone")
                .accessibilityLabel("Time zone: \(zone.identifier)")
                .accessibilityIdentifier("calendarEditorZone")
                .sheet(isPresented: $zoneDialog) {
                    CalendarZoneDialog(text: draft.timeZone, current: Calendar.current.timeZone.identifier) { id in
                        zoneDialog = false
                        if let id, id != draft.timeZone { draft = draft.movingZone(to: id) }
                    }
                }
        } else {
            zoneMenu
        }
    }

    private var zoneMenu: some View {
        Menu {
            let mac = Calendar.current.timeZone.identifier
            Button("Mac's time zone (\(mac))") { draft = draft.movingZone(to: mac) }
            Divider()
            ForEach(CalendarZoneChoices.all, id: \.0) { entry in
                Menu(entry.0) {
                    ForEach(entry.1, id: \.self) { id in
                        Button(id) { draft = draft.movingZone(to: id) }
                    }
                }
            }
        } label: {
            zoneLabel
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Time zone")
        .accessibilityLabel("Time zone: \(zone.identifier)")
        .accessibilityIdentifier("calendarEditorZone")
    }

    /// Google's "Does not repeat" menu: the presets named after the start,
    /// then "Custom…", which opens "Custom recurrence" (DEC-132); a rule
    /// made there is listed in words and selected. An existing event's
    /// first entry is what it does now, its series' rule in words
    /// (`CalendarRepeatMenu`); picking a rule changes the whole series
    /// (DEC-129).
    private var repeatMenu: some View {
        let series = original?.recurringEventId != nil
        let customTitle = CalendarRepeatMenu.customTitle(draft, calendar: calendar)
        return Picker("Repeat", selection: Binding<String>(get: { repeatTag }, set: { pickRepeat($0) })) {
            if original != nil {
                Text(CalendarRepeatMenu.currentTitle(series: series, recurrence: draft.recurrence,
                                                     start: draft.start, zone: calendar.timeZone))
                    .tag(Self.currentRepeat)
            }
            if let customTitle {
                Text(customTitle).tag(CalendarRepeatMenu.customRuleTag)
            }
            ForEach(repeatPresets, id: \.self) { option in
                Text(option.title(start: draft.start, calendar: calendar)).tag(option.rawValue)
            }
            Text(CalendarRepeatMenu.custom).tag(CalendarRepeatMenu.customTag)
        }
        .labelsHidden()
        // Rebuilt when "Custom…" is picked: the menu keeps showing the
        // rule it had until Done.
        .id(repeatMenuRevision)
        .modifier(RepeatWidth(panel: layout == .panel))
        .disabled(!permissions.editFields)
        .help(series ? "A new rule applies to all events of the series." : "Repeat")
        .accessibilityIdentifier("calendarEditorRepeat")
    }

    private var repeatPresets: [CalendarRepeat] {
        guard let original else { return CalendarRepeat.allCases }
        return CalendarRepeatMenu.presets(series: original.recurringEventId != nil, recurrence: draft.recurrence,
                                          start: draft.start, calendar: calendar)
    }

    private var repeatTag: String {
        if draft.custom != nil { return CalendarRepeatMenu.customRuleTag }
        if original != nil, !draft.repeatEdited { return Self.currentRepeat }
        return draft.repeats.rawValue
    }

    private func pickRepeat(_ tag: String) {
        switch tag {
        case CalendarRepeatMenu.customTag:
            // A series' rule is read when the editor opens: until then the
            // dialog would not know its end (DEC-132).
            if original?.recurringEventId != nil, draft.recurrence == nil {
                repeatMenuRevision += 1
                return
            }
            customOpened = CalendarCustomRecurrence.prefill(draft, existing: original != nil, zone: calendar.timeZone)
            repeatMenuRevision += 1
            customDialog = true
        case CalendarRepeatMenu.customRuleTag:
            break
        case Self.currentRepeat:
            draft.repeats = .never
            draft.custom = nil
            draft.repeatEdited = false
        default:
            guard let picked = CalendarRepeat(rawValue: tag) else { return }
            draft.repeats = picked
            draft.custom = nil
            if original != nil { draft.repeatEdited = true }
        }
    }

    /// "Custom recurrence", on the rule the menu had.
    @ViewBuilder
    private var customDialogView: some View {
        let opened = customOpened
            ?? CalendarCustomRecurrence.prefill(draft, existing: original != nil, zone: calendar.timeZone)
        CalendarRecurrenceDialog(value: opened.value, start: draft.start, zone: calendar.timeZone) { chosen in
            customDialog = false
            customOpened = nil
            guard let chosen else { return }
            draft = CalendarCustomRecurrence.applying(chosen, opened: opened, to: draft, existing: original != nil)
        }
    }

    /// The menu's tag for "as it is now"; the presets' are their raw values.
    private static let currentRepeat = "current"

    /// The panel's menu takes the row's width and cuts a long rule short;
    /// elsewhere it is as wide as its title.
    private struct RepeatWidth: ViewModifier {
        let panel: Bool
        @ViewBuilder
        func body(content: Content) -> some View {
            if panel {
                content.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                content.fixedSize()
            }
        }
    }

    // MARK: Guests, Meet, description

    private var guests: some View {
        TokenAddressField(
            label: "Guests",
            tokens: Binding(get: { draft.guests },
                            set: { draft.guests = CalendarGuestChips.guests(chips: $0) }),
            draft: $guestInput,
            invalid: CalendarGuestChips.invalid(draft.guests),
            placeholder: "Add guests",
            icon: "person.2",
            fieldIdentifier: "calendarEditorGuests",
            suggestionWidth: width.map { $0 - 70 } ?? Self.panelSuggestionWidth)
            .disabled(!permissions.editGuests)
            .help("Email addresses: Return, comma or Tab makes each a guest")
    }

    @ViewBuilder
    private var meet: some View {
        if let videoLink {
            let isMeet = videoLink.host?.lowercased() == "meet.google.com"
            VStack(alignment: .leading, spacing: 2) {
                Link(isMeet ? "Join with Google Meet" : "Join video call", destination: videoLink)
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityIdentifier("calendarEditorJoin")
                Text((videoLink.host ?? "") + videoLink.path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .help(videoLink.absoluteString)
        } else if hasVideo {
            Text("Google Meet link pending")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("calendarEditorMeetPending")
        } else if draft.addMeet {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Meet video conferencing added")
                        .font(.system(size: 13, weight: .medium))
                    // Google makes the link when the event is saved: the
                    // API has no link before that (Gmail shows it at once).
                    Text("The link appears once the event is saved.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("calendarEditorMeetAdded")
                Spacer(minLength: 4)
                Button { draft.addMeet = false } label: {
                    Label("Remove Google Meet", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove Google Meet")
                .accessibilityIdentifier("calendarEditorMeetRemove")
            }
        } else {
            Button("Add Google Meet video conferencing") { draft.addMeet = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!permissions.addMeet)
                .accessibilityIdentifier("calendarEditorMeet")
        }
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $draft.details)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: layout == .sheet ? 110 : 60)
                .overlay(alignment: .topLeading) {
                    if draft.details.isEmpty {
                        Text("Add description")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .allowsHitTesting(false)
                    }
                }
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                .disabled(!permissions.editFields || original?.detailsLossy == true)
                .accessibilityIdentifier("calendarEditorDescription")
            if let notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarEditorNotice")
            }
        }
    }

    // MARK: Calendar and colour

    private var calendarColour: String? {
        if let id = draft.colorId, let hex = palette.first(where: { $0.id == id })?.hex { return hex }
        return calendars.first { $0.accountId == draft.accountId && $0.calendarId == draft.calendarId }?.colorHex
    }

    private var calendarRow: some View {
        let accounts = calendars.reduce(into: [String]()) { if !$0.contains($1.accountId) { $0.append($1.accountId) } }
        // The panel is narrow: the colour under the calendar.
        let stack = layout == .panel ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return stack {
            HStack(spacing: 8) {
                Circle()
                    .fill(CalendarPanelView.color(calendarColour))
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Picker("Calendar", selection: Binding(
                    get: { "\(draft.accountId)\n\(draft.calendarId)" },
                    set: { key in
                        let parts = key.components(separatedBy: "\n")
                        guard parts.count == 2 else { return }
                        if parts[0] != draft.accountId { draft.colorId = nil }
                        draft.accountId = parts[0]
                        draft.calendarId = parts[1]
                    })) {
                    ForEach(accounts, id: \.self) { account in
                        Section(account) {
                            ForEach(calendars.filter { $0.accountId == account }, id: \.calendarId) { entry in
                                Text(entry.name).tag("\(entry.accountId)\n\(entry.calendarId)")
                            }
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(original != nil && !permissions.move)
                .help(original?.recurringEventId != nil ? CalendarEventBody.seriesMoveMessage : "Calendar")
                .accessibilityIdentifier("calendarEditorCalendar")
            }
            if !palette.isEmpty {
                Picker("Colour", selection: $draft.colorId) {
                    Text("Calendar colour").tag(String?.none)
                    ForEach(palette, id: \.id) { entry in
                        Label {
                            Text(Self.colourNames[entry.id] ?? entry.id)
                        } icon: {
                            Image(nsImage: Self.colourDot(entry.hex))
                        }
                        .tag(Optional(entry.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!permissions.changeColor)
                .help("Event colour")
                .accessibilityIdentifier("calendarEditorColour")
            }
        }
        .font(.system(size: 13))
    }

    // MARK: Notifications, Busy / Free, visibility (DEC-131)

    /// The draft's calendar's own notifications, for an event that uses
    /// them; nil when not known.
    private var calendarReminders: [CalendarReminder]? {
        CalendarReminders.defaults(fromCache: calendars.first {
            $0.accountId == draft.accountId && $0.calendarId == draft.calendarId
        }?.defaultReminders)
    }

    /// What the rows cannot show: notifications Google has that are not
    /// written back here as they came, or the calendar's own not known.
    /// Editing would replace a list the user never saw, so the rows stay
    /// shut with a line saying why.
    private var remindersHidden: String? {
        if original?.remindersLossy == true { return CalendarReminders.lossyMessage }
        if draft.reminders.useDefault, calendarReminders == nil { return "The calendar's default notifications" }
        return nil
    }

    private var reminderRows: [CalendarReminder] {
        draft.reminders.useDefault ? calendarReminders ?? [] : draft.reminders.overrides
    }

    private var remindersEditable: Bool { permissions.editFields && remindersHidden == nil }

    /// Any change to the rows makes the list the event's own, starting from
    /// what is shown (the calendar's, when the event used them).
    private func editReminders(_ change: (inout [CalendarReminder]) -> Void) {
        var rows = reminderRows
        change(&rows)
        draft.reminders = .edited(rows)
    }

    /// Google's rows: "30 minutes before" as a count and a unit, each with
    /// its x; "Add notification" below, up to five.
    private var notificationRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let remindersHidden {
                Text(remindersHidden)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarEditorNotificationsFixed")
            } else {
                editableReminderRows
            }
        }
        .font(.system(size: 13))
        .disabled(!remindersEditable)
    }

    @ViewBuilder
    private var editableReminderRows: some View {
            ForEach(Array(reminderRows.enumerated()), id: \.offset) { index, reminder in
                HStack(spacing: 6) {
                    TextField("", value: Binding(
                        get: { reminder.count },
                        set: { value in editReminders { rows in
                            if rows.indices.contains(index) { rows[index] = reminder.with(count: value, unit: reminder.unit) }
                        } }),
                              format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 44)
                        .accessibilityLabel("Notification \(index + 1) count")
                        .accessibilityIdentifier("calendarEditorNotificationCount.\(index)")
                    Picker("Unit", selection: Binding(
                        get: { reminder.unit },
                        set: { unit in editReminders { rows in
                            if rows.indices.contains(index) { rows[index] = reminder.with(count: reminder.count, unit: unit) }
                        } })) {
                        ForEach(CalendarReminderUnit.allCases, id: \.self) { unit in
                            Text(reminder.count == 1 ? unit.singular : unit.plural).tag(unit)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("calendarEditorNotificationUnit.\(index)")
                    Text(reminder.method == CalendarReminder.email ? "before, by email" : "before")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button {
                        // A row from the last render: the calendar's list may have
                        // changed since.
                        editReminders { rows in if rows.indices.contains(index) { rows.remove(at: index) } }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove notification")
                    .accessibilityLabel("Remove notification")
                    .accessibilityIdentifier("calendarEditorNotificationRemove.\(index)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("calendarEditorNotification.\(index)")
            }
            if reminderRows.count < CalendarReminder.maxCount {
                Button("Add notification") { editReminders { $0.append(.added) } }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("calendarEditorAddNotification")
            }
    }

    /// "Busy" and "Default visibility" with its "?", as Google's editor.
    private var settingsRow: some View {
        let stack = layout == .panel ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return stack {
            Picker("Busy or free", selection: $draft.busy) {
                Text("Busy").tag(true)
                Text("Free").tag(false)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("calendarEditorBusy")
            HStack(spacing: 4) {
                Picker("Visibility", selection: $draft.visibility) {
                    ForEach(CalendarVisibility.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("calendarEditorVisibility")
                VisibilityHelp(shown: visibilityHelpBinding)
            }
        }
        .font(.system(size: 13))
        .disabled(!permissions.editFields)
    }

    // MARK: Notes and buttons

    @ViewBuilder
    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let original, original.titleLossy || original.locationLossy || original.detailsLossy {
                Text("Text with formatting or over DreaMail's length limit can only be changed in Google Calendar.")
                    .foregroundStyle(.secondary)
            }
            if let note = permissions.note {
                Text(note).foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendarEditorNote")
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
                    .accessibilityIdentifier("calendarEditorProblem")
            }
        }
        .font(.system(size: 11))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Self.iconColumn + 6)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { requestCancel("Cancel button") }
                // Not Esc while the "?" popover is up: AppKit offers a key
                // equivalent the popover does not take to the main window
                // too, and Esc would press Cancel behind the popover.
                .keyboardShortcut(visibilityHelp ? nil : .cancelAction)
                .accessibilityIdentifier("calendarEditorCancel")
            Button("Save") { onSave(committed) }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .keyboardShortcut(visibilityHelp ? nil : .defaultAction)
                .disabled(busy || problem != nil || !permissions.canEdit && original != nil)
                .accessibilityIdentifier("calendarEditorSave")
        }
        .padding(.top, 12)
    }
}

extension CalendarEventEditor {
    /// A palette dot as a coloured image that is not a template. In a macOS
    /// `Picker` menu a symbol with `foregroundStyle` is drawn as a template
    /// and every dot took the accent colour; an `NSImage` with
    /// `isTemplate = false` keeps its own colour.
    static func colourDot(_ hex: String?, diameter: CGFloat = 10) -> NSImage {
        let rgb = LabelRGB(hexString: hex) ?? LabelRGB(hex: 0x039BE5)
        let colour = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        let image = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            colour.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Google Calendar's "Event time zone" dialog for a series (DEC-129): one
/// zone for start and end, typed with suggestions, "Use current time zone"
/// (the Mac's), OK and Cancel. The editor then keeps the clock time in the
/// zone chosen, as its time zone link does.
struct CalendarZoneDialog: View {
    @State var text: String
    /// The Mac's zone.
    let current: String
    /// The zone chosen, or nil for Cancel.
    let onDone: (String?) -> Void

    private var valid: Bool { CalendarZoneChoices.isZone(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Event time zone")
                .font(.headline)
            Text("A repeated event has to start and end in the same time zone")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("calendarZoneDialogNote")
            TextField("Time zone", text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("calendarZoneDialogField")
                .onSubmit { if valid { onDone(text) } }
            let suggestions = valid ? [] : CalendarZoneChoices.matching(text, limit: 6)
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(suggestions, id: \.self) { id in
                        Button(id) { text = id }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("calendarZoneDialogSuggestion.\(id)")
                    }
                }
                .font(.system(size: 12))
            }
            HStack {
                Button("Use current time zone") { text = current }
                    .buttonStyle(.borderless)
                    .help(current)
                    .accessibilityIdentifier("calendarZoneDialogCurrent")
                Spacer()
                Button("Cancel", role: .cancel) { onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("calendarZoneDialogCancel")
                Button("OK") { onDone(text) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
                    .accessibilityIdentifier("calendarZoneDialogOK")
            }
        }
        .padding(20)
        .frame(width: 380)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarZoneDialog")
    }
}

/// The "?" next to the visibility menu: Google's help in a popover.
private struct VisibilityHelp: View {
    @Binding var shown: Bool

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .help("About visibility")
        .accessibilityLabel("About visibility")
        .accessibilityIdentifier("calendarEditorVisibilityHelp")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(CalendarVisibility.help)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
                .accessibilityIdentifier("calendarEditorVisibilityHelpText")
        }
    }
}
