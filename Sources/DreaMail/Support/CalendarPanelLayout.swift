import CoreGraphics
import Foundation

/// Pure geometry of the Calendar side panel (DEC-111,
/// `docs/calendar-side-panel-analysis.md` §8.2).
///
/// The panel sits inside the window's last column, below its toolbar, so the
/// toggle button never moves. Opening never changes the layout mode and never
/// the sidebar: with three panes its width comes from the list and the
/// reading pane in proportion, by moving the list | pane divider only, and
/// goes back to them on close. When they cannot give it above their
/// minimums the panel opens at the widest that fits, 340 pt at least, else
/// it overlays the column's trailing side and nothing is resized.
enum CalendarPanelLayout {
    /// The event editor opens in the panel (DEC-129): 340 pt holds its
    /// rows without cutting a field (icon column, the date on its own
    /// line, the time chips, Cancel and Save). Wider by dragging.
    /// UI tests only (`DREAMAIL_UI_TEST=1`) may lower it with
    /// `DREAMAIL_CALENDAR_PANEL_MIN_WIDTH`: the three-pane layout tests need
    /// the panel pushed on the 1,024 pt CI screen, where list and
    /// conversation have about 720 pt between them.
    static let minWidth: CGFloat = resolvedMinWidth(environment: ProcessInfo.processInfo.environment)

    static func resolvedMinWidth(environment: [String: String]) -> CGFloat {
        if environment["DREAMAIL_UI_TEST"] == "1",
           let raw = environment["DREAMAIL_CALENDAR_PANEL_MIN_WIDTH"],
           let value = Double(raw), value.isFinite, value > 0, value <= 340 {
            return CGFloat(value)
        }
        return 340
    }
    static let maxWidth: CGFloat = 480
    static let defaultWidth: CGFloat = 340
    /// The list column's minimum (`ContentView.mailboxLayout`).
    static let listMinWidth: CGFloat = 420
    /// The narrowest conversation the panel leaves beside it. UI tests only
    /// (`DREAMAIL_UI_TEST=1`) may lower it with
    /// `DREAMAIL_CALENDAR_PANE_MIN_WIDTH`: on the 1,024 pt CI screen the list
    /// and the pane cannot give 340 pt above 420 + 360, and the panel would
    /// always overlay.
    static let paneMinWidth: CGFloat = resolvedPaneMinWidth(
        environment: ProcessInfo.processInfo.environment)

    static func resolvedPaneMinWidth(environment: [String: String]) -> CGFloat {
        if environment["DREAMAIL_UI_TEST"] == "1",
           let raw = environment["DREAMAIL_CALENDAR_PANE_MIN_WIDTH"],
           let value = Double(raw), value.isFinite, value > 0 {
            return CGFloat(value)
        }
        return 360
    }
    /// Below this window width the panel always overlays (as Ask AI hides).
    static let minHostWidth: CGFloat = AskAILayout.minHostWidth
    /// An overlay never covers the whole column.
    static let overlayInset: CGFloat = 40

    /// `@AppStorage` keys: the stored width and whether the panel is open.
    static let widthKey = "calendarPanelWidth"
    static let shownKey = "calendarPanelShown"

    /// How the open panel sits in its column.
    enum Placement: Equatable {
        /// Beside the column's content, which is narrower by `width`.
        case pushed(width: CGFloat)
        /// Over the column's trailing side; nothing resized.
        case overlay(width: CGFloat)

        var width: CGFloat {
            switch self {
            case .pushed(let width), .overlay(let width): return width
            }
        }

        var isPushed: Bool {
            if case .pushed = self { return true }
            return false
        }
    }

    /// The decision on opening, and what the list gives (three panes only:
    /// how far the list | pane divider moves left; 0 otherwise).
    struct Opening: Equatable {
        var placement: Placement
        var listGives: CGFloat
    }

    /// A stored width within the panel's range; anything unreadable is the
    /// default.
    static func clampedWidth(_ stored: Double) -> CGFloat {
        guard stored.isFinite, stored > 0 else { return defaultWidth }
        return min(max(CGFloat(stored), minWidth), maxWidth)
    }

