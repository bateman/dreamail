import CoreGraphics

/// Widths of the search field, a flexible toolbar item of the list column
/// (`ListSearchToolbar`). Whether the system really narrows the field to
/// `fieldMinWidth` before moving anything into the » overflow menu is not
/// assumed: `ListSearchFieldUITests` measures the field's width and the
/// toolbar's items at the window's minimum size.
enum ListHeaderLayout {
    static let fieldMinWidth: CGFloat = 140
    static let fieldIdealWidth: CGFloat = 260
    static let fieldMaxWidth: CGFloat = 380
    /// Three panes: the field fills the list column up to this (Gmail's
    /// search bar stops at about 720 pt).
    static let fieldFillMaxWidth: CGFloat = 720
    /// Room kept between the field and the list column's right edge.
    static let columnTrailingInset: CGFloat = 8

    struct FieldWidths: Equatable {
        var min: CGFloat
        var ideal: CGFloat
        var max: CGFloat
        /// Narrower than `fieldMinWidth` would be needed: the field is not shown.
        var hidden: Bool
    }

    /// The most a real field's left edge lies right of the list column's left
    /// edge: glyph, title, their padding and the toolbar's gap (CI: 288 pt
    /// with the list only, 374 pt in three panes). A left edge further right,
    /// or left of the column, is not believed (another space, stale).
    static let maxLead: CGFloat = 420

    /// With no plausible left edge, a column narrower than this hides the field.
    static var hiddenBelowColumnWidth: CGFloat {
        maxLead + fieldMinWidth + columnTrailingInset
    }

    /// The field's widths when its left edge is at `fieldMinX` and the list
    /// column spans `columnMinX...columnMaxX` (screen coordinates; nil while
    /// not yet measured). A `.principal` toolbar item is sized to its ideal
    /// width and does not follow the column, so the ideal is bounded by the
    /// room left of the column's edge: the field never crosses into the
    /// reading pane.
    ///
    /// A plausible left edge (within `maxLead` of the column's left edge)
    /// decides: less room than the minimum after it hides the field (CI:
    /// three panes, field at 486 pt, divider at 584 pt). Any other value
    /// gives the defaults bounded by the column, hidden only below
    /// `hiddenBelowColumnWidth`: in a column at least that wide no wrong
    /// measurement of the field can hide it.
    ///
    /// `fillsColumn` (three panes): ideal and maximum are the whole room, up
    /// to `fieldFillMaxWidth`, so the field reaches the column's end and
    /// widens and narrows with it.
    static func fieldWidths(fieldMinX: CGFloat?, columnMinX: CGFloat?,
                            columnMaxX: CGFloat?, fillsColumn: Bool = false) -> FieldWidths {
        guard let columnMinX, let columnMaxX, columnMaxX > columnMinX else {
            return FieldWidths(min: fieldMinWidth, ideal: fieldIdealWidth,
                               max: fieldMaxWidth, hidden: false)
        }
        let room: CGFloat
        if let fieldMinX, fieldMinX >= columnMinX, fieldMinX <= columnMinX + maxLead {
            room = columnMaxX - fieldMinX - columnTrailingInset
        } else {
            room = columnMaxX - columnMinX - maxLead - columnTrailingInset
        }
        // Hidden takes no width at all: the box's own content is wider than
        // a few points (CI: 33 pt at 20 pt of room, across the divider).
        guard room >= fieldMinWidth else {
            return FieldWidths(min: 0, ideal: 0, max: 0, hidden: true)
        }
        if fillsColumn {
            let fill = Swift.min(fieldFillMaxWidth, room)
            return FieldWidths(min: fieldMinWidth, ideal: fill, max: fill, hidden: false)
        }
        return FieldWidths(min: fieldMinWidth, ideal: Swift.min(fieldIdealWidth, room),
                           max: Swift.min(fieldMaxWidth, room), hidden: false)
    }
}

/// The empty reading pane's toolbar. The pane buttons and a blank after them
/// form one item, which the toolbar centres in the column; the blank's width
/// makes the item span the column but `inset` at each end, so the buttons
/// start `defaultInset` after the column's start. With a conversation open,
/// a blank after the buttons brings them to the same place (`openFiller`).
enum EmptyPaneToolbar {
    /// At 16 the item was too wide for a 271 pt pane on macOS 26 and went to
    /// the overflow menu (CI run 46297403834); 24 leaves it room.
    static let defaultInset: CGFloat = 24
    /// Two toolbar buttons in their capsule (CI: 45 + 41 pt, 4 pt padding).
    static let defaultButtonsWidth: CGFloat = 94

    static func fillerWidth(paneWidth: CGFloat, buttonsWidth: CGFloat, inset: CGFloat) -> CGFloat {
        max(0, (paneWidth - 2 * inset - buttonsWidth).rounded(.down))
    }

    /// The blank after the buttons that moves them from `inset` toward
    /// `target` (both from the pane's start). Half the distance per pass, as
    /// the toolbar may move them by all of it or by half; past the target,
    /// the conversation's own items went to the overflow menu: 16 pt back.
    /// Never wider than the empty pane's blank.
    static func openFiller(current: CGFloat, inset: CGFloat, target: CGFloat,
                           paneWidth: CGFloat, buttonsWidth: CGFloat) -> CGFloat {
        let next: CGFloat
        if inset < target - 1 { next = current - 16 }
        else if inset > target + 2 { next = current + ((inset - target) / 2).rounded(.down) }
        else { return current }
        let limit = fillerWidth(paneWidth: paneWidth, buttonsWidth: buttonsWidth, inset: defaultInset)
        return min(limit, max(0, next))
    }
}
