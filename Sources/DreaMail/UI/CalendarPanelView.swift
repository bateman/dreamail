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

    @State private var dayStart = Calendar.current.startOfDay(for: Date())
    @State private var calendars: [CalendarPanelCalendarRecord] = []
    @State private var events: [CalendarDayEvent] = []
    @State private var unavailableOffline = false
    @State private var allDayExpanded = false
    @State private var selected: String?
    /// A day outside the cached window, read online: kept for that day and
    /// view, so the panel's other updates do not ask Google again.
    @State private var remoteDay: (key: RemoteKey, records: [CalendarPanelEventRecord])?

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

    private struct PollKey: Hashable {
        var accounts: [String]
        var offline: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            statusRow
            Divider()
            allDayBand
            Divider()
            grid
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
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            if !offline, NSApp.isActive { Task { await refresh(scopeAccounts) } }
        }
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
            Text(CalendarDayLayout.dateLabel(day, calendar: calendar))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("calendarPanelDate")
            Spacer(minLength: 4)
            Button(action: onClose) {
                Label("Hide Calendar", systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("calendarPanelClose")
            .help("Hide Calendar (⌥⌘K)")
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
        let all = CalendarDayLayout.allDayEvents(events, on: day)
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
                        ForEach(CalendarDayLayout.layout(events, on: shownDay), id: \.event.id) { placed in
                            eventChip(placed.event, compact: placed.isShort)
                                .frame(width: max(placed.width * width - 2, 0),
                                       height: max(placed.height - 2, 0))
                                .offset(x: Self.gutterWidth + placed.x * width, y: placed.top + 1)
                        }
                        currentTimeLine(day: shownDay, width: width)
                    }
                }
                .frame(height: height)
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

    private func scroll(_ reader: ScrollViewProxy, day: DateInterval) {
        let row = CalendarDayLayout.initialScrollRow(day: day, now: Date(), calendar: calendar)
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
    private func eventChip(_ event: CalendarDayEvent, compact: Bool) -> some View {
        let rgb = LabelRGB(hexString: event.colorHex) ?? LabelRGB(hex: 0x039BE5)
        let color = Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
        // Google's text colour, else white or dark, whichever reads.
        let solidText: Color = event.textHex.map { Self.color($0) }
            ?? (rgb.contrast(with: .white) >= rgb.contrast(with: .black) ? .white : .black)
        let response = event.record?.organizerIsSelf == true ? nil : event.record?.selfResponse
        let style = ChipStyle(response: response)
        let times = event.isAllDay ? nil : Self.timeRange(event)
        let isPast = event.end < Date()
        return Button {
            selected = event.id
        } label: {
            VStack(alignment: .leading, spacing: 1) {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(style.fill(color), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay {
                if style == .outlined || style == .tentative {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(color, style: StrokeStyle(lineWidth: 1.5,
                                                                dash: style == .tentative ? [4, 2] : []))
                }
            }
            .opacity(isPast ? 0.6 : 1)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(get: { selected == event.id },
                                      set: { if !$0, selected == event.id { selected = nil } }),
                 arrowEdge: .leading) {
            CalendarEventPopover(event: event)
        }
        .help([event.title, times, event.calendarName].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([event.title, times ?? "All day", "calendar \(event.calendarName)"]
            + [CalendarEventPopover.responseLabel(response)].compactMap { $0 })
            .joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("calendarEvent")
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
        Button {
            shown.toggle()
        } label: {
            Label(shown ? "Hide Calendar" : "Show Calendar", systemImage: "calendar")
                .labelStyle(.iconOnly)
                .font(.system(size: 15))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(shown ? "Hide Calendar" : "Show Calendar")
        .accessibilityIdentifier("calendarPanelButton")
        .help(shown ? "Hide Calendar (⌥⌘K)" : "Show Calendar (⌥⌘K)")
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
