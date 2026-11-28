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
    /// Room kept between the field and the list column's right edge.
    static let columnTrailingInset: CGFloat = 8

    struct FieldWidths: Equatable {
        var min: CGFloat
        var ideal: CGFloat
        var max: CGFloat
        /// Narrower than `fieldMinWidth` would be needed: the field is not shown.
        var hidden: Bool
    }

    /// Room the column's title takes left of the field (title, its leading
    /// padding and the toolbar's gap after it; "Inbox": about 150 pt).
    static let titleAllowance: CGFloat = 160

    /// Narrower than this, the list column has no room for the field.
    static var hiddenBelowColumnWidth: CGFloat {
        titleAllowance + fieldMinWidth + columnTrailingInset
    }

    /// The field's widths when its left edge is at `fieldMinX` and the list
    /// column spans `columnMinX...columnMaxX` (screen coordinates; nil while
    /// not yet measured). A `.principal` toolbar item is sized to its ideal
    /// width and does not follow the column, so the ideal is bounded by the
    /// room left of the column's edge: the field never crosses into the
    /// reading pane.
    ///
    /// Hidden is decided by the column's width alone: both its edges come
    /// from one view, in one space, and stay measurable whatever the field
    /// does. The field's left edge (another view, a toolbar item) only bounds
    /// the width, and only when it lies where the field can be, inside the
    /// column with room for the minimum; otherwise (stale, the hidden
    /// placeholder, another space) the defaults apply, bounded by the column.
    /// No single bad measurement of the field can hide it.
    static func fieldWidths(fieldMinX: CGFloat?, columnMinX: CGFloat?,
                            columnMaxX: CGFloat?) -> FieldWidths {
        guard let columnMinX, let columnMaxX, columnMaxX > columnMinX else {
            return FieldWidths(min: fieldMinWidth, ideal: fieldIdealWidth,
                               max: fieldMaxWidth, hidden: false)
        }
        let columnWidth = columnMaxX - columnMinX
        // Hidden takes no width at all: the box's own content is wider than
        // a few points (CI: 33 pt at 20 pt of room, across the divider).
        guard columnWidth >= hiddenBelowColumnWidth else {
            return FieldWidths(min: 0, ideal: 0, max: 0, hidden: true)
        }
        let room: CGFloat
        if let fieldMinX, fieldMinX >= columnMinX,
           fieldMinX <= columnMaxX - fieldMinWidth - columnTrailingInset {
            room = columnMaxX - fieldMinX - columnTrailingInset
        } else {
            room = columnWidth - titleAllowance - columnTrailingInset
        }
        return FieldWidths(min: fieldMinWidth, ideal: Swift.min(fieldIdealWidth, room),
                           max: Swift.min(fieldMaxWidth, room), hidden: false)
    }
}
