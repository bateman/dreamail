import SwiftUI

/// Gmail's "Meeting with <name>" window (compose "⋮" → Help me schedule,
/// DEC-188): duration, a guest time zone, the sender's week with the
/// events of the shown calendars (the side panel's cache), proposed times
/// added by clicking free time, the Guests and Times tabs, and
/// "Propose N times".
struct HelpMeScheduleView: View {
    let integration: CalendarIntegration
    let accountId: String
    let offline: Bool
    let onPropose: (MeetingProposal) -> Void
    let onCancel: () -> Void

    @State private var draft: MeetingProposal
    @State private var weekStart: Date
    @State private var events: [CalendarDayEvent] = []
    @State private var tab = Tab.guests
    @State private var guestField = ""
    @State private var guestZone: TimeZone?
    @State private var zoneSearch = ""
    @State private var zonePickerShown = false
    @State private var datePickerShown = false
    /// Suggested once, when the window opens with no times.
    @State private var suggested = false

    enum Tab { case guests, times }

    private static let gutter: CGFloat = 52
    private static let hourHeight = CalendarDayLayout.hourHeight
    private static let slotGreen = Color(red: 0.11, green: 0.55, blue: 0.24)

    init(integration: CalendarIntegration, accountId: String, offline: Bool, proposal: MeetingProposal,
         onPropose: @escaping (MeetingProposal) -> Void, onCancel: @escaping () -> Void) {
        self.integration = integration
        self.accountId = accountId
        self.offline = offline
        self.onPropose = onPropose
        self.onCancel = onCancel
        _draft = State(initialValue: proposal)
        // The locale's first weekday, as the `calendar` property.
        var calendar = Calendar.current
        calendar.timeZone = proposal.zone
        let first = proposal.starts.first ?? Date()
        _weekStart = State(initialValue: calendar.dateInterval(of: .weekOfYear, for: first)?.start
                           ?? calendar.startOfDay(for: first))
    }

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = draft.zone
        return calendar
    }

    private var days: [DateInterval] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
            .map { CalendarDayLayout.day(containing: $0, calendar: calendar) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(draft.title)
                    .font(.system(size: 22))
                    .lineLimit(1)
                Spacer()
                Button(action: onCancel) { Label("Close", systemImage: "xmark") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("helpMeSchedule.close")
            }
            HStack(spacing: 8) {
                durationMenu
                zoneButton
            }
            HStack(alignment: .top, spacing: 16) {
                week
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.black.opacity(0.08)))
                sidebar
                    .frame(width: 260)
            }
            HStack {
                Spacer()
                Button(draft.starts.count == 1 ? "Propose 1 time" : "Propose \(draft.starts.count) times") {
                    onPropose(draft)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.starts.isEmpty)
                .accessibilityIdentifier("helpMeSchedule.propose")
            }
        }
        .padding(24)
        .frame(minWidth: 820, idealWidth: 1000, minHeight: 580, idealHeight: 700)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("helpMeSchedule")
        .task {
            // The cache first; the refresh may take long on a bad network.
            await load(suggest: offline)
            guard !offline else { return }
            await integration.meetingRefresh(accountId: accountId, calendar: calendar)
            await load()
        }
        .onChange(of: weekStart) { Task { await load() } }
        // Suggested times are suggested again for the new length; picked
        // ones keep their starts.
        .onChange(of: draft.minutes) {
            guard !draft.custom else { return }
            let minutes = draft.minutes
            Task {
                let starts = await integration.meetingSuggestions(accountId: accountId, minutes: minutes,
                                                                  calendar: calendar)
                // A time picked meanwhile, or another length, wins.
                guard !draft.custom, draft.minutes == minutes else { return }
                draft.starts = starts
            }
        }
    }

    // MARK: Data

    /// `suggest`: Gmail's times may be picked (once the cache is fresh).
    private func load(suggest: Bool = true) async {
        let shown = weekStart
        let week = DateInterval(start: shown, end: days.last?.end ?? shown)
        let records = await integration.meetingEvents(accountId: accountId, in: week)
        if suggest, !suggested, draft.starts.isEmpty {
            suggested = true
            draft.starts = await integration.meetingSuggestions(accountId: accountId, minutes: draft.minutes,
                                                                 calendar: calendar)
            // Late in the week the first suggestion is in the next one.
            if let first = draft.starts.first, !week.contains(first),
               let next = calendar.dateInterval(of: .weekOfYear, for: first)?.start {
                weekStart = next
                return
            }
        }
        guard shown == weekStart else { return }
        events = records.map { CalendarDayEvent($0, calendarName: $0.calendarId) }
    }

    // MARK: Top row

    private var durationMenu: some View {
        Menu {
            ForEach(MeetingProposal.durations, id: \.self) { minutes in
                Button("\(minutes) min") { draft.minutes = minutes }
            }
        } label: {
            Label("\(draft.minutes) min", systemImage: "clock")
        }
        .fixedSize()
        .accessibilityIdentifier("helpMeSchedule.duration")
    }

    private var zoneButton: some View {
        HStack(spacing: 4) {
            Button { zonePickerShown = true } label: {
                Label(guestZone.map { zoneName($0) } ?? "Add guest time zone", systemImage: "globe")
            }
            .accessibilityIdentifier("helpMeSchedule.guestZone")
            .popover(isPresented: $zonePickerShown, arrowEdge: .bottom) { zonePicker }
            if guestZone != nil {
                Button { guestZone = nil } label: { Label("Remove guest time zone", systemImage: "xmark") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }

    private func zoneName(_ zone: TimeZone) -> String {
        zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
    }

    private var zonePicker: some View {
        let query = zoneSearch.trimmingCharacters(in: .whitespaces)
        let zones = TimeZone.knownTimeZoneIdentifiers.filter {
            query.isEmpty || $0.localizedCaseInsensitiveContains(query.replacingOccurrences(of: " ", with: "_"))
                || (TimeZone(identifier: $0).map { zoneName($0).localizedCaseInsensitiveContains(query) } ?? false)
        }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search time zones", text: $zoneSearch)
                .textFieldStyle(.roundedBorder)
            List(zones.prefix(200), id: \.self) { id in
                Button {
                    guestZone = TimeZone(identifier: id)
                    zonePickerShown = false
                } label: {
                    Text(id.replacingOccurrences(of: "_", with: " "))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 260)
        }
        .padding(10)
        .frame(width: 300)
    }

    // MARK: Week

    private var week: some View {
        VStack(spacing: 0) {
            weekHeader
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            dayHeaders
            allDayRow
            Divider()
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        if let guestZone { hourGutter(zone: guestZone) }
                        hourGutter(zone: draft.zone)
                        ForEach(days, id: \.start) { day in dayColumn(day) }
                    }
                    .frame(height: Self.hourHeight * 24)
                }
                .onAppear { reader.scrollTo(8, anchor: .top) }
            }
        }
    }

    private var weekHeader: some View {
        HStack(spacing: 8) {
            Button("Today") { weekStart = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? weekStart }
            Button { move(-7) } label: { Label("Previous week", systemImage: "chevron.left") }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .accessibilityIdentifier("helpMeSchedule.previous")
            Button { move(7) } label: { Label("Next week", systemImage: "chevron.right") }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .accessibilityIdentifier("helpMeSchedule.next")
            Button { datePickerShown = true } label: {
                HStack(spacing: 4) {
                    Text(monthTitle).font(.system(size: 16, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $datePickerShown, arrowEdge: .bottom) {
                CalendarDatePicker(selected: weekStart, calendar: calendar) { picked in
                    weekStart = calendar.dateInterval(of: .weekOfYear, for: picked)?.start ?? weekStart
                    datePickerShown = false
                }
            }
            Spacer()
        }
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.timeZone = draft.zone
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: weekStart)
    }

    private func move(_ daysBy: Int) {
        if let next = calendar.date(byAdding: .day, value: daysBy, to: weekStart) { weekStart = next }
    }

    private var gutterWidth: CGFloat { Self.gutter * (guestZone == nil ? 1 : 2) }

    private var dayHeaders: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutterWidth, height: 1)
            ForEach(days, id: \.start) { day in
                let isToday = day.contains(Date())
                HStack(spacing: 4) {
                    Text(weekday(day.start)).font(.system(size: 11, weight: .medium))
                    Text(calendar.component(.day, from: day.start), format: .number)
                        .font(.system(size: 13, weight: isToday ? .semibold : .regular))
                        .foregroundStyle(isToday ? Color.white : Color.primary)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(isToday ? Color.accentColor : .clear, in: Circle())
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.bottom, 4)
    }

    private func weekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = draft.zone
        formatter.setLocalizedDateFormatFromTemplate("EEE")
        return formatter.string(from: date).uppercased()
    }

    private var allDayRow: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                if let guestZone { zoneLabel(guestZone) }
                zoneLabel(draft.zone)
            }
            .frame(width: gutterWidth, alignment: .trailing)
            ForEach(days, id: \.start) { day in
                let allDay = CalendarDayLayout.allDayEvents(events, on: day)
                VStack(spacing: 2) {
                    ForEach(allDay.prefix(2)) { event in
                        Text(event.title)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CalendarPanelView.color(event.colorHex).opacity(0.35),
                                        in: RoundedRectangle(cornerRadius: 4))
                    }
                    if allDay.count > 2 {
                        Text("+\(allDay.count - 2) more").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .padding(2)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .top)
            }
        }
    }

    private func zoneLabel(_ zone: TimeZone) -> some View {
        Text(zone.abbreviation(for: weekStart) ?? CalendarDayLayout.zoneLabel(zone, at: weekStart))
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .frame(width: Self.gutter - 6, alignment: .trailing)
            .padding(.trailing, 6)
    }

    private func hourGutter(zone: TimeZone) -> some View {
        var other = Calendar.current
        other.timeZone = zone
        let first = days.first ?? DateInterval(start: weekStart, duration: 86_400)
        return VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                let instant = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: first.start) ?? first.start
                Text(hour == 0 ? "" : CalendarDayLayout.hourLabel(instant, calendar: other))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.gutter - 6, height: Self.hourHeight, alignment: .topTrailing)
                    .padding(.trailing, 6)
                    .offset(y: -6)
                    .id(zone == draft.zone ? hour : 100 + hour)
            }
        }
    }

    /// Clock-time position, so the hours line up across a DST change.
    private func y(_ instant: Date, in day: DateInterval) -> CGFloat {
        guard instant > day.start else { return 0 }
        guard instant < day.end else { return Self.hourHeight * 24 }
        let parts = calendar.dateComponents([.hour, .minute], from: instant)
        return CGFloat((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / 60 * Self.hourHeight
    }

    private func dayColumn(_ day: DateInterval) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { hour in
                    Rectangle().fill(Color.black.opacity(0.07))
                        .frame(height: 1)
                        .offset(y: CGFloat(hour) * Self.hourHeight)
                }
                Rectangle().fill(Color.black.opacity(0.07)).frame(width: 1)
                // Click (or drag) on the grid: a time of the chosen length
                // from the quarter hour under the pointer.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                        add(at: min(value.startLocation.y, value.location.y), in: day)
                    })
                ForEach(CalendarDayLayout.layout(events, on: day), id: \.event.id) { placed in
                    let top = y(placed.event.start, in: day)
                    let height = max(y(placed.event.end, in: day) - top, 18)
                    Text(placed.event.title)
                        .font(.system(size: 11))
                        .lineLimit(height > 30 ? 2 : 1)
                        .padding(4)
                        .frame(width: max(geo.size.width * placed.width - 3, 0), height: height, alignment: .topLeading)
                        .background(CalendarPanelView.color(placed.event.colorHex).opacity(0.35),
                                    in: RoundedRectangle(cornerRadius: 4))
                        .offset(x: geo.size.width * placed.x, y: top)
                        .allowsHitTesting(false)
                }
                ForEach(draft.starts.filter { day.start <= $0 && $0 < day.end }, id: \.self) { start in
                    proposedBlock(start, day: day, width: geo.size.width)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func proposedBlock(_ start: Date, day: DateInterval, width: CGFloat) -> some View {
        let top = y(start, in: day)
        let height = max(y(draft.end(of: start), in: day) - top, 18)
        let label = timeLabel(start)
        return ZStack(alignment: .topTrailing) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { remove(start) } label: { Label("Remove \(label)", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.system(size: 9))
                .padding(2)
        }
        .frame(width: max(width - 6, 0), height: height)
        .background(Self.slotGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(Self.slotGreen, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
        .offset(x: 3, y: top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("helpMeSchedule.slot")
    }

    private func timeLabel(_ start: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = draft.zone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return "\(formatter.string(from: start)) – \(formatter.string(from: draft.end(of: start)))"
    }

    private func add(at offset: CGFloat, in day: DateInterval) {
        let minutes = max(0, min(Int(offset / Self.hourHeight * 60) / 15 * 15, 24 * 60 - 15))
        guard let start = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day.start),
              start > Date(), !draft.starts.contains(start),
              draft.starts.count < MeetingProposal.maxSlots else { return }
        draft.starts = MeetingProposal.normalized(draft.starts + [start])
        draft.custom = true
    }

    private func remove(_ start: Date) {
        draft.starts.removeAll { $0 == start }
        draft.custom = true
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                tabButton("Guests", systemImage: "person.2", tab: .guests)
                tabButton("Times", systemImage: "clock", tab: .times)
            }
            switch tab {
            case .guests: guestsTab
            case .times: timesTab
            }
            Spacer(minLength: 0)
        }
    }

    private func tabButton(_ title: String, systemImage: String, tab value: Tab) -> some View {
        Button { tab = value } label: {
            VStack(spacing: 6) {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tab == value ? Color.accentColor : Color.primary)
                Rectangle().fill(tab == value ? Color.accentColor : Color.black.opacity(0.08))
                    .frame(height: tab == value ? 3 : 1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("helpMeSchedule.tab.\(title)")
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    private var guestsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Add guests", text: $guestField)
                .textFieldStyle(.roundedBorder)
                .onSubmit(addGuest)
                .accessibilityIdentifier("helpMeSchedule.addGuest")
            person(draft.organizerName.isEmpty ? draft.organizerEmail : draft.organizerName,
                   detail: "Organizer", remove: nil)
            ForEach(draft.guests, id: \.self) { guest in
                person(guest, detail: nil) { draft.guests.removeAll { $0 == guest } }
            }
        }
    }

    private func addGuest() {
        let address = guestField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MeetingProposal.isAddress(address), address.caseInsensitiveCompare(draft.organizerEmail) != .orderedSame,
              !draft.guests.contains(where: { $0.caseInsensitiveCompare(address) == .orderedSame }),
              draft.guests.count < MeetingProposal.maxSlots else { return }
        draft.guests.append(address)
        guestField = ""
    }

    private func person(_ name: String, detail: String?, remove: (() -> Void)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13)).lineLimit(1)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer()
            if let remove {
                Button(action: remove) { Label("Remove \(name)", systemImage: "xmark") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }

    private var timesTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if draft.starts.isEmpty {
                    Text("Click a free time in the calendar to propose it.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                ForEach(draft.starts, id: \.self) { start in
                    let label = draft.listLabel(for: start)
                    HStack(spacing: 8) {
                        Rectangle().fill(Self.slotGreen).frame(width: 3)
                        Text(label).font(.system(size: 13))
                        Spacer()
                        Button { remove(start) } label: { Label("Remove \(label)", systemImage: "xmark") }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    .frame(height: 28)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("helpMeSchedule.time")
                }
            }
        }
    }
}
