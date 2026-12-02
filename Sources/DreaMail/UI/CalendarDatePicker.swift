import SwiftUI
import AppKit

/// The panel header's date picker, as Gmail's side panel: a month grid in a
/// popover. The title with `<` `>` changes month; weekday initials start on
/// the user's first weekday; days of the adjacent months are grey; the day
/// on screen is filled and today is ringed. A click on a day (or Return on
/// the keyboard's day) picks it. Arrow keys move the keyboard's day by a day
/// or a week, across months; Escape closes. Every day is a button with its
/// full date as label, so VoiceOver reads and picks it too.
struct CalendarDatePicker: View {
    /// The day the panel shows.
    let selected: Date
    let calendar: Calendar
    let onPick: (Date) -> Void
    let onClose: () -> Void

    @State private var month: Date
    /// The day the arrow keys moved to; picked by Return or Space.
    @State private var cursor: Date
    /// True once a key moved the cursor: only then is its ring drawn.
    @State private var keyboardUsed = false
    /// UI tests only: what the key path saw, read through `calendarPickerProbe`.
    @State private var trail: [String] = []

    init(selected: Date, calendar: Calendar, onPick: @escaping (Date) -> Void,
         onClose: @escaping () -> Void) {
        self.selected = selected
        self.calendar = calendar
        self.onPick = onPick
        self.onClose = onClose
        _month = State(initialValue: selected)
        _cursor = State(initialValue: selected)
    }

    private static let cell: CGFloat = 28

    var body: some View {
        let weeks = CalendarMonthGrid.weeks(containing: month, calendar: calendar)
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(CalendarMonthGrid.title(of: month, calendar: calendar))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("calendarPickerMonth")
                Spacer(minLength: 4)
                monthButton(-1, "Previous month", "chevron.left", "calendarPickerPreviousMonth")
                monthButton(1, "Next month", "chevron.right", "calendarPickerNextMonth")
            }
            HStack(spacing: 0) {
                ForEach(Array(CalendarMonthGrid.weekdayInitials(calendar: calendar).enumerated()),
                        id: \.offset) { _, initial in
                    Text(initial)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.cell)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: 2) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(week, id: \.start) { dayCell($0) }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Choose a day")
            .accessibilityIdentifier("calendarPickerGrid")
            // AppKit's own first responder, not SwiftUI focus: the popover
            // is a window of its own, and SwiftUI's focus did not reach the
            // grid when it opened (CI: the arrows did nothing).
            .background(PickerKeys(onKey: { handle($0) }, onTrace: { step in
                guard UITestCalendarProbe.isOn else { return }
                trail = Array((trail + [step]).suffix(10))
            }))
        }
        .padding(12)
        .frame(width: Self.cell * 7 + 24)
        .overlay(alignment: .bottomLeading) {
            if UITestCalendarProbe.isOn {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(trail.joined(separator: " | "))
                    .accessibilityIdentifier("calendarPickerProbe")
            }
        }
    }

    private func monthButton(_ step: Int, _ label: String, _ symbol: String,
                             _ id: String) -> some View {
        Button {
            month = CalendarMonthGrid.month(step, from: month, calendar: calendar)
        } label: {
            Label(LocalizedStringKey(label), systemImage: symbol)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(LocalizedStringKey(label))
        .accessibilityIdentifier(id)
    }

    private func dayCell(_ cell: CalendarMonthGrid.Cell) -> some View {
        let isSelected = calendar.isDate(cell.start, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(cell.start)
        let isCursor = keyboardUsed && calendar.isDate(cell.start, inSameDayAs: cursor)
        var label = CalendarMonthGrid.fullDate(cell.start, calendar: calendar)
        if isToday { label += ", " + String(localized: "today") }
        return Button { onPick(cell.start) } label: {
            Text("\(calendar.component(.day, from: cell.start))")
                .font(.system(size: 12, weight: isToday || isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white
                                 : isToday ? Color.accentColor
                                 : cell.inMonth ? Color.primary : Color.secondary.opacity(0.6))
                .frame(width: Self.cell, height: Self.cell)
                .background {
                    if isSelected {
                        Circle().fill(Color.accentColor)
                    } else if isToday {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 1)
                    }
                }
                .overlay {
                    if isCursor { Circle().strokeBorder(Color.primary.opacity(0.6), lineWidth: 1.5) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendarPickerDay.\(CalendarMonthGrid.key(cell.start, calendar: calendar))")
    }

    private func handle(_ key: PickerKeys.Key) {
        keyboardUsed = true
        switch key {
        case .escape: onClose()
        case .left: moveCursor(by: -1)
        case .right: moveCursor(by: 1)
        case .up: moveCursor(by: -7)
        case .down: moveCursor(by: 7)
        case .pick: onPick(cursor)
        }
    }

    /// The month on view follows the cursor out of it.
    private func moveCursor(by days: Int) {
        guard let next = calendar.date(byAdding: .day, value: days, to: cursor) else { return }
        cursor = calendar.startOfDay(for: next)
        if !calendar.isDate(cursor, equalTo: month, toGranularity: .month) { month = cursor }
    }
}

/// Takes the popover's keys. It makes the popover's window key and itself the
/// first responder when it appears, so the mailbox's key monitor (which acts
/// only on the main window) leaves the arrows to the picker.
private struct PickerKeys: NSViewRepresentable {
    enum Key { case left, right, up, down, pick, escape }
    let onKey: (Key) -> Void
    let onTrace: (String) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onKey = onKey
        view.onTrace = onTrace
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onKey = onKey
        view.onTrace = onTrace
    }

    final class CatcherView: NSView {
        var onKey: ((Key) -> Void)?
        var onTrace: ((String) -> Void)?
        private var monitor: Any?

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            onTrace?("in window \(type(of: window!))")
            // After the popover has finished appearing.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeKey()
                let taken = window.makeFirstResponder(self)
                self.onTrace?("key=\(window.isKeyWindow) responder=\(taken) first=\(type(of: window.firstResponder as Any))")
            }
            // UI tests: every key the app gets, and where (the mailbox's
            // monitor runs first and may take it before this one).
            if monitor == nil, UITestCalendarProbe.isOn {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let mine = event.window === self?.window
                    self?.onTrace?("monitor code=\(event.keyCode) popoverWindow=\(mine) "
                        + "keyIsPopover=\(self?.window?.isKeyWindow ?? false) "
                        + "first=\(type(of: event.window?.firstResponder as Any))")
                    return event
                }
            }
        }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return super.keyDown(with: event)
            }
            onTrace?("keyDown code=\(event.keyCode)")
            switch event.keyCode {
            case 123: onKey?(.left)
            case 124: onKey?(.right)
            case 125: onKey?(.down)
            case 126: onKey?(.up)
            case 36, 76, 49: onKey?(.pick)
            case 53: onKey?(.escape)
            default: super.keyDown(with: event)
            }
        }
    }
}
