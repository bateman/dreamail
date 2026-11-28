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

    /// The field's widths when its left edge is at `fieldMinX` and the list
    /// column spans `columnMinX...columnMaxX` (screen coordinates, all three
    /// in the same space; nil while not yet measured). A `.principal` toolbar
    /// item is sized to its ideal width and does not follow the column, so
    /// the ideal is bounded by the room left of the column's edge: the field
    /// never crosses into the reading pane.
    ///
    /// The field sits in the column's title bar, right of its title: its
    /// left edge is never left of the column's left edge. When the numbers
    /// say so they do not describe one layout (a stale value, or one from
    /// another coordinate space): the field keeps its defaults rather than
    /// disappearing on a bad measurement.
    static func fieldWidths(fieldMinX: CGFloat?, columnMinX: CGFloat?,
                            columnMaxX: CGFloat?) -> FieldWidths {
        let defaults = FieldWidths(min: fieldMinWidth, ideal: fieldIdealWidth,
                                   max: fieldMaxWidth, hidden: false)
        guard let fieldMinX, let columnMinX, let columnMaxX,
              fieldMinX >= columnMinX, columnMaxX > columnMinX else { return defaults }
        let room = Swift.max(0, columnMaxX - fieldMinX - columnTrailingInset)
        // Hidden takes no width at all: the box's own content is wider than
        // a few points (CI: 33 pt at 20 pt of room, across the divider).
        guard room >= fieldMinWidth else {
            return FieldWidths(min: 0, ideal: 0, max: 0, hidden: true)
        }
        return FieldWidths(min: fieldMinWidth, ideal: Swift.min(fieldIdealWidth, room),
                           max: Swift.min(fieldMaxWidth, room), hidden: false)
    }
}
