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
    /// With the list only, the pane toggle and the focus button share the
    /// row after the field (CI: 40 + 41 pt), with the toolbar's gaps.
    static let paneButtonsWidth: CGFloat = 88

    /// The part of `buttons` (the pane buttons and the title bar's Ask AI
    /// and Calendar buttons, all at the window's trailing end) that lies
    /// over the column: nothing of it when a pushed Calendar panel or an
    /// open Ask AI panel, `columnToWindowEdge` wide, ends the column first.
    static func trailingReserve(buttons: CGFloat, columnToWindowEdge: CGFloat) -> CGFloat {
        Swift.max(0, buttons - columnToWindowEdge)
    }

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

    /// A hidden field comes back only with this much room beyond the minimum.
    /// Hiding and showing move the field's left edge (the item is re-placed by
    /// its width), which changes the room: without the margin the two states
    /// could trade places on every layout pass.
    static let showHysteresis: CGFloat = 32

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
    ///
    /// `wasHidden`: the previous result's `hidden`, for the hysteresis above.
    ///
    /// `trailingReserve` (`trailingReserve(buttons:columnToWindowEdge:)`):
    /// what else takes the row right of the field, inside the column. Not
    /// taken off, the toolbar kept the field at its ideal width and moved
    /// the pane buttons into its overflow menu at the window's minimum size
    /// with AI and Calendar on. Only with a measured field edge.
    static func fieldWidths(fieldMinX: CGFloat?, columnMinX: CGFloat?,
                            columnMaxX: CGFloat?, fillsColumn: Bool = false,
                            trailingReserve: CGFloat = 0,
                            wasHidden: Bool = false) -> FieldWidths {
        guard let columnMinX, let columnMaxX, columnMaxX > columnMinX else {
            return FieldWidths(min: fieldMinWidth, ideal: fieldIdealWidth,
                               max: fieldMaxWidth, hidden: false)
        }
        let room: CGFloat
        if let fieldMinX, fieldMinX >= columnMinX, fieldMinX <= columnMinX + maxLead {
            room = columnMaxX - fieldMinX - columnTrailingInset - trailingReserve
        } else {
            // No reserve here: in a column at least `hiddenBelowColumnWidth`
            // wide the field is never hidden (#130).
            room = columnMaxX - columnMinX - maxLead - columnTrailingInset
        }
        // Hidden takes no width at all: the box's own content is wider than
        // a few points (CI: 33 pt at 20 pt of room, across the divider).
        guard room >= fieldMinWidth + (wasHidden ? showHysteresis : 0) else {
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
