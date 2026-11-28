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

    /// With no usable left edge, a column narrower than this hides the field.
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
    /// A left edge inside the column is the item's real place (the box is
    /// measured while the field is hidden too, so it never goes stale): the
    /// room after it decides, and less than the minimum hides the field (CI:
    /// three panes, the field at 486 pt, the divider at 584 pt). A left edge
    /// outside the column cannot be the item's (a value from another space):
    /// the defaults apply, bounded by the column, and only a column narrower
    /// than the title plus the minimum hides the field. No measurement of the
    /// field from elsewhere can hide it.
    static func fieldWidths(fieldMinX: CGFloat?, columnMinX: CGFloat?,
                            columnMaxX: CGFloat?) -> FieldWidths {
        guard let columnMinX, let columnMaxX, columnMaxX > columnMinX else {
            return FieldWidths(min: fieldMinWidth, ideal: fieldIdealWidth,
                               max: fieldMaxWidth, hidden: false)
        }
        let room: CGFloat
        if let fieldMinX, fieldMinX >= columnMinX, fieldMinX <= columnMaxX {
            room = columnMaxX - fieldMinX - columnTrailingInset
        } else {
            room = columnMaxX - columnMinX - titleAllowance - columnTrailingInset
        }
        // Hidden takes no width at all: the box's own content is wider than
        // a few points (CI: 33 pt at 20 pt of room, across the divider).
        guard room >= fieldMinWidth else {
            return FieldWidths(min: 0, ideal: 0, max: 0, hidden: true)
        }
        return FieldWidths(min: fieldMinWidth, ideal: Swift.min(fieldIdealWidth, room),
                           max: Swift.min(fieldMaxWidth, room), hidden: false)
    }
}