    /// Opening the panel.
    ///
    /// - `list`, `pane`: the widths of the list and of the conversation
    ///   beside the panel's column, without the panel. With one content
    ///   column (list only, compact, focus) pass that column as `list` with
    ///   its own minimum as `listMin`, and 0 for `pane` and `paneMin`.
    /// - `stored`: the panel width the user last chose.
    /// - `column`: the width of the column the panel sits in, for the overlay.
    /// - `hostWidth`: the window's mailbox width; below `minHostWidth` the
    ///   panel always overlays.
    static func opening(list: CGFloat, pane: CGFloat, stored: CGFloat,
                        listMin: CGFloat, paneMin: CGFloat,
                        column: CGFloat, hostWidth: CGFloat) -> Opening {
        let wanted = min(max(stored, minWidth), maxWidth)
        let overlay = Opening(placement: .overlay(width: overlayWidth(wanted, column: column)),
                              listGives: 0)
        guard hostWidth >= minHostWidth else { return overlay }
        let listRoom = max(0, list - listMin)
        let paneRoom = max(0, pane - paneMin)
        let room = (listRoom + paneRoom).rounded(.down)
        let width: CGFloat
        if wanted <= room {
            width = wanted
        } else if room >= minWidth {
            width = room
        } else {
            return overlay
        }
        let gives = share(width, list: list, pane: pane, listRoom: listRoom, paneRoom: paneRoom)
        return Opening(placement: .pushed(width: width), listGives: gives)
    }

    /// The list's part of `amount` taken from (or, negative, given to) the
    /// list and the pane in proportion to their widths (closing: `amount` is
    /// the panel's width and `pane` the conversation beside it; with no drag
    /// meanwhile, each gets back exactly what it gave), kept within what
    /// each can give (`listRoom`, `paneRoom`); a whole number of points,
    /// the remainder going to the pane.
    static func share(_ amount: CGFloat, list: CGFloat, pane: CGFloat,
                      listRoom: CGFloat = .infinity, paneRoom: CGFloat = .infinity) -> CGFloat {
        let total = list + pane
        guard total > 0, amount != 0 else { return 0 }
        var gives = (amount * list / total).rounded()
        if amount > 0 {
            // Neither side goes below its minimum: what one cannot give,
            // the other gives.
            gives = min(gives, listRoom.rounded(.down))
            gives = max(gives, (amount - paneRoom).rounded(.up))
            gives = min(max(gives, 0), amount)
        }
        return gives
    }

    /// The two side panels, Calendar and Ask AI: one at a time, as Gmail's.
    enum SidePanel { case calendar, askAI }

    /// Which side panels stay open once `opening` opens.
    static func sidePanels(opening: SidePanel, calendar: Bool,
                           askAI: Bool) -> (calendar: Bool, askAI: Bool) {
        switch opening {
        case .calendar: return (true, false)
        case .askAI: return (false, true)
        }
    }

    /// A pushed panel whose conversation would go below its minimum (the
    /// window shrank, or a divider was dragged) becomes an overlay rather
    /// than squeeze the conversation or take the sidebar's width.
    static func needsOverlay(column: CGFloat, panel: CGFloat, contentMin: CGFloat) -> Bool {
        column - panel < contentMin - 0.5
    }

    /// An overlaid panel's width: the stored one, or the column less 40 pt
    /// when that is smaller, but never below `minWidth` while the column
    /// has it (the editor must fit, DEC-129: a 360 pt conversation gets a
    /// 340 pt panel over it, not 320).
    static func overlayWidth(_ wanted: CGFloat, column: CGFloat) -> CGFloat {
        let room = column >= minWidth ? max(column - overlayInset, minWidth) : column - overlayInset
        return max(0, min(wanted, room))
    }

    /// The width while the panel's own edge is dragged: within the panel's
    /// range, and, pushed, leaving the conversation its minimum.
    static func draggedWidth(start: CGFloat, translation: CGFloat, column: CGFloat,
                             contentMin: CGFloat, pushed: Bool) -> CGFloat {
        // The handle is on the panel's leading edge: dragging left widens.
        var width = min(max(start - translation, minWidth), maxWidth)
        width = pushed ? min(width, max(minWidth, column - contentMin))
                       : min(width, overlayWidth(width, column: column))
        return width.rounded()
    }
}
