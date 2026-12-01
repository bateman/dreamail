import SwiftUI
import AppKit

/// The Calendar side panel's content: a day view as Gmail's panel (§3.2 of
/// `docs/calendar-side-panel-analysis.md`): Today, previous and next day,
/// the date, the all-day band, hour rows with the red current-time line,
/// and the zone label in the hour gutter. It opens on today, scrolled to
/// now. Behind `DREAMAIL_CALENDAR`; where it sits and how wide it is is
/// `ContentView`'s business (`CalendarPanelLayout`).
///
/// Event titles stay on screen: nothing here logs (DEC-113).
struct CalendarPanelView: View {
    /// The fictional demo calendars (`DREAMAIL_DEMO=1`); otherwise no
    /// events yet (no network in this version).
    let demo: Bool
    /// Beside the column's content, or over it: its accessibility value, for
    /// the UI tests and VoiceOver.
    let pushed: Bool
    let onClose: () -> Void

    @State private var dayStart = Calendar.current.startOfDay(for: Date())
    @State private var events: [CalendarDayEvent] = []
    @State private var allDayExpanded = false

    private static let gutterWidth: CGFloat = 52

    private var calendar: Calendar { Calendar.current }
    private var day: DateInterval { CalendarDayLayout.day(containing: dayStart, calendar: calendar) }

    var body: some View {
        VStack(spacing: 0) {
            header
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
        .task(id: dayStart) {
            let shown = day
            let loaded = await CalendarPanelSource.events(on: shown, demo: demo)
            // A later day may have been chosen meanwhile.
            guard shown == day else { return }
            events = loaded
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

    private func move(by days: Int) {
        if let next = calendar.date(byAdding: .day, value: days, to: dayStart) {
            dayStart = calendar.startOfDay(for: next)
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

    private func eventChip(_ event: CalendarDayEvent, compact: Bool) -> some View {
        let rgb = LabelRGB(hexString: event.colorHex) ?? LabelRGB(hex: 0x039BE5)
        let color = Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
        // Google draws white or dark text, whichever reads on the colour.
        let text: Color = rgb.contrast(with: .white) >= rgb.contrast(with: .black) ? .white : .black
        let times = event.isAllDay ? nil : Self.timeRange(event)
        return VStack(alignment: .leading, spacing: 1) {
            Text(event.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(compact ? 1 : 2)
            if !compact, let times {
                Text(times).font(.system(size: 10)).lineLimit(1)
            }
        }
        .foregroundStyle(text)
        .padding(.horizontal, 5)
        .padding(.vertical, compact ? 1 : 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .clipped()
        .help([event.title, times, event.calendarName].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([event.title, times ?? "All day", "calendar \(event.calendarName)"]
            .joined(separator: ", "))
        .accessibilityIdentifier("calendarEvent")
    }

    private static func timeRange(_ event: CalendarDayEvent) -> String {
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
