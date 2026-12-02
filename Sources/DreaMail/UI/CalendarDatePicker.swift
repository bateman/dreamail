import SwiftUI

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
    @FocusState private var gridFocused: Bool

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
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(phases: .down) { handle($0) }
        }
        .padding(12)
        .frame(width: Self.cell * 7 + 24)
        .onAppear { gridFocused = true }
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
        let isCursor = gridFocused && calendar.isDate(cell.start, inSameDayAs: cursor)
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

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape: onClose()
        case .leftArrow: moveCursor(by: -1)
        case .rightArrow: moveCursor(by: 1)
        case .upArrow: moveCursor(by: -7)
        case .downArrow: moveCursor(by: 7)
        case .return, .space: onPick(cursor)
        default: return .ignored
        }
        return .handled
    }

    /// The month on view follows the cursor out of it.
    private func moveCursor(by days: Int) {
        guard let next = calendar.date(byAdding: .day, value: days, to: cursor) else { return }
        cursor = calendar.startOfDay(for: next)
        if !calendar.isDate(cursor, equalTo: month, toGranularity: .month) { month = cursor }
    }
}
